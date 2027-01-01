package br.com.miauapps.miau_couple;

import java.time.*;
import java.util.*;

/** Only the trigger and lead time leave the unlocked calendar projection. */
final class EventTimes {
    private final ZonedDateTime now;
    final Set<String> alarms = new HashSet<>();
    EventTimes(ZonedDateTime now){this.now=now;}

    void add(LocalDate day, LocalTime time) {
        var start=day.atTime(time).atZone(now.getZone());
        for(int hours:new int[]{24,3}){
            var trigger=start.minusHours(hours);
            if(trigger.isAfter(now))alarms.add(trigger.toInstant().toEpochMilli()+":"+hours);
        }
    }

    void event(String date,String note){
        try {
            LocalDate first=LocalDate.parse(date);
            LocalTime time=LocalTime.MIDNIGHT;
            String rule="NONE";
            int line=note.indexOf('\n');
            if(line>=0){
                String[] f=note.substring(0,line).split("\\|",7);
                if(f.length==7&&f[0].equals("Duo/1")){
                    rule=f[4];
                    String clock=f[2];
                    // Older Google imports put HH:mm on the second line.
                    if(clock.isEmpty()&&f[1].equals("G"))clock=note.substring(line+1).trim();
                    if(!clock.isEmpty())time=LocalTime.parse(clock);
                }
            }
            if(rule.equals("NONE")){add(first,time);return;}
            LocalDate today=now.toLocalDate();
            LocalDate from=first.isAfter(today)?first:today;
            LocalDate end=from.plusYears(1).plusDays(2);
            for(LocalDate d=from;d.isBefore(end);d=d.plusDays(1)){
                boolean matches=switch(rule){
                    case "DAILY" -> true;
                    case "WEEKLY" -> d.getDayOfWeek()==first.getDayOfWeek();
                    case "MONTHLY" -> d.getDayOfMonth()==first.getDayOfMonth();
                    case "YEARLY" -> MonthDay.from(d).equals(MonthDay.from(first));
                    default -> d.equals(first);
                };
                if(matches)add(d,time);
            }
        }catch(DateTimeException ignored){/* One invalid record cannot suppress other reminders. */}
    }
}
