package br.com.miauapps.miau_couple;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.*;

/** Typed local channel, disabled until all resource UI and Android QA are ready. */
final class SharedBridge {
    // Pure Java default remains OFF; Android obtains the isolated build flag.
    static final boolean ENABLED = false;
    static boolean legacyMethodAllowed(boolean sharedTest,String method) {
        return !sharedTest||"requestCamera".equals(method)||"takeScan".equals(method);
    }
    static boolean protocolAllowed(boolean sharedTest,LanPairing.Protocol protocol) {
        return protocol==(sharedTest?LanPairing.Protocol.SHARED:LanPairing.Protocol.LEGACY);
    }
    private static final int PAGE_LIMIT=32;
    record Connection(String phase,String message,String qr,String matrix,String code,String confirmationToken,
                      boolean sharedTransport,String pairingPhase,String epoch,String peer,boolean ready) {}
    interface Session {
        default void pauseReconnect(String epoch,String peer,boolean expected,boolean paused)throws Exception {throw new IOException("Reconnect preference unavailable");}
        default Map<String,Object> saveAutomatic(String expected,String personal,SharedJournal.AutoBatch batch) throws Exception {throw new IOException("Automatic save unavailable");}
        default void selectAutoAnswers(String epoch,String peer,SharedJournal.Version expected,
                long ownConsent,long peerConsent,boolean enabled)throws Exception {throw new IOException("Automatic answer preference unavailable");}
        default void seedCurrentProfile(String epoch,String peer,List<SharedJournal.ProfileSeed> seeds)throws Exception {
            throw new IOException("Current profile seed unavailable");
        }
        Connection sharedConnection() throws Exception;
        SharedJournal sharedProjection() throws Exception;
        void inviteShared() throws Exception;
        void connectShared(String qr) throws Exception;
        void confirmShared(String proof) throws Exception;
        void cancelShared() throws Exception;
        void forgetShared(String epoch,String peer) throws Exception;
        void allowSharedCategories(String epoch,String peer,Map<SharedJournal.Category,SharedJournal.GrantSelection> selection) throws Exception;
        void allowSharedAnswer(String epoch,String peer,String authorScope,String stableId,String displayedPrompt,boolean enabled,long localConsent,long peerConsent,long localRevision,long peerRevision) throws Exception;
        SharedJournal.SourceBinding reserveSharedSource(String epoch,String peer,SharedJournal.Category category,String source,String subject) throws Exception;
        void shareSharedSource(String epoch,String peer,String id,SharedJournal.Category category,String source,String subject,boolean deleted,List<String> fields,SharedJournal.Fence expected) throws Exception;
        SharedJournal.DailyAssignment assignSharedDaily(String epoch,String peer,String day,List<String> eligible,String digest) throws Exception;
    }
    static Object dispatch(boolean enabled,String method,Object arguments,Session session) throws Exception {
        if(method.equals("capabilities")) {
            none(arguments); List<String> resources=new ArrayList<>();
            if(enabled) for(var c:SharedJournal.Category.values()) resources.add(c.name());
            return Map.of("version",2,"enabled",enabled,"resources",resources);
        }
        if(!enabled) throw new IOException("Shared v2 is not enabled");
        switch(method) {
            case "saveAutomatic" -> {
                var m=exact(arguments,"epoch","peer","own","batchId","expected","personal","changes");
                Scope scope=bound(session,m);
                String own=pin(text(m,"own",64));
                if(!scope.journal().own().equals(own))throw invalid("Wrong local automatic owner");
                if(!(m.get("changes") instanceof List<?> items)||items.isEmpty()||items.size()>64)
                    throw invalid("Automatic change count");
                List<SharedJournal.AutoChange> changes=new ArrayList<>();
                for(Object raw:items) {
                    if(!(raw instanceof Map<?,?> preview)||!(preview.get("kind") instanceof String kindText)||kindText.length()>16)
                        throw invalid("Automatic change kind");
                    var kind=SharedJournal.AutoKind.valueOf(kindText);
                    var item=kind.waiting()
                            ?exact(raw,"kind","category","source","question","payload","proof","waitingPolicy","waitingBinding","waitingLocalReveal","waitingPeerReveal")
                            :exact(raw,"kind","category","source","question","payload","proof");
                    var category=category(text(item,"category",16));
                    String subject="";
                    List<String> fields;
                    if(category==SharedJournal.Category.ANSWER) {
                        var q=exact(item.get("question"),"authorScope","questionId","prompt");
                        String prompt=text(q,"prompt",1600);
                        subject=SharedJournal.answerSubject(text(q,"authorScope",64),text(q,"questionId",160),prompt);
                        if(kind.deleting()) {exact(item.get("payload"));fields=List.of();}
                        else {
                            var p=exact(item.get("payload"),"prompt","response","when");
                            if(!prompt.equals(text(p,"prompt",1600)))throw invalid("Automatic answer prompt changed");
                            fields=List.of(prompt,text(p,"response",6000),text(p,"when",40));
                        }
                    } else {
                        exact(item.get("question"));
                        if(kind.deleting()){exact(item.get("payload"));fields=List.of();}
                        else fields=typedFields(category,item.get("payload"));
                    }
                    changes.add(new SharedJournal.AutoChange(kind,category,text(item,"source",160),subject,fields,
                            proof(item.get("proof"),false),kind.waiting()?revision(item,"waitingPolicy"):0,
                            kind.waiting()?text(item,"waitingBinding",36):"",
                            kind.waiting()?revision(item,"waitingLocalReveal"):0,
                            kind.waiting()?revision(item,"waitingPeerReveal"):0));
                }
                var batch=new SharedJournal.AutoBatch(uuid(text(m,"batchId",36)),scope.epoch(),own,scope.peer(),changes);
                return session.saveAutomatic(text(m,"expected",AutoSnapshot.MAX_BYTES),text(m,"personal",AutoSnapshot.MAX_BYTES),batch);
            }
            case "pauseReconnect" -> {
                var m=exact(arguments,"epoch","peer","expected","paused");var scope=bound(session,m);
                session.pauseReconnect(scope.epoch(),scope.peer(),bool(m,"expected"),bool(m,"paused"));return null;
            }
            case "connection" -> { none(arguments); return status(session); }
            case "invite" -> { none(arguments); session.inviteShared(); return null; }
            case "connect" -> { session.connectShared(text(exact(arguments,"qr"),"qr",200)); return null; }
            case "confirm" -> { session.confirmShared(text(exact(arguments,"proof"),"proof",80)); return null; }
            case "cancel" -> { none(arguments); session.cancelShared(); return null; }
            case "forget" -> {
                var m=exact(arguments,"epoch","peer");
                session.forgetShared(uuid(text(m,"epoch",36)),pin(text(m,"peer",64))); return null;
            }
            case "allow" -> {
                var m=exact(arguments,"epoch","peer","selection"); var scope=bound(session,m);
                if(!(m.get("selection") instanceof Map<?,?> values) || values.isEmpty()
                        || values.size()>SharedJournal.Category.values().length) throw invalid("Category selection");
                var selection=new EnumMap<SharedJournal.Category,SharedJournal.GrantSelection>(SharedJournal.Category.class);
                for(var e:values.entrySet()) {
                    if(!(e.getKey() instanceof String key)) throw invalid("Category selection type");
                    var value=exact(e.getValue(),"allowed","localRevision","peerRevision");
                    selection.put(category(key),new SharedJournal.GrantSelection(bool(value,"allowed"),
                            revision(value,"localRevision"),revision(value,"peerRevision")));
                }
                session.allowSharedCategories(scope.epoch(),scope.peer(),selection); return null;
            }
            case "profileSeedStatus" -> {
                var scope=bound(session,exact(arguments,"epoch","peer"));var j=scope.journal();
                Map<String,Object> out=new HashMap<>();
                for(var category:List.of(SharedJournal.Category.NAME,SharedJournal.Category.DATES)) {
                    out.put(category.name(),Map.of("seeded",j.profileSeeded(category),
                            "localConsent",j.localConsent(category).number(),
                            "peerConsent",j.remoteConsent(category).number()));
                }
                return out;
            }
            case "seedCurrentProfile" -> {
                var m=exact(arguments,"epoch","peer","selection");var scope=bound(session,m);
                if(!(m.get("selection") instanceof Map<?,?> values)||values.isEmpty()||values.size()>2)
                    throw invalid("Current profile selection");
                List<SharedJournal.ProfileSeed> seeds=new ArrayList<>();
                for(var e:values.entrySet()) {
                    if(!(e.getKey() instanceof String key))throw invalid("Current profile category");
                    var c=category(key);
                    if(c!=SharedJournal.Category.NAME&&c!=SharedJournal.Category.DATES)
                        throw invalid("Only current name and dates");
                    var item=exact(e.getValue(),"payload","proof");
                    seeds.add(new SharedJournal.ProfileSeed(c,typedFields(c,item.get("payload")),proof(item.get("proof"),false)));
                }
                session.seedCurrentProfile(scope.epoch(),scope.peer(),seeds);return null;
            }
            case "autoAnswerState" -> {
                var scope=bound(session,exact(arguments,"epoch","peer"));
                var j=scope.journal();var choice=j.autoAnswerPolicy();
                return Map.of("allowed",choice.allowed(),"revision",choice.number(),
                        "localConsent",j.localConsent(SharedJournal.Category.ANSWER).number(),
                        "peerConsent",j.remoteConsent(SharedJournal.Category.ANSWER).number(),
                        "waiting",j.waitingAnswerCount());
            }
            case "selectAutoAnswers" -> {
                var m=exact(arguments,"epoch","peer","expectedAllowed","expectedRevision","localConsent","peerConsent","enabled");
                var scope=bound(session,m);
                session.selectAutoAnswers(scope.epoch(),scope.peer(),
                        new SharedJournal.Version(revision(m,"expectedRevision"),bool(m,"expectedAllowed")),
                        revision(m,"localConsent"),revision(m,"peerConsent"),bool(m,"enabled"));
                return null;
            }
            case "waitingAnswerSource", "newAnswerEligible" -> {
                var m=exact(arguments,"epoch","peer","source","authorScope","questionId","prompt");
                var scope=bound(session,m);var j=scope.journal();
                String q=SharedJournal.answerSubject(text(m,"authorScope",64),text(m,"questionId",160),text(m,"prompt",1600));
                String source=text(m,"source",160);
                boolean waiting=method.equals("waitingAnswerSource");
                var proof=waiting?j.waitingProof(source,q):j.newAnswerProof(source,q);
                String flag=waiting?"waiting":"eligible";
                return proof==null?Map.of(flag,false):Map.of(flag,true,"binding",proof.id(),
                        "localReveal",proof.localReveal(),"peerReveal",proof.peerReveal());
            }
            case "answerGrant" -> {
                var m=exact(arguments,"epoch","peer","authorScope","questionId","prompt");var scope=bound(session,m);
                var grant=scope.journal().answerGrant(SharedJournal.answerSubject(text(m,"authorScope",64),
                        text(m,"questionId",160),text(m,"prompt",1600)));
                return Map.of("localConsent",grant.localConsent(),"peerConsent",grant.peerConsent(),
                        "localRevision",grant.localReveal().number(),"peerRevision",grant.peerReveal().number(),
                        "localAllowed",grant.localReveal().allowed(),"peerAllowed",grant.peerReveal().allowed());
            }
            case "allowAnswer" -> {
                var m=exact(arguments,"epoch","peer","authorScope","questionId","prompt","enabled","expected"); var scope=bound(session,m);
                var expected=exact(m.get("expected"),"localConsent","peerConsent","localRevision","peerRevision");
                session.allowSharedAnswer(scope.epoch(),scope.peer(),text(m,"authorScope",64),
                        text(m,"questionId",160),text(m,"prompt",1600),bool(m,"enabled"),
                        revision(expected,"localConsent"),revision(expected,"peerConsent"),
                        revision(expected,"localRevision"),revision(expected,"peerRevision")); return null;
            }
            case "lookupRecord" -> {
                var m=exact(arguments,"epoch","peer","source","category");var scope=bound(session,m);
                var c=category(text(m,"category",16));
                if(c==SharedJournal.Category.ANSWER||c==SharedJournal.Category.DAILY) throw invalid("Use explicit answer/daily");
                var source=text(m,"source",160);var binding=scope.journal().lookupSource(c,source,"");
                return binding==null?Map.of("found",false):Map.of("found",true,"id",binding.id(),"category",c.name(),"source",source);
            }
            case "lookupAnswer" -> {
                var m=exact(arguments,"epoch","peer","source","authorScope","questionId","prompt");var scope=bound(session,m);
                String subject=SharedJournal.answerSubject(text(m,"authorScope",64),text(m,"questionId",160),text(m,"prompt",1600));
                var source=text(m,"source",160);var binding=scope.journal().lookupSource(SharedJournal.Category.ANSWER,source,subject);
                return binding==null?Map.of("found",false):Map.of("found",true,"id",binding.id(),"category","ANSWER","source",source);
            }
            case "reserveRecord" -> {
                var m=exact(arguments,"epoch","peer","source","category"); var scope=bound(session,m);
                var c=category(text(m,"category",16));
                if(c==SharedJournal.Category.ANSWER || c==SharedJournal.Category.DAILY) throw invalid("Use explicit answer/daily");
                var b=session.reserveSharedSource(scope.epoch(),scope.peer(),c,text(m,"source",160),"");
                return Map.of("id",b.id(),"category",b.category().name(),"source",b.source());
            }
            case "reserveAnswer" -> {
                var m=exact(arguments,"epoch","peer","source","authorScope","questionId","prompt"); var scope=bound(session,m);
                String subject=SharedJournal.answerSubject(text(m,"authorScope",64),text(m,"questionId",160),text(m,"prompt",1600));
                var b=session.reserveSharedSource(scope.epoch(),scope.peer(),SharedJournal.Category.ANSWER,text(m,"source",160),subject);
                return Map.of("id",b.id(),"category",b.category().name(),"source",b.source());
            }
            case "questionCatalog" -> {
                var m=exact(arguments,"epoch","peer");var scope=bound(session,m);
                List<Map<String,Object>> list=new ArrayList<>();
                for(var q:scope.journal().questionCatalog()) {
                    list.add(Map.of("authorScope",q.sender(),"questionId",q.fields().get(0),"prompt",q.fields().get(1)));
                    if(list.size()>512)throw invalid("Question catalog limit");
                }
                return list;
            }
            case "recordProof" -> {
                var m=exact(arguments,"epoch","peer","category"); var scope=bound(session,m);
                var c=category(text(m,"category",16));
                if(c==SharedJournal.Category.ANSWER || c==SharedJournal.Category.DAILY) throw invalid("Use explicit answer/daily");
                return proofMap(scope.journal().currentProof(c,""));
            }
            case "answerProof" -> {
                var m=exact(arguments,"epoch","peer","authorScope","questionId","prompt"); var scope=bound(session,m);
                String subject=SharedJournal.answerSubject(text(m,"authorScope",64),text(m,"questionId",160),text(m,"prompt",1600));
                return proofMap(scope.journal().currentProof(SharedJournal.Category.ANSWER,subject));
            }
            case "queueRecord" -> {
                var m=exact(arguments,"epoch","peer","source","id","category","deleted","payload","proof"); var scope=bound(session,m);
                String id=uuid(text(m,"id",36)); var c=category(text(m,"category",16)); boolean removed=bool(m,"deleted");
                if(c==SharedJournal.Category.ANSWER || c==SharedJournal.Category.DAILY) throw invalid("Use explicit answer/daily");
                List<String> fields;
                if(removed) { exact(m.get("payload")); fields=List.of(); }
                else fields=typedFields(c,m.get("payload"));
                session.shareSharedSource(scope.epoch(),scope.peer(),id,c,text(m,"source",160),"",removed,fields,proof(m.get("proof"),removed)); return null;
            }
            case "queueAnswer" -> {
                var m=exact(arguments,"epoch","peer","source","id","authorScope","questionId","prompt","response","when","deleted","proof");
                var scope=bound(session,m); boolean removed=bool(m,"deleted");
                String response=text(m,"response",6000),when=text(m,"when",40),prompt=text(m,"prompt",1600);
                if(removed && (!response.isEmpty() || !when.isEmpty())) throw invalid("Delete contains response");
                String subject=SharedJournal.answerSubject(text(m,"authorScope",64),text(m,"questionId",160),prompt);
                session.shareSharedSource(scope.epoch(),scope.peer(),uuid(text(m,"id",36)),SharedJournal.Category.ANSWER,
                        text(m,"source",160),subject,removed,removed?List.of():List.of(prompt,response,when),proof(m.get("proof"),removed));
                return null;
            }
            case "dailyPool" -> {
                var m=exact(arguments,"epoch","peer","pool"); var scope=bound(session,m);
                Pool pool=pool(scope.journal(),m.get("pool"));
                return Map.of("digest",pool.digest(),"ids",pool.ids());
            }
            case "assignDaily" -> {
                var m=exact(arguments,"epoch","peer","day","poolDigest","pool"); var scope=bound(session,m);
                String day=text(m,"day",10);
                Pool pool=pool(scope.journal(),m.get("pool"));
                if(!pool.digest().equals(text(m,"poolDigest",64))) throw invalid("Question pool changed");
                var a=session.assignSharedDaily(scope.epoch(),scope.peer(),day,pool.ids(),pool.digest());
                return Map.of("day",a.day(),"questionId",a.questionId(),"poolDigest",a.poolDigest());
            }
            case "records" -> {
                var m=exact(arguments,"epoch","peer","category","offset","limit","token"); var scope=bound(session,m);
                return page(scope.journal(),category(text(m,"category",16)),integer(m,"offset",0,SharedJournal.MAX_RECORDS),
                        integer(m,"limit",1,PAGE_LIMIT),text(m,"token",64));
            }
            default -> throw invalid("Unknown shared method");
        }
    }
    private static Map<String,Object> proofMap(SharedJournal.Fence f) {
        return Map.of("localConsent",f.senderConsent(),"peerConsent",f.receiverConsent(),
                "localReveal",f.senderReveal(),"peerReveal",f.receiverReveal());
    }
    private static long revision(Map<String,Object> m,String key) {
        Object x=m.get(key);
        if (!(x instanceof Integer || x instanceof Long)) throw invalid("Proof revision");
        return ((Number)x).longValue();
    }
    private static SharedJournal.Fence proof(Object raw,boolean removed) {
        if (removed && raw instanceof Map<?,?> m && m.isEmpty()) return null;
        var m=exact(raw,"localConsent","peerConsent","localReveal","peerReveal");
        return new SharedJournal.Fence(revision(m,"localConsent"),revision(m,"peerConsent"),
                revision(m,"localReveal"),revision(m,"peerReveal"));
    }
    private record Scope(String epoch,String peer,SharedJournal journal) {}
    private static Scope bound(Session session,Map<String,Object> m) throws Exception {
        String epoch=uuid(text(m,"epoch",36)),peer=pin(text(m,"peer",64));
        SharedJournal j=session.sharedProjection(); // exact READY, foreground + unlocked
        if(!j.epoch().equals(epoch)||!j.peer().equals(peer)) throw new IOException("Shared pair changed");
        return new Scope(epoch,peer,j);
    }
    private static Map<String,Object> status(Session session) throws Exception {
        Connection c=session.sharedConnection(); Map<String,Object> out=new HashMap<>();
        out.put("phase",c.phase());out.put("message",c.message());out.put("qr",c.qr());out.put("matrix",c.matrix());
        out.put("code",c.code());out.put("confirmationToken",c.confirmationToken());out.put("sharedTransport",c.sharedTransport());
        out.put("pairingPhase",c.pairingPhase());out.put("ready",c.ready());out.put("epoch",c.epoch());out.put("peer",c.peer());
        out.put("own","");out.put("dailyCoordinator",false);
        out.put("reconnectAvailable",false);out.put("reconnectPaused",false);
        List<Map<String,Object>> grants=new ArrayList<>();
        if(c.ready()) {
            SharedJournal j=session.sharedProjection();
            if(!j.epoch().equals(c.epoch())||!j.peer().equals(c.peer())) throw new IOException("Shared pair changed");
            out.put("own",j.own());out.put("dailyCoordinator",j.dailyCoordinator());
            out.put("reconnectAvailable",!j.reconnectHost().isEmpty());out.put("reconnectPaused",j.reconnectPaused());
            var pending=j.pending();var received=j.peerProjection();
            for(var category:SharedJournal.Category.values())
                grants.add(Map.of("category",category.name(),"localAllowed",j.localConsent(category).allowed(),
                        "peerAllowed",j.remoteConsent(category).allowed(),
                        "localRevision",j.localConsent(category).number(),"peerRevision",j.remoteConsent(category).number(),
                        "pending",pending.stream().filter(r->r.category()==category).count(),
                        "received",received.stream().filter(r->r.category()==category).count()));
        }
        out.put("grants",grants);return out;
    }
    private static Map<String,Object> page(SharedJournal j,SharedJournal.Category category,int offset,int limit,String token) throws Exception {
        List<SharedJournal.Change> records=new ArrayList<>();
        for(var r:j.peerProjection()) if(r.category()==category) records.add(r);
        MessageDigest md=MessageDigest.getInstance("SHA-256");
        String head=j.epoch()+"/"+j.peer()+"/"+category.name()+"/"+j.localConsent(category).number()+"/"+j.remoteConsent(category).number()+"\n";
        md.update(head.getBytes(StandardCharsets.US_ASCII));
        for(var r:records) md.update((r.id()+"/"+r.revision()+"/"+r.fence()+"\n").getBytes(StandardCharsets.US_ASCII));
        String revision=LanState.hex(md.digest(),32);
        if((offset>0||!token.isEmpty())&&!revision.equals(token)) throw new IOException("Projection changed; refresh");
        if(offset>records.size()) throw invalid("Page offset");
        int end=Math.min(records.size(),offset+limit); List<Map<String,Object>> out=new ArrayList<>();
        for(int i=offset;i<end;i++) {
            var r=records.get(i);
            out.add(Map.of("id",r.id(),"author",r.sender(),"category",r.category().name(),
                    "revision",r.revision(),"subject",j.displaySubject(r),"payload",typedProjection(r)));
        }
        return Map.of("token",revision,"nextOffset",end==records.size()?-1:end,"records",out);
    }
    private record Pool(String digest,List<String> ids) {}
    /** Local catalog only. No free-form custom text is sent over the wire. */
    private static Pool pool(SharedJournal j,Object raw) throws Exception {
        if(!(raw instanceof List<?> questions)||questions.isEmpty()||questions.size()>512)
            throw invalid("Question pool size");
        TreeMap<String,String> rows=new TreeMap<>();
        for(Object item:questions) {
            var q=exact(item,"authorScope","questionId","prompt");
            String author=text(q,"authorScope",64),id=text(q,"questionId",160),prompt=text(q,"prompt",1600);
            if(!author.equals("builtin")&&!j.knownCustomQuestion(author,id,prompt))
                throw invalid("Unconfirmed custom question edition");
            String qualified=author+":"+id;
            if(!qualified.matches("[A-Za-z0-9._:-]{1,160}")) throw invalid("Daily ID limit");
            String ref=SharedJournal.answerSubject(author,id,prompt);
            if(rows.put(qualified,ref)!=null) throw invalid("Duplicate question");
        }
        MessageDigest digest=MessageDigest.getInstance("SHA-256");
        digest.update("miau-daily-pool-v2\n".getBytes(StandardCharsets.US_ASCII));
        for(var row:rows.entrySet())
            digest.update((row.getKey()+"="+row.getValue()+"\n").getBytes(StandardCharsets.US_ASCII));
        return new Pool(LanState.hex(digest.digest(),32),new ArrayList<>(rows.keySet()));
    }

    private static List<String> typedFields(SharedJournal.Category c,Object raw) {
        return switch(c) {
            case QUESTION -> {var x=exact(raw,"questionId","prompt");yield List.of(text(x,"questionId",160),text(x,"prompt",1600));}
            case MOOD -> {
                if (raw instanceof Map<?,?> m && m.size() == 2) {
                    var x = exact(raw, "day", "mood");
                    yield List.of(text(x, "day", 10), text(x, "mood", 24));
                }
                var x = exact(raw, "day", "mood", "extras", "note", "needs");
                String day = text(x, "day", 10), mood = text(x, "mood", 24);
                String extras = text(x, "extras", 64), note = text(x, "note", 500), needs = text(x, "needs", 160);
                yield (extras.isEmpty() && note.isEmpty() && needs.isEmpty())
                    ? List.of(day, mood)
                    : List.of(day, mood, extras, note, needs);
            }
            case CALENDAR -> { var x=exact(raw,"day","title","note");yield List.of(text(x,"day",10),text(x,"title",640),text(x,"note",4000)); }
            case INTIMACY -> { var x=exact(raw,"day");yield List.of(text(x,"day",10)); }
            case MEMORY,PLAN,LIST,GIFT -> {
                var x=exact(raw,"title","note","day","done","listCategory");
                yield List.of(text(x,"title",640),text(x,"note",4000),text(x,"day",10),bool(x,"done")?"1":"0",text(x,"listCategory",32));
            }
            case DATES -> { var x=exact(raw,"mode","start","wedding");yield List.of(text(x,"mode",16),text(x,"start",10),text(x,"wedding",10)); }
            case NAME -> { var x=exact(raw,"displayName");yield List.of(text(x,"displayName",320)); }
            default -> throw invalid("Wrong typed record");
        };
    }
    private static Map<String,Object> typedProjection(SharedJournal.Change r) {
        var f=r.fields();
        return switch(r.category()) {
            case QUESTION -> Map.of("questionId",f.get(0),"prompt",f.get(1));
            case MOOD -> f.size()==5
                ? Map.of("day",f.get(0),"mood",f.get(1),"extras",f.get(2),"note",f.get(3),"needs",f.get(4))
                : Map.of("day",f.get(0),"mood",f.get(1));
            case CALENDAR -> Map.of("day",f.get(0),"title",f.get(1),"note",f.get(2));
            case INTIMACY -> Map.of("day",f.get(0));
            case ANSWER -> Map.of("prompt",f.get(0),"response",f.get(1),"when",f.get(2));
            case MEMORY,PLAN,LIST,GIFT -> Map.of("title",f.get(0),"note",f.get(1),"day",f.get(2),"done",f.get(3).equals("1"),"listCategory",f.get(4));
            case DATES -> Map.of("mode",f.get(0),"start",f.get(1),"wedding",f.get(2));
            case NAME -> Map.of("displayName",f.get(0));
            case DAILY -> Map.of("day",r.subject(),"questionId",f.get(0),"poolDigest",f.get(1));
        };
    }
    private static void none(Object x) { if(x!=null) throw invalid("Unexpected channel arguments"); }
    private static Map<String,Object> exact(Object raw,String... keys) {
        if(!(raw instanceof Map<?,?> value)||value.size()!=keys.length) throw invalid("Wrong argument shape");
        Set<String> allowed=new HashSet<>(Arrays.asList(keys));Map<String,Object> out=new HashMap<>();
        for(var e:value.entrySet()) {
            if(!(e.getKey() instanceof String key)||!allowed.remove(key)||e.getValue()==null) throw invalid("Unknown/null field");
            out.put(key,e.getValue());
        }
        if(!allowed.isEmpty()) throw invalid("Missing fields");
        return out;
    }
    private static String text(Map<String,Object> m,String key,int max) {
        if(!(m.get(key) instanceof String v)||v.length()>max) throw invalid("Invalid string");return v;
    }
    private static boolean bool(Map<String,Object> m,String key) {
        if(!(m.get(key) instanceof Boolean v)) throw invalid("Invalid boolean");return v;
    }
    private static int integer(Map<String,Object> m,String key,int min,int max) {
        Object v=m.get(key);if(!(v instanceof Integer)&&!(v instanceof Long)) throw invalid("Invalid integer");
        long n=((Number)v).longValue();if(n<min||n>max) throw invalid("Integer bounds");return(int)n;
    }
    private static SharedJournal.Category category(String s) { return SharedJournal.Category.valueOf(s); }
    private static String uuid(String s) { if(!LanState.validId(s)) throw invalid("Invalid ID");return s; }
    private static String pin(String s) { if(!LanState.validPin(s)) throw invalid("Invalid peer");return s; }
    private static IllegalArgumentException invalid(String s) { return new IllegalArgumentException(s); }
}
