package br.com.miauapps.miau_couple;
import java.time.*;
public final class EventTimesTest {
    public static void main(String[] args){
        var now=ZonedDateTime.parse("2027-01-01T12:00:00-03:00[America/Fortaleza]");
        var local=new EventTimes(now);
        var google=new EventTimes(now);
        local.event("2027-01-05","Duo/1|M|14:30|15:30|NONE||\n");
        google.event("2027-01-05","Duo/1|G|||NONE||\n14:30");
        var start=now.plusDays(4).plusMinutes(150);
        if(!local.alarms.equals(google.alarms)||local.alarms.size()!=2)throw new AssertionError("Google and Duo");
        for(int lead:new int[]{24,3})if(!local.alarms.contains(start.minusHours(lead).toInstant().toEpochMilli()+":"+lead))throw new AssertionError("Wrong offset");
        local.event("2027-01-05","Duo/1|M|14:30|15:30|NONE||\n");
        if(local.alarms.size()!=2)throw new AssertionError("Duplicate");
        var full=new EventTimes(now);
        full.event("2027-01-02","");
        if(full.alarms.size()!=1||!full.alarms.contains(now.plusHours(9).toInstant().toEpochMilli()+":3"))throw new AssertionError("Past or all-day alert");
        full.event("2025-02-01","Duo/1|M|12:30|13:30|WEEKLY||\n");
        if(full.alarms.size()<100)throw new AssertionError("Recurring");
        System.out.println("EventTimes passed");
    }
}
