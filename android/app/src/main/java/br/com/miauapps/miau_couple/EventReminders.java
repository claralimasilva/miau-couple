package br.com.miauapps.miau_couple;

import android.app.*;
import android.content.*;
import android.provider.CalendarContract.Instances;
import android.provider.CalendarContract.Events;
import java.time.*;
import java.time.format.DateTimeFormatter;
import java.util.*;

public final class EventReminders extends BroadcastReceiver {
    static final String CHANNEL="duo.events";
    private static final String PREF="duo.event.times";
    private static final String FIRE="br.com.miauapps.miau_couple.EVENT_DUE";

    static void personal(Context ctx,String raw){
        try{
            var times=new EventTimes(ZonedDateTime.now());
            var events=raw==null||raw.isEmpty()?null:new org.json.JSONObject(raw).optJSONArray("calendarEvents");
            if(events!=null)for(int i=0;i<events.length();i++){
                var event=events.getJSONObject(i);
                times.event(event.getString("day"),event.optString("note",""));
            }
            replace(ctx,"local",times.alarms);
        }catch(Exception ignored){/* Reminder failures must not fail vault saves. */}
    }

    static void shared(Context ctx,SharedJournal journal){
        try{
            var times=new EventTimes(ZonedDateTime.now());
            if(journal!=null)for(var event:journal.calendarProjection()){
                // The sender already schedules personal and device calendar entries.
                if(event.sender().equals(journal.own()))continue;
                times.event(event.fields().get(0),event.fields().get(2));
            }
            replace(ctx,"shared",times.alarms);
        }catch(RuntimeException ignored){}
    }

    static void google(Context ctx,long calendar){
        var now=ZonedDateTime.now();
        var times=new EventTimes(now);
        if(calendar>=0)try{
            var uri=Instances.CONTENT_URI.buildUpon();
            ContentUris.appendId(uri,now.minusDays(1).toInstant().toEpochMilli());
            ContentUris.appendId(uri,now.plusDays(91).toInstant().toEpochMilli());
            try(var c=ctx.getContentResolver().query(uri.build(),
                    new String[]{Instances.BEGIN,Instances.ALL_DAY,Instances.CUSTOM_APP_PACKAGE, Instances.ACCESS_LEVEL},
                    "calendar_id=? AND (eventStatus IS NULL OR eventStatus<>2) AND deleted=0",
                    new String[]{Long.toString(calendar)},null)){
                if(c==null)return;
                while(c.moveToNext()){
                    if(ctx.getPackageName().equals(c.getString(2))||c.getInt(3)==Events.ACCESS_PRIVATE||
                        c.getInt(3)==Events.ACCESS_CONFIDENTIAL)continue;
                    var at=Instant.ofEpochMilli(c.getLong(0)).atZone(c.getInt(1)!=0?ZoneOffset.UTC:now.getZone());
                    times.add(at.toLocalDate(),at.toLocalTime().withSecond(0).withNano(0));
                }
            }
        }catch(SecurityException denied){times.alarms.clear();}
         catch(RuntimeException unavailable){return;}
        replace(ctx,"google",times.alarms);
    }

    private static synchronized void replace(Context ctx,String group,Set<String> values){
        if(!BuildConfig.MIAU_COUPLE_SYNC)return;
        var prefs=ctx.getSharedPreferences(PREF,Context.MODE_PRIVATE);
        if(values.equals(prefs.getStringSet(group,Set.of())))return;
        prefs.edit().putStringSet(group,values).apply();
        schedule(ctx,false);
    }

    private static synchronized void schedule(Context ctx,boolean deliver){
        var prefs=ctx.getSharedPreferences(PREF,Context.MODE_PRIVATE);
        long now=System.currentTimeMillis(),next=Long.MAX_VALUE;
        var edit=prefs.edit();
        Set<String> due=new HashSet<>();
        for(String group:List.of("local","shared","google")){
            var saved=prefs.getStringSet(group,Set.of());
            Set<String> keep=new HashSet<>();
            for(String value:saved){
                long trigger=Long.parseLong(value.split(":")[0]);
                if(trigger>now || !deliver){
                    keep.add(value);
                    next=Math.min(next,trigger);
                }else if(now-trigger<2*3600000L)due.add(value);
            }
            if(keep.size()!=saved.size())edit.putStringSet(group,keep);
        }
        edit.apply();
        var alarm=ctx.getSystemService(AlarmManager.class);
        var receiver=PendingIntent.getBroadcast(ctx,915,new Intent(ctx,EventReminders.class).setAction(FIRE),
            PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT);
        if(next==Long.MAX_VALUE)alarm.cancel(receiver);
        else alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP,next,receiver);
        for(String value:due)notifyEvent(ctx,value);
    }

    static void ensureChannel(Context ctx){
        ctx.getSystemService(NotificationManager.class).createNotificationChannel(
            new NotificationChannel(CHANNEL,"Eventos da agenda",NotificationManager.IMPORTANCE_HIGH));
    }

    private static void notifyEvent(Context ctx,String value){
        try{
            ensureChannel(ctx);
            String[] parts=value.split(":");
            int hours=Integer.parseInt(parts[1]);
            var start=Instant.ofEpochMilli(Long.parseLong(parts[0])).plusSeconds(hours*3600L)
                    .atZone(ZoneId.systemDefault());
            String date=start.format(DateTimeFormatter.ofPattern("dd/MM 'às' HH:mm"));
            var tap=PendingIntent.getActivity(ctx,916,new Intent(ctx,MainActivity.class)
                    .setAction("br.com.miauapps.miau_couple.OPEN_CALENDAR")
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                    PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT);
            ctx.getSystemService(NotificationManager.class).notify(value,915,
                new Notification.Builder(ctx,CHANNEL).setSmallIcon(R.drawable.ic_duo_heart)
                    .setContentTitle("Miau Duo · Agenda").setContentText("Evento em "+date)
                    .setVisibility(Notification.VISIBILITY_PRIVATE).setContentIntent(tap)
                    .setAutoCancel(true).build());
        }catch(RuntimeException denied){/* Android notification preferences are authoritative. */}
    }

    @Override public void onReceive(Context ctx,Intent intent){
        if(!BuildConfig.MIAU_COUPLE_SYNC)return;
        schedule(ctx,true);
    }
}
