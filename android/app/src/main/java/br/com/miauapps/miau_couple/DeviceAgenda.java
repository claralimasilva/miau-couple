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

    private record Schedule(long start,long end,boolean full,String zone,String place,
                            String rule,String duration,String note,Set<Integer> alerts){
        static Schedule parse(LocalDate day,String raw){
            int line=raw.indexOf('\n');
            String[] f=line<0?new String[0]:raw.substring(0,line).split("\\|",7);
            boolean modern=f.length==7&&f[0].equals("Duo/1")&&f[1].equals("M")
                &&Set.of("NONE","DAILY","WEEKLY","MONTHLY","YEARLY").contains(f[4]);
            boolean full=!modern||f[2].isEmpty();
            ZoneId zone=full?ZoneId.of("UTC"):ZoneId.systemDefault();
            var start=full?day.atStartOfDay(zone):day.atTime(LocalTime.parse(f[2])).atZone(zone);
            var end=full?start.plusDays(1):day.atTime(LocalTime.parse(f[3])).atZone(zone);
            if(!end.isAfter(start))throw new IllegalArgumentException();
            String rule=modern&&!f[4].equals("NONE")?"FREQ="+f[4]:null;
            String duration=rule==null?null:full?"P1D":"PT"+Duration.between(start,end).getSeconds()+"S";
            var alerts=new TreeSet<Integer>();
            if(modern&&!f[5].isEmpty())for(String value:f[5].split(",")){
                int minutes=Integer.parseInt(value);
                if(!Set.of(5,10,15,30,60,120,1440,2880).contains(minutes))throw new IllegalArgumentException();
                alerts.add(minutes);
            }
            return new Schedule(start.toInstant().toEpochMilli(),end.toInstant().toEpochMilli(),full,
                zone.getId(),modern?f[6]:"",rule,duration,modern?raw.substring(line+1):raw,alerts);
        }
    }

    private static String text(String value){return value==null?"":value;}
    private record Row(long id,long start,long end,String title,String note,String place,
                       String rule,String duration,boolean full,String zone){
        boolean matches(String name,Schedule s){
            return name.equals(title)&&start==s.start&&full==s.full&&s.note.equals(text(note))
                &&s.place.equals(text(place))&&text(s.rule).equals(text(rule))
                &&(full||s.zone.equals(zone))&&(s.rule==null?end==s.end:s.duration.equals(duration));
        }
    }

    private Set<Integer> reminders(long eventId){
        var result=new HashSet<Integer>();
        try(var c=provider.query(Reminders.CONTENT_URI,new String[]{Reminders.MINUTES},
                "event_id=? AND method=?",new String[]{""+eventId,""+Reminders.METHOD_ALERT},null)){
            if(c==null)throw new IllegalStateException();
            while(c.moveToNext())result.add(c.getInt(0));
        }
        return result;
    }

    private static final String OWNED=Events.CALENDAR_ID+"=? AND "+Events.CUSTOM_APP_PACKAGE+"=? AND "+Events.CUSTOM_APP_URI+"=? AND deleted=0";
    private void write(long id,String uri,Row old,String title,Schedule s){
        if(old!=null&&old.matches(title,s)&&reminders(old.id).equals(s.alerts))return;
        var v=new ContentValues();
        v.put(Events.DTSTART,s.start);
        if(s.rule==null)v.put(Events.DTEND,s.end);else v.putNull(Events.DTEND);
        v.put(Events.DURATION,s.duration);
        v.put(Events.RRULE,s.rule);
        v.put(Events.ALL_DAY,s.full?1:0);
        v.put(Events.EVENT_TIMEZONE,s.zone);
        v.put(Events.EVENT_LOCATION,s.place);
        v.put(Events.TITLE,title);
        v.put(Events.DESCRIPTION,s.note);
        v.put(Events.HAS_ALARM,s.alerts.isEmpty()?0:1);
        var ops=new ArrayList<ContentProviderOperation>();
        if(old==null){
            v.put(Events.CALENDAR_ID,id);
            v.put(Events.CUSTOM_APP_PACKAGE,app);
            v.put(Events.CUSTOM_APP_URI,uri);
            ops.add(ContentProviderOperation.newInsert(Events.CONTENT_URI).withValues(v).build());
        }else{
            ops.add(ContentProviderOperation.newUpdate(ContentUris.withAppendedId(Events.CONTENT_URI,old.id))
                .withSelection(OWNED,new String[]{""+id,app,uri}).withExpectedCount(1).withValues(v).build());
            ops.add(ContentProviderOperation.newDelete(Reminders.CONTENT_URI)
                .withSelection("event_id=? AND method=?",new String[]{""+old.id,""+Reminders.METHOD_ALERT}).build());
        }
        for(int minutes:s.alerts){
            var op=ContentProviderOperation.newInsert(Reminders.CONTENT_URI)
                .withValue(Reminders.METHOD,Reminders.METHOD_ALERT).withValue(Reminders.MINUTES,minutes);
            if(old==null)op.withValueBackReference(Reminders.EVENT_ID,0);
            else op.withValue(Reminders.EVENT_ID,old.id);
            ops.add(op.build());
        }
        try{provider.applyBatch(android.provider.CalendarContract.AUTHORITY,ops);}
        catch(android.os.RemoteException|OperationApplicationException e){throw new IllegalStateException(e);}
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

        var managed=new HashMap<String,Row>();
        var occupied=new HashSet<String>();
        var legacyTimes=new HashSet<String>();
        try(var c=provider.query(Events.CONTENT_URI,new String[]{Events._ID,Events.DTSTART,Events.DTEND,
                Events.TITLE,Events.DESCRIPTION,Events.CUSTOM_APP_PACKAGE,Events.CUSTOM_APP_URI,
                Events.EVENT_LOCATION,Events.RRULE,Events.DURATION,Events.ALL_DAY,Events.EVENT_TIMEZONE},
                "calendar_id=? AND deleted=0",new String[]{""+id},null)){
            if(c==null)throw new IllegalStateException();
            while(c.moveToNext()){
                String uri=c.getString(6);
                if(app.equals(c.getString(5))&&uri!=null&&uri.startsWith(prefix))
                    managed.put(uri,new Row(c.getLong(0),c.getLong(1),c.getLong(2),c.getString(3),c.getString(4),
                        c.getString(7),c.getString(8),c.getString(9),c.getInt(10)!=0,c.getString(11)));
                else {
                    occupied.add(c.getLong(1)+"/"+c.getString(3));
                    if(c.getInt(10)==0){
                        var at=Instant.ofEpochMilli(c.getLong(1)).atZone(ZoneId.systemDefault());
                        legacyTimes.add(at.toLocalDate()+"/"+c.getString(3)+"/"+at.toLocalTime().withSecond(0).withNano(0));
                    }
                }
            }
        }
        for(var event:journal.calendarProjection()){
            String uri=prefix+tag(event.id());
            var old=managed.remove(uri);
            if(journal.fromGoogle(event))continue;
            var fields=event.fields();
            // Pre-upgrade imports stored only HH:mm in the note.
            if(old==null&&legacyTimes.contains(String.join("/",fields)))continue;
            var schedule=Schedule.parse(LocalDate.parse(fields.get(0)),fields.get(2));
            String title=fields.get(1);
            if(!occupied.add(schedule.start+"/"+title)&&old==null)continue;
            write(id,uri,old,title,schedule);
        }
        for(var entry:managed.entrySet()){
            if(provider.delete(ContentUris.withAppendedId(Events.CONTENT_URI,entry.getValue().id()),OWNED,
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
            // Re-selecting the same calendar must preserve both grants.
            if(id!=selected()){
                prefs.edit().clear().putLong("calendar",id).apply();
                invalidate();
            }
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
            if(note.startsWith("Duo/1|G|"))return false;
            var schedule=Schedule.parse(day,note);
            long start=schedule.start;
            try(var c=provider.query(Events.CONTENT_URI,new String[]{"_id"},
                    "calendar_id=? AND dtstart=? AND title=? AND deleted=0",
                    new String[]{""+id,""+start,title},null)){
                if(c==null)throw new IllegalStateException();
                if(c.moveToFirst())return false;
            }
            write(id,"miau://copy/"+UUID.randomUUID(),null,title,schedule);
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
                    var until=Instant.ofEpochMilli(c.getLong(1)).atZone(zone);
                    rows.add(Map.of("endTime",!full&&d.equals(until.toLocalDate())?until.toLocalTime().withSecond(0).withNano(0).toString():"",
                            "day",d.toString(),"title",title==null||title.trim().isEmpty()?"Sem título":title,
                            "time",full?"Dia todo":d.equals(from.toLocalDate())?from.toLocalTime().withSecond(0).withNano(0).toString():"Em andamento"));
                }
            }
        }
        return Map.of("id",id,"incoming",connectionMatches(calendar),"scope",prefs.getString("scope",""),"name",calendar.get("name"),"write",calendar.get("write"),"events",rows);
    }
}
