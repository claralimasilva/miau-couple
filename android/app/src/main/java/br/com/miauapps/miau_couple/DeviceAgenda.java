package br.com.miauapps.miau_couple;

import android.content.*;
import android.provider.CalendarContract.*;
import java.time.*;
import java.util.*;

final class DeviceAgenda {
    private final ContentResolver provider;
    private final String app;
    private final SharedPreferences prefs;
    DeviceAgenda(Context c){
        app=c.getPackageName();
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
            while(c.moveToNext()){
                String display=c.getString(1);
                String acct=c.getString(2);
                String label=(display==null||display.trim().isEmpty()?"Agenda":display)+" · "+(acct==null?"":acct);
                rows.add(Map.of("id",c.getLong(0),"name",label,
                    "write",c.getInt(3)>=Calendars.CAL_ACCESS_CONTRIBUTOR));
            }
        }
        return rows;
    }
    boolean enabled(){return selected()>=0&&(prefs.contains("scope")||importing());}
    private volatile boolean dirty=true;
    private LocalDate lastRead;
    void invalidate(){dirty=true;}
    boolean needsRead(){return importing()&&(dirty||!LocalDate.now().equals(lastRead));}
    boolean importing(){return prefs.contains("incoming");}
    void stopImport(){prefs.edit().remove("incoming").apply();}
    private String account(Map<String,Object> row){
        return tag(row.get("id")+"/"+row.get("name"));
    }
    private String connection(SharedJournal journal,Map<String,Object> row){
        return scope(journal)+"/"+account(row);
    }

    SharedJournal incoming(SharedJournal journal,Map<String,Object> args){
        long id=selected();
        boolean configuring=args.containsKey("enabled");
        if(!configuring&&!importing())return journal;
        if(configuring&&(!scope(journal).equals(args.get("scope"))||id!=((Number)args.get("id")).longValue()))
            throw new IllegalStateException();
        if(configuring&&!Boolean.TRUE.equals(args.get("enabled")))return journal.reconcileGoogle(Map.of());
        var row=calendars().stream().filter(r->r.get("id").equals(id)).findFirst().orElseThrow();
        String identity=connection(journal,row);
        if(scope(journal).isEmpty()||!configuring&&!identity.equals(prefs.getString("incoming",""))){
            stopImport();return journal;
        }
        dirty=false;
        var first=LocalDate.now();
        var last=first.plusDays(90);
        var uri=Instances.CONTENT_URI.buildUpon();
        ContentUris.appendId(uri,first.minusDays(1).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli());
        ContentUris.appendId(uri,last.plusDays(1).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli());
        var rows=new LinkedHashMap<String,List<String>>();
        var existing=new HashSet<String>();
        for(var event:journal.calendarProjection())if(!journal.fromGoogle(event))
            existing.add(event.fields().get(0)+"/"+event.fields().get(1));
        try(var c=provider.query(uri.build(),new String[]{Instances.EVENT_ID,Instances.BEGIN,Instances.ALL_DAY,
                Instances.TITLE,Instances.CUSTOM_APP_PACKAGE,Instances.RRULE,Instances.RDATE,Instances.ACCESS_LEVEL},
                "calendar_id=? AND (eventStatus IS NULL OR eventStatus<>2) AND deleted=0",new String[]{""+id},"begin ASC")){
            if(c==null)throw new IllegalStateException();
            while(c.moveToNext()){
                if(app.equals(c.getString(4))||c.getInt(7)==Events.ACCESS_PRIVATE||c.getInt(7)==Events.ACCESS_CONFIDENTIAL)continue;
                boolean full=c.getInt(2)!=0;
                long begin=c.getLong(1);
                var at=Instant.ofEpochMilli(begin).atZone(full?ZoneOffset.UTC:ZoneId.systemDefault());
                var day=at.toLocalDate();
                if(day.isBefore(first)||!day.isBefore(last))continue;
                String title=c.getString(3);
                if(title==null||title.trim().isEmpty())continue;
                title=title.replaceAll("[\\p{Cntrl}]"," ").trim();
                if(title.isEmpty())continue;
                if(title.codePointCount(0,title.length())>160)title=title.substring(0,title.offsetByCodePoints(0,160));
                if(existing.contains(day+"/"+title))continue;
                String time=full?"":at.toLocalTime().withSecond(0).withNano(0).toString();
                boolean repeats=!c.isNull(5)||!c.isNull(6);
                String source="google:"+tag(identity+"/"+c.getLong(0)+(repeats?"/"+begin:""));
                rows.put(source,List.of(day.toString(),title,time));
            }
        }
        var next=journal.reconcileGoogle(rows);
        lastRead=first;
        if(configuring)prefs.edit().putString("incoming",identity).apply();
        return next;
    }
    private String scope(SharedJournal journal){
        var category=SharedJournal.Category.CALENDAR;
        if(!journal.mutuallyAllowed(category))return "";
        return journal.epoch()+"/"+journal.localConsent(category).number()+"/"+journal.remoteConsent(category).number();
    }

    // Only manage rows marked by this app for the current consent generation.
    // Titles and notes are never written to preferences.
    void mirror(SharedJournal journal,Map<String,Object> args){
        long id=selected();
        String grant=scope(journal);
        if(args.containsKey("enabled")){
            if(!Boolean.TRUE.equals(args.get("enabled"))){prefs.edit().remove("scope").apply();return;}
            if(grant.isEmpty()||!grant.equals(args.get("scope"))||id!=((Number)args.get("id")).longValue())
                throw new IllegalStateException();
        }else if(!prefs.contains("scope"))return;
        if(!args.containsKey("enabled")&&!grant.equals(prefs.getString("scope",""))){
            prefs.edit().remove("scope").apply();return;
        }
        if(calendars().stream().noneMatch(r->r.get("id").equals(id)&&Boolean.TRUE.equals(r.get("write"))))
            throw new IllegalStateException();
        if(args.containsKey("enabled"))prefs.edit().putString("scope",grant).apply();
        String prefix="miau://event/"+tag(grant)+"/";
        record Row(long id,long start,long end,String title,String note){}
        var managed=new HashMap<String,Row>();
        var occupied=new HashSet<String>();
        try(var c=provider.query(Events.CONTENT_URI,new String[]{Events._ID,Events.DTSTART,Events.DTEND,
                Events.TITLE,Events.DESCRIPTION,Events.CUSTOM_APP_PACKAGE,Events.CUSTOM_APP_URI},
                "calendar_id=? AND deleted=0 AND allDay=1",new String[]{""+id},null)){
            if(c==null)throw new IllegalStateException();
            while(c.moveToNext()){
                String uri=c.getString(6);
                if(app.equals(c.getString(5))&&uri!=null&&uri.startsWith(prefix))
                    managed.put(uri,new Row(c.getLong(0),c.getLong(1),c.getLong(2),c.getString(3),c.getString(4)));
                else occupied.add(c.getLong(1)+"/"+c.getString(3));
            }
        }
        String owned=Events.CALENDAR_ID+"=? AND "+Events.CUSTOM_APP_PACKAGE+"=? AND "+Events.CUSTOM_APP_URI+"=? AND deleted=0";
        for(var event:journal.calendarProjection()){
            if(journal.fromGoogle(event))continue;
            String uri=prefix+tag(event.id());
            var old=managed.remove(uri);
            var fields=event.fields();
            long start=LocalDate.parse(fields.get(0)).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli();
            String title=fields.get(1),note=fields.get(2);
            if(old!=null&&old.start()==start&&old.end()==start+86400000L&&title.equals(old.title())
                    &&note.equals(old.note()==null?"":old.note()))continue;
            var v=new ContentValues();
            v.put(Events.DTSTART,start);v.put(Events.DTEND,start+86400000L);
            v.put(Events.TITLE,title);v.put(Events.DESCRIPTION,note);
            if(old!=null){
                if(provider.update(ContentUris.withAppendedId(Events.CONTENT_URI,old.id()),v,owned,
                        new String[]{""+id,app,uri})!=1)throw new IllegalStateException();
            }else if(!occupied.contains(start+"/"+title)){
                v.put(Events.CALENDAR_ID,id);v.put(Events.ALL_DAY,1);v.put(Events.EVENT_TIMEZONE,"UTC");
                v.put(Events.CUSTOM_APP_PACKAGE,app);v.put(Events.CUSTOM_APP_URI,uri);
                if(provider.insert(Events.CONTENT_URI,v)==null)throw new IllegalStateException();
            }
        }
        for(var entry:managed.entrySet()){
            if(provider.delete(ContentUris.withAppendedId(Events.CONTENT_URI,entry.getValue().id()),owned,
                    new String[]{""+id,app,entry.getKey()})!=1)throw new IllegalStateException();
        }
    }
    private String connectionMatches(Map<String,Object> calendar){
        String saved=prefs.getString("incoming","");
        String suffix="/"+account(calendar);
        return saved.endsWith(suffix)?saved.substring(0,saved.length()-suffix.length()):"";
    }
    private static String tag(String key){
        return UUID.nameUUIDFromBytes(key.getBytes(java.nio.charset.StandardCharsets.UTF_8)).toString();
    }

    Object run(String method,Map<String,Object> args){
        if(method.equals("list"))return calendars();
        if(method.equals("select")){
            long id=((Number)args.get("id")).longValue();
            if(calendars().stream().noneMatch(r->r.get("id").equals(id)))throw new IllegalStateException();
            prefs.edit().clear().putLong("calendar",id).apply();
            return null;
        }
        long id=selected();
        var calendar=calendars().stream().filter(r->r.get("id").equals(id)).findFirst().orElseThrow();
        LocalDate day=LocalDate.parse((String)args.get("day"));
        ZoneId utc=ZoneOffset.UTC;
        if(method.equals("save")&&Boolean.TRUE.equals(calendar.get("write"))){
            String title=(String)args.get("title");
            if(title==null||title.trim().isEmpty())throw new IllegalArgumentException();
            String note=args.get("note") instanceof String s?s:"";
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
            v.put(Events.DESCRIPTION,note);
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
                "calendar_id=? AND (eventStatus IS NULL OR eventStatus<>2) AND deleted=0",new String[]{""+id},"begin ASC")){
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
        return Map.of("id",id,"incoming",connectionMatches(calendar),"scope",prefs.getString("scope",""),"name",calendar.get("name"),"write",calendar.get("write"),"events",rows);
    }
}
