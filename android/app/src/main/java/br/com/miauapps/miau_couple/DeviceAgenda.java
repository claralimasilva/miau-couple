package br.com.miauapps.miau_couple;

import android.content.*;
import android.provider.CalendarContract.*;
import java.time.*;
import java.util.*;

final class DeviceAgenda {
    private final ContentResolver provider;
    private final SharedPreferences prefs;
    DeviceAgenda(Context c){
        provider=c.getContentResolver();
        prefs=c.getSharedPreferences("agenda",Context.MODE_PRIVATE);
    }
    long selected(){return prefs.getLong("calendar",-1);}
    void disconnect(){prefs.edit().clear().apply();}
    private List<Map<String,Object>> calendars(){
        var rows=new ArrayList<Map<String,Object>>();
        try(var c=provider.query(Calendars.CONTENT_URI,new String[]{"_id","calendar_displayName","account_name","calendar_access_level"},
                "account_type=? AND visible=1 AND sync_events=1",new String[]{"com.google"},null)){
            if(c==null)throw new IllegalStateException();
            while(c.moveToNext())rows.add(Map.of("id",c.getLong(0),"name",c.getString(1)+" · "+c.getString(2),
                "write",c.getInt(3)>=Calendars.CAL_ACCESS_CONTRIBUTOR));
        }
        return rows;
    }
    Object run(String method,Map<String,Object> args){
        if(method.equals("list"))return calendars();
        if(method.equals("select")){
            long id=((Number)args.get("id")).longValue();
            if(calendars().stream().noneMatch(r->r.get("id").equals(id)))throw new IllegalStateException();
            prefs.edit().putLong("calendar",id).apply();
            return null;
        }
        long id=selected();
        var calendar=calendars().stream().filter(r->r.get("id").equals(id)).findFirst().orElseThrow();
        LocalDate day=LocalDate.parse((String)args.get("day"));
        ZoneId utc=ZoneOffset.UTC;
        if(method.equals("save")&&Boolean.TRUE.equals(calendar.get("write"))){
            String title=(String)args.get("title");
            long start=day.atStartOfDay(utc).toInstant().toEpochMilli();
            try(var c=provider.query(Events.CONTENT_URI,new String[]{"_id"},
                    "calendar_id=? AND dtstart=? AND title=? AND deleted=0",
                    new String[]{""+id,""+start,title},null)){
                if(c==null)throw new IllegalStateException();
                if(c.moveToFirst())return false;
            }
            var v=new ContentValues();
            v.put(Events.CALENDAR_ID,id);
            v.put(Events.DTSTART,start);
            v.put(Events.DTEND,start+86400000L);
            v.put(Events.ALL_DAY,1);
            v.put(Events.EVENT_TIMEZONE,"UTC");
            v.put(Events.TITLE,title);
            v.put(Events.DESCRIPTION,(String)args.get("note"));
            if(provider.insert(Events.CONTENT_URI,v)==null)throw new IllegalStateException();
            return true;
        }
        if(!method.equals("month"))throw new IllegalArgumentException();
        var rows=new ArrayList<Map<String,String>>();
        var end=day.plusMonths(1);
        var uri=Instances.CONTENT_URI.buildUpon();
        ContentUris.appendId(uri,day.minusDays(1).atStartOfDay(utc).toInstant().toEpochMilli());
        ContentUris.appendId(uri,end.plusDays(1).atStartOfDay(utc).toInstant().toEpochMilli());
        try(var c=provider.query(uri.build(),new String[]{Instances.BEGIN,Instances.END,Instances.ALL_DAY,Instances.TITLE},
                "calendar_id=? AND (eventStatus IS NULL OR eventStatus<>2)",new String[]{""+id},"begin ASC")){
            if(c==null)throw new IllegalStateException();
            while(c.moveToNext()){
                boolean full=c.getInt(2)!=0;
                ZoneId zone=full?utc:ZoneId.systemDefault();
                var from=Instant.ofEpochMilli(c.getLong(0)).atZone(zone);
                var last=Instant.ofEpochMilli(Math.max(c.getLong(0),c.getLong(1)-1)).atZone(zone).toLocalDate();
                String title=c.getString(3);
                for(var d=from.toLocalDate().isBefore(day)?day:from.toLocalDate();d.isBefore(end)&&!d.isAfter(last);d=d.plusDays(1)){
                    rows.add(Map.of("day",d.toString(),"title",title==null||title.trim().isEmpty()?"Sem título":title,
                            "time",full?"Dia todo":d.equals(from.toLocalDate())?from.toLocalTime().withSecond(0).withNano(0).toString():"Em andamento"));
                }
            }
        }
        return Map.of("name",calendar.get("name"),"write",calendar.get("write"),"events",rows);
    }
}
