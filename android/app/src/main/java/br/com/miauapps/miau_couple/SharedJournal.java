package br.com.miauapps.miau_couple;

import java.io.*;
import java.nio.ByteBuffer;
import java.nio.CharBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.LocalDate;
import java.time.format.DateTimeParseException;
import java.util.*;

/**
 * Detached v2 synchronization core. No Android, sockets, credentials or I/O.
 *
 * Every transition returns a new journal. The caller must atomically encrypt and
 * persist its encoding BEFORE emitting a message/receipt or updating the UI.
 * Call only from the authenticated peer/epoch and generation-fenced LAN session.
 * Local application history is separate; never serialize CoupleData into frames.
 *
 * There is intentionally no production bridge to this class yet. Merely pairing
 * a v1 client does not enable any v2 category or reveal.
 */
final class SharedJournal {
    static final int MAX_FRAME_BYTES = 16 * 1024;
    static final int MAX_STATE_BYTES = 4 * 1024 * 1024;
    // Reject malformed counts before allocating, but let the encrypted byte
    // budget, not an arbitrary number of days/records, determine capacity.
    // Every serialized slot has at least 48 bytes; every reveal frame at
    // least 128. Keep a separate actual control-byte budget so asynchronous
    // snapshots can be split into a bounded number of relay envelopes.
    static final int MAX_RECORDS = MAX_STATE_BYTES / 48;
    static final int MAX_REVEAL_CONTROL_BYTES = 2 * 1024 * 1024;
    static final int MAX_REVEALS = MAX_REVEAL_CONTROL_BYTES / 128;
    private static final int FRAME_MAGIC = 0x4d435032;  // MCP2
    private static final int STATE_MAGIC = 0x4d434a32;  // MCJ2
    private static final int LOCAL_MAGIC = 0x4d434c31;  // MCL1, encrypted local-only extension
    private static final int MAX_SOURCE_BINDINGS = MAX_STATE_BYTES / 48;
    private static final int AUTO_MAGIC = 0x4d434131; // MCA1 local-only receipt extension
    private static final int RECONNECT_MAGIC=0x4d435231; // MCR1 encrypted local endpoint
    private static final int RETIRED_CUSTOM_MAGIC=0x4d435131; // MCQ1 exact retired question editions
    private static final int MAX_RETIRED_CUSTOM=MAX_STATE_BYTES / 64;
    private static final int WAITING_ANSWER_MAGIC=0x4d435731; // MCW1 encrypted local reply intents
    private static final int MAX_WAITING_ANSWERS=256;
    static final int MAX_AUTO_RECEIPTS = 4096;
    private static final int MAX_CYCLE_USED = MAX_STATE_BYTES / 5;

    enum Category {
        MOOD, CALENDAR, INTIMACY, ANSWER, MEMORY, PLAN, LIST, GIFT, DATES, NAME, DAILY, QUESTION
    }

    record Version(long number, boolean allowed) {
        Version {
            if (number < 0 || (number == 0 && allowed))
                throw invalid("Invalid consent revision");
        }
        static final Version OFF = new Version(0, false);
        Version change(boolean allowed) {
            if (this.allowed == allowed) return this;
            return new Version(Math.addExact(number, 1), allowed);
        }
    }

    /** Wire fields are sender/receiver-relative, not the local device's view. */
    record Fence(long senderConsent, long receiverConsent,
                 long senderReveal, long receiverReveal) {
        Fence {
            if (senderConsent <= 0 || receiverConsent <= 0
                    || senderReveal < 0 || receiverReveal < 0
                    || ((senderReveal == 0) != (receiverReveal == 0)))
                throw invalid("Invalid consent fence");
        }
        Fence reversed() {
            return new Fence(receiverConsent, senderConsent, receiverReveal, senderReveal);
        }
    }

    interface Message {
        String epoch();
        String sender();
    }
    record Consent(String epoch, String sender, Category category,
                   Version value) implements Message {
        Consent {
            binding(epoch, sender);
            Objects.requireNonNull(category);
            Objects.requireNonNull(value);
        }
    }
    record Reveal(String epoch, String sender, String question,
                  long senderConsent, long receiverConsent,
                  Version value) implements Message {
        Reveal {
            binding(epoch, sender);
            answerRef(question);
            if (senderConsent <= 0 || receiverConsent <= 0) throw invalid("Reveal fence");
            Objects.requireNonNull(value);
        }
    }
    record Change(String epoch, String sender, String id, Category category,
                  long revision, String subject, boolean deleted,
                  List<String> fields, Fence fence) implements Message {
        Change {
            binding(epoch, sender);
            uuid(id);
            Objects.requireNonNull(category);
            if (revision <= 0) throw invalid("Invalid revision");
            Objects.requireNonNull(fence);
            fields = immutable(fields);
            validatePayload(category, subject, deleted, fields);
            if ((category == Category.ANSWER) != (fence.senderReveal() > 0))
                throw invalid("Answer reveal fence");
            if (category == Category.DAILY &&
                    (!id.equals(dailyId(epoch, subject)) || revision != 1 || deleted))
                throw invalid("Daily assignment immutable");
        }
    }
    /** Receipt has no record text. A receipt is accepted only for exactly a pending frame. */
    record Receipt(String epoch, String sender, String id, Category category,
                   long revision, String subject, Fence fence) implements Message {
        Receipt {
            binding(epoch, sender);
            uuid(id);
            Objects.requireNonNull(category);
            if (revision <= 0) throw invalid("Invalid receipt");
            Objects.requireNonNull(fence);
            SharedJournal.subject(category, subject);
            if ((category == Category.ANSWER) != (fence.senderReveal() > 0))
                throw invalid("Answer receipt reveal fence");
        }
    }

    // A stale/revoked record keeps only its owner-scoped ID and revision watermark.
    // Its content is dropped. This is not deletion of the author's local history.
    private record Slot(Category category, String subject, long revision,
                        Change change, boolean pending) {
        Slot {
            Objects.requireNonNull(category);
            SharedJournal.subject(category, subject);
            if (revision <= 0 || (pending && change == null))
                throw invalid("Invalid slot");
            if (change != null && (category != change.category()
                    || !subject.equals(change.subject()) || revision != change.revision()))
                throw invalid("Slot identity mismatch");
        }
        Slot retire() { return new Slot(category, subject, revision, null, false); }
        Slot delivered() { return new Slot(category, subject, revision, change, false); }
    }

    private final String epoch, own, peer;
    private final EnumMap<Category, Version> local = new EnumMap<>(Category.class);
    private final EnumMap<Category, Version> remote = new EnumMap<>(Category.class);
    // Reveal consent is an additional bilateral grant per question, not per library.
    private final TreeMap<String, Version> localReveals = new TreeMap<>();
    private final TreeMap<String, Version> remoteReveals = new TreeMap<>();
    // Retain the peer-authored version separately from local retirement.
    // A retired exact q2 never authorizes an answer again in this epoch.
    private final TreeSet<String> retiredCustom = new TreeSet<>();
    // Local explicit opt-in and answer intents never enter the wire codec.
    private Version autoAnswerPolicy=Version.OFF;
    private final TreeSet<String> autoOwnedReveals=new TreeSet<>();
    private final TreeMap<String,WaitingAnswer> waitingAnswers=new TreeMap<>();
    private final TreeMap<String, Slot> sent = new TreeMap<>();
    private final TreeMap<String, Slot> received = new TreeMap<>();

    // Local provenance only. Never included in frames or exported CoupleData.
    // Stored inside the same authenticated AtomicFile as the outbox.
    record SourceBinding(String id, Category category, String source, String subject, boolean retired) {
        SourceBinding {
            uuid(id);
            if (category == Category.DAILY) throw invalid("Daily is not a source item");
            if (!source.matches("[A-Za-z0-9._:-]{1,160}")) throw invalid("Local source identity");
            SharedJournal.subject(category, subject);
        }
        SourceBinding retire() { return new SourceBinding(id,category,source,subject,true); }
    }
    record Reservation(SharedJournal next, SourceBinding binding) {}
    record DailyAssignment(String day, String questionId, String poolDigest) {
        DailyAssignment {
            date(day,false); SharedJournal.questionId(questionId);
            if (!poolDigest.matches("[0-9a-f]{64}")) throw invalid("Question pool digest");
        }
    }
    record DailyResult(SharedJournal next, DailyAssignment assignment) {}
    private final TreeMap<String,SourceBinding> sourceBindings = new TreeMap<>();
    private final TreeMap<String,DailyAssignment> dailyAssignments = new TreeMap<>();
    private final TreeSet<String> cycleUsed = new TreeSet<>();
    private String cycleStart = "";
    private final TreeMap<String,String> autoReceipts = new TreeMap<>();
    private String reconnectHost="";
    private boolean reconnectPaused;

    SharedJournal(String epoch, String own, String peer) {
        binding(epoch, own);
        binding(epoch, peer);
        if (own.equals(peer)) throw invalid("Same device");
        this.epoch = epoch;
        this.own = own;
        this.peer = peer;
    }

    private SharedJournal(SharedJournal other) {
        this(other.epoch, other.own, other.peer);
        local.putAll(other.local);
        remote.putAll(other.remote);
        localReveals.putAll(other.localReveals);
        remoteReveals.putAll(other.remoteReveals);
        retiredCustom.addAll(other.retiredCustom);
        autoAnswerPolicy=other.autoAnswerPolicy;
        autoOwnedReveals.addAll(other.autoOwnedReveals);
        waitingAnswers.putAll(other.waitingAnswers);
        sent.putAll(other.sent);
        received.putAll(other.received);
        sourceBindings.putAll(other.sourceBindings);
        dailyAssignments.putAll(other.dailyAssignments);
        cycleUsed.addAll(other.cycleUsed);
        cycleStart=other.cycleStart;
        autoReceipts.putAll(other.autoReceipts);
        reconnectHost=other.reconnectHost;reconnectPaused=other.reconnectPaused;
    }

    String epoch() { return epoch; }
    String own() { return own; }
    String peer() { return peer; }
    boolean dailyCoordinator() { return own.compareTo(peer) < 0; }

    Version localConsent(Category category) { return local.getOrDefault(category, Version.OFF); }
    Version remoteConsent(Category category) { return remote.getOrDefault(category, Version.OFF); }
    boolean mutuallyAllowed(Category category) {
        return localConsent(category).allowed() && remoteConsent(category).allowed();
    }
    private Version localReveal(String question) {
        return localReveals.getOrDefault(question, Version.OFF);
    }
    private Version remoteReveal(String question) {
        Version raw = remoteReveals.getOrDefault(question, Version.OFF);
        return retiredCustom.contains(question) ? new Version(raw.number(), false) : raw;
    }
    boolean retiredAnswerEdition(String subject) {
        requireAnswerScope(subject);
        return retiredCustom.contains(subject);
    }
    // Complete current remote reveal snapshot used only by the v2 handshake.
    // Missing previously observed version is a rollback, not consent.
    Map<String, Version> remoteRevealVersions() {
        return Collections.unmodifiableMap(new TreeMap<>(remoteReveals));
    }

    List<Consent> consentFrames() {
        List<Consent> frames = new ArrayList<>();
        for (Category c : Category.values()) frames.add(new Consent(epoch, own, c, localConsent(c)));
        return immutable(frames);
    }
    List<Reveal> revealFrames() {
        if (!mutuallyAllowed(Category.ANSWER)) return List.of();
        List<Reveal> frames = new ArrayList<>();
        for (var e : localReveals.entrySet()) frames.add(new Reveal(epoch, own, e.getKey(),
                localConsent(Category.ANSWER).number(), remoteConsent(Category.ANSWER).number(), e.getValue()));
        return immutable(frames);
    }

    // A reveal wire frame: 4 bytes length, 4 magic, 1 type, two length-
    // prefixed identities, length-prefixed ASCII question, two longs, Version.
    // Question identifiers and prompt digests are validated ASCII.
    static int revealFrameBytes(String question) { return 146 + question.length(); }
    private static void validateRevealBudget(Map<String, Version> reveals) {
        long bytes=0;
        for(String question:reveals.keySet()) bytes+=revealFrameBytes(question);
        if(bytes>MAX_REVEAL_CONTROL_BYTES)throw new CapacityExceeded("Reveal control byte limit");
    }

    record GrantSelection(boolean allowed,long localRevision,long peerRevision) {
        GrantSelection {
            if(localRevision<0 || peerRevision<0) throw invalid("Grant revision");
        }
    }

    /** CAS all displayed grant revisions before any category change. */
    SharedJournal allowSelection(Map<Category,GrantSelection> selections) {
        if(selections.isEmpty()||selections.size()>Category.values().length)
            throw invalid("Grant selection");
        for(var e:selections.entrySet()) {
            GrantSelection choice=e.getValue();
            if(localConsent(e.getKey()).number()!=choice.localRevision()
                    || remoteConsent(e.getKey()).number()!=choice.peerRevision())
                throw invalid("Consent selection changed");
        }
        SharedJournal next=this;
        for(var e:selections.entrySet()) next=next.allow(e.getKey(),e.getValue().allowed());
        return next;
    }

    // Called only after the user compares and confirms the QR code.
    SharedJournal pairingDefaults() {
        SharedJournal next=this;
        for(Category c:Category.values())
            if(next.localConsent(c).number()==0)next=next.allow(c,true);
        return next.automaticAnswersOnFirstGrant();
    }

    SharedJournal automaticAnswersOnFirstGrant(){
        if(autoAnswerPolicy.number()!=0 || !mutuallyAllowed(Category.ANSWER) ||
            localConsent(Category.ANSWER).number()!=1 || remoteConsent(Category.ANSWER).number()!=1)
            return this;
        return selectAutoAnswers(autoAnswerPolicy,1,1,true);
    }

    SharedJournal allow(Category category, boolean value) {
        Version was = localConsent(category);
        Version next = was.change(value);
        if (was.equals(next)) return this;
        SharedJournal result = new SharedJournal(this);
        result.local.put(category, next);
        result.retireCategory(category);
        return result.checked();
    }

    SharedJournal accept(Consent message) {
        requirePeer(message);
        Version was = remoteConsent(message.category());
        if (!advances(was, message.value())) return this;
        SharedJournal result = new SharedJournal(this);
        result.remote.put(message.category(), message.value());
        result.retireCategory(message.category());
        return result.checked();
    }

    record AnswerGrant(long localConsent,long peerConsent,Version localReveal,Version peerReveal) {}
    AnswerGrant answerGrant(String question) {
        requireAnswerScope(question);
        if(!mutuallyAllowed(Category.ANSWER)) throw invalid("Answers not shared");
        return new AnswerGrant(localConsent(Category.ANSWER).number(),remoteConsent(Category.ANSWER).number(),
                localReveal(question),remoteReveal(question));
    }
    SharedJournal allowRevealSelection(String question,boolean value,long localConsent,long peerConsent,
                                       long localRevision,long peerRevision) {
        AnswerGrant old=answerGrant(question);
        if(old.localConsent()!=localConsent||old.peerConsent()!=peerConsent||
                old.localReveal().number()!=localRevision||old.peerReveal().number()!=peerRevision)
            throw invalid("Reveal selection changed");
        return allowReveal(question,value);
    }

    SharedJournal allowReveal(String question, boolean value) {
        requireAnswerScope(question);
        if(value)requireCurrentCustom(question,false);
        if (!mutuallyAllowed(Category.ANSWER)) throw invalid("Answers not shared");
        Version was = localReveal(question);
        Version next = was.change(value);
        if (was.equals(next) && !autoOwnedReveals.contains(question) &&
                (value || !hasWaitingSubject(question))) return this;
        SharedJournal result = new SharedJournal(this);
        result.autoOwnedReveals.remove(question); // explicit manual authority, not automatic
        if (!value) result.cancelWaitingSubject(question);
        if (!was.equals(next)) {
            result.localReveals.put(question, next);
            result.retireSubject(question);
        }
        return result.checked();
    }

    SharedJournal accept(Reveal message) {
        requirePeer(message);
        requireAnswerScope(message.question());
        if (!mutuallyAllowed(Category.ANSWER)
                || message.senderConsent() != remoteConsent(Category.ANSWER).number()
                || message.receiverConsent() != localConsent(Category.ANSWER).number())
            throw invalid("Old answer category consent");
        // A previously verified custom edition may be retired on this device
        // before its catalog update reaches the peer. Consume the authenticated
        // obsolete control only as raw rollback evidence; never authorize it.
        // Unknown true controls and conflicting actual revisions still fail.
        if (message.value().allowed() && !retiredCustom.contains(message.question()))
            requireCurrentCustom(message.question(), true);
        Version was = remoteReveals.getOrDefault(message.question(), Version.OFF);
        if (!advances(was, message.value())) return this;
        SharedJournal result = new SharedJournal(this);
        result.remoteReveals.put(message.question(), message.value());
        result.retireSubject(message.question());
        if (!message.value().allowed()) {
            result.cancelWaitingSubject(message.question());
            result.revokeUnusedAutomaticReveal(message.question());
        }
        return result.promoteWaiting(message.question()).checked();
    }

    private static boolean advances(Version previous, Version next) {
        if (next.number() < previous.number()) return false; // stale control ignored
        if (next.number() == previous.number()) {
            if (!next.equals(previous)) throw invalid("Conflicting consent");
            return false;
        }
        // A newer revision with same boolean can represent revoke+grant while offline.
        return true;
    }

    private void retireCategory(Category category) {
        if (category == Category.QUESTION) {
            for (Slot slot : sent.values()) retireCustomEdition(slot.change());
            for (Slot slot : received.values()) retireCustomEdition(slot.change());
            // Reveals may exist for a formerly confirmed edition even after
            // the record is already retired; keep the exact history blocked.
            for (String q : new ArrayList<>(localReveals.keySet()))
                if (!answerRef(q).scope().equals("builtin")) retireCustomSubject(q);
            for (var e : new ArrayList<>(remoteReveals.entrySet()))
                if (e.getValue().allowed() && !answerRef(e.getKey()).scope().equals("builtin"))
                    retireCustomSubject(e.getKey());
        }
        sent.replaceAll((id, s) -> s.category() == category ? s.retire() : s);
        received.replaceAll((id, s) -> s.category() == category ? s.retire() : s);
        if (category == Category.ANSWER) {
            localReveals.clear();
            remoteReveals.clear();
            retireAllWaiting();
            autoOwnedReveals.clear();
            autoAnswerPolicy=autoAnswerPolicy.change(false);
        }
        if(category==Category.QUESTION) {
            // Retire custom answer content and permissions while keeping
            // builtin question reveals independent. No custom history replay.
            sent.replaceAll((id,s)->s.category()==Category.ANSWER&&!answerRef(s.subject()).scope().equals("builtin")?s.retire():s);
            received.replaceAll((id,s)->s.category()==Category.ANSWER&&!answerRef(s.subject()).scope().equals("builtin")?s.retire():s);
            // Peer versions remain byte-exact authenticated observations.
            // The retired set, not a fabricated same-revision false, gates them.
        }
    }

    private void retireCustomEdition(Change previous) {
        if(previous==null||previous.deleted()||previous.category()!=Category.QUESTION)return;
        String q=answerSubject(previous.sender(),previous.fields().get(0),previous.fields().get(1));
        retireCustomSubject(q);
    }

    private void retireCustomSubject(String q) {
        if (answerRef(q).scope().equals("builtin")) throw invalid("Not a custom edition");
        retiredCustom.add(q);
        cancelWaitingSubject(q);
        autoOwnedReveals.remove(q);
        retireSubject(q);
        if (localReveals.containsKey(q)) localReveals.put(q, localReveal(q).change(false));
    }

    private void retireSubject(String question) {
        sent.replaceAll((id, s) -> s.category() == Category.ANSWER
                && s.subject().equals(question) ? s.retire() : s);
        received.replaceAll((id, s) -> s.category() == Category.ANSWER
                && s.subject().equals(question) ? s.retire() : s);
    }

    Fence currentProof(Category category,String subject) { return fence(category,subject); }

    private Fence fence(Category category, String subject) {
        if (!mutuallyAllowed(category)) throw invalid("Mutual consent required");
        long ownReveal = 0, peerReveal = 0;
        if (category == Category.ANSWER) {
            requireAnswerScope(subject);
            requireCurrentCustom(subject,false);
            Version a = localReveal(subject), b = remoteReveal(subject);
            if (!a.allowed() || !b.allowed()) throw invalid("Mutual reveal required");
            ownReveal = a.number(); peerReveal = b.number();
        }
        return new Fence(localConsent(category).number(), remoteConsent(category).number(),
                ownReveal, peerReveal);
    }

    /**
     * Only an explicit local user-authorized change enters the shared queue.
     * Pure projection from an old local snapshot is forbidden without consent.
     */
    SharedJournal queue(String id, Category category, String subject,
                        boolean deleted, List<String> fields) {
        uuid(id);
        Fence grant = fence(category, subject);
        Slot before = sent.get(id);
        sameSlot(before, category, subject);
        if (category == Category.DAILY) {
            if (!dailyCoordinator()) throw invalid("Only coordinator assigns daily question");
            if (before != null) throw invalid("Daily assignment already exists");
        }
        if (deleted && before == null) throw invalid("Cannot delete unknown shared ID");
        if (category == Category.QUESTION && before != null && before.change() != null
                && !deleted && !before.change().deleted() && before.change().fields().equals(fields)
                && isCurrent(before.change())) return this;
        long revision = before == null ? 1 : Math.addExact(before.revision(), 1);
        Change change = new Change(epoch, own, id, category, revision, subject,
                deleted, fields, grant);
        SharedJournal result = new SharedJournal(this);
        if(category==Category.QUESTION&&before!=null&&before.change()!=null&&
                (deleted||!before.change().fields().equals(fields)))result.retireCustomEdition(before.change());
        result.sent.put(id, new Slot(category, subject, revision, change, true));
        return result.checked();
    }

    private SourceBinding sourceBinding(Category category,String source) {
        for (SourceBinding b : sourceBindings.values()) {
            if (!b.retired() && b.category()==category && b.source().equals(source)) return b;
        }
        return null;
    }

    SourceBinding lookupSource(Category category,String source,String subject) {
        if (category==Category.ANSWER) requireAnswerScope(subject);
        if (!source.matches("[A-Za-z0-9._:-]{1,160}")) throw invalid("Local source identity");
        SourceBinding binding=sourceBinding(category,source);
        if (binding!=null&&!binding.subject().equals(subject)) throw invalid("Local subject changed");
        return binding;
    }

    /** Reserve before saving/displaying a new local item. It sends nothing. */
    Reservation reserveSource(Category category,String source,String subject,
                              java.util.function.Supplier<String> createId) {
        if (category==Category.ANSWER) requireAnswerScope(subject);
        SourceBinding old=sourceBinding(category,source);
        if (old!=null) {
            if (!old.subject().equals(subject)) throw invalid("Local subject changed");
            return new Reservation(this,old);
        }
        SourceBinding binding=new SourceBinding(createId.get(),category,source,subject,false);
        if (sourceBindings.containsKey(binding.id()) || sent.containsKey(binding.id()))
            throw invalid("Local network ID reused");
        SharedJournal next=new SharedJournal(this);
        next.sourceBindings.put(binding.id(),binding);
        return new Reservation(next.checked(),binding);
    }

    Reservation reserveSource(Category category,String source,String subject) {
        return reserveSource(category,source,subject,()->UUID.randomUUID().toString());
    }

    /** Explicit one-item action. Caller must verify the current local record.
     * Retry after lost local acknowledgement is idempotent under exactly the
     * same grant/payload. No old consent is carried into a new share. */
    SharedJournal shareSource(String id,Category category,String source,String subject,List<String> fields,Fence expected) {
        SourceBinding b=sourceBinding(category,source);
        if (b==null || !b.id().equals(id) || !b.subject().equals(subject))
            throw invalid("Local source reservation changed");
        Fence grant=fence(category,subject);
        if (!grant.equals(expected)) throw invalid("Sharing authorization changed");
        Slot slot=sent.get(id);
        if (slot!=null && slot.change()!=null && !slot.change().deleted()
                && slot.change().fence().equals(grant) && slot.change().fields().equals(fields))
            return this;
        return queue(id,category,subject,false,fields);
    }

    /** Permanent retirement of the local incarnation. A never-shared/revoked
     * reservation is retired without sending any new data. */
    SharedJournal retireSource(String id,Category category,String source,String subject,Fence expected) {
        SourceBinding b=sourceBindings.get(id);
        if (b==null || b.category()!=category || !b.source().equals(source) || !b.subject().equals(subject))
            throw invalid("Local source reservation changed");
        if (b.retired()) return this; // exact repeat only; cannot affect recreated item
        Slot slot=sent.get(id);
        SharedJournal next;
        if (slot!=null && slot.change()!=null && !slot.change().deleted() && isCurrent(slot.change())) {
            if (!fence(category,subject).equals(expected)) throw invalid("Retirement authorization changed");
            next=queue(id,category,subject,true,List.of());
        } else next=new SharedJournal(this);
        next.sourceBindings.put(id,b.retire());
        WaitingAnswer waiting=next.waitingAnswers.remove(source);
        if (waiting!=null && (!waiting.id().equals(id)||!waiting.subject().equals(subject)))
            throw invalid("Waiting answer binding changed");
        if(category==Category.ANSWER)next.revokeUnusedAutomaticReveal(subject);
        return next.checked();
    }

    String reconnectHost(){return reconnectHost;}
    boolean reconnectPaused(){return reconnectPaused;}

    /** Only the authenticated native session can call this after the initial
     * human-confirmed QR. Never learn or advertise an endpoint from frames. */
    SharedJournal rememberReconnectHost(String host) {
        if(!SharedReconnect.validPrivateHost(host))throw invalid("Invalid reconnect endpoint");
        if(reconnectHost.equals(host))return this;
        SharedJournal next=new SharedJournal(this);next.reconnectHost=host;return next.checked();
    }
    SharedJournal pauseReconnect(boolean paused) {
        if(reconnectPaused==paused)return this;
        SharedJournal next=new SharedJournal(this);next.reconnectPaused=paused;return next.checked();
    }

    /** Explicit seed of the two current singleton values. No arbitrary
     * source, history category or profile object can enter this route. */
    record ProfileSeed(Category category,List<String> fields,Fence proof) {
        ProfileSeed {
            profileSource(category);fields=immutable(fields);
            validatePayload(category,"",false,fields);
            if(category==Category.NAME&&fields.get(0).trim().isEmpty())
                throw invalid("Display name required");
            if(category==Category.DATES&&fields.get(1).isEmpty())
                throw invalid("Relationship start required");
            Objects.requireNonNull(proof);
            if(proof.senderReveal()!=0||proof.receiverReveal()!=0)
                throw invalid("Profile seed category proof");
        }
    }
    private static String profileSource(Category category) {
        return switch(category) {
            case NAME -> "display-name";
            case DATES -> "relationship";
            default -> throw invalid("Only current name and dates may be seeded");
        };
    }
    boolean profileSeeded(Category category) {
        var b=sourceBinding(category,profileSource(category));
        Slot slot=b==null?null:sent.get(b.id());
        return slot!=null&&slot.change()!=null&&!slot.change().deleted()&&isCurrent(slot.change());
    }
    SharedJournal seedCurrentProfile(List<ProfileSeed> seeds) {
        if(seeds.isEmpty()||seeds.size()>2)throw invalid("Profile seed selection");
        Set<Category> seen=EnumSet.noneOf(Category.class);
        // Validate the whole selection against the exact displayed grants
        // before reserving either singleton identity.
        for(ProfileSeed seed:seeds) {
            if(!seen.add(seed.category())||!fence(seed.category(),"").equals(seed.proof()))
                throw invalid("Profile seed authorization changed");
        }
        SharedJournal next=this;
        for(ProfileSeed seed:seeds) {
            String source=profileSource(seed.category());
            Reservation reserved=next.reserveSource(seed.category(),source,"");
            next=reserved.next().shareSource(reserved.binding().id(),seed.category(),source,"",seed.fields(),seed.proof());
        }
        return next.checked();
    }

    /** Local durable opt-in: category consent is separate. A new answer
     * explicitly saved after this opt-in can signal its exact q2 reveal,
     * but its text stays in the encrypted journal until the peer also grants
     * this exact question (by saving a new answer or manual confirmation). */
    Version autoAnswerPolicy() { return autoAnswerPolicy; }
    int waitingAnswerCount() { return waitingAnswers.size(); }

    SharedJournal selectAutoAnswers(Version expected,long ownConsent,long peerConsent,boolean enabled) {
        if (!autoAnswerPolicy.equals(expected) ||
                localConsent(Category.ANSWER).number()!=ownConsent ||
                remoteConsent(Category.ANSWER).number()!=peerConsent)
            throw invalid("Automatic answer selection changed");
        if (enabled && !mutuallyAllowed(Category.ANSWER)) throw invalid("Both must authorize answers");
        Version next=autoAnswerPolicy.change(enabled);
        if (next.equals(autoAnswerPolicy)) return this;
        SharedJournal result=new SharedJournal(this);
        result.autoAnswerPolicy=next;
        if (!enabled) {
            result.retireAllWaiting();
            for (String q : new ArrayList<>(result.autoOwnedReveals)) {
                result.localReveals.put(q,result.localReveal(q).change(false));
                result.retireSubject(q);
            }
            result.autoOwnedReveals.clear();
        }
        return result.checked();
    }

    record WaitingAnswer(String id,String source,String subject,List<String> fields,
                         long policy,long ownConsent,long peerConsent,long reveal) {
        WaitingAnswer {
            uuid(id);
            if (!source.matches("answer:[A-Za-z0-9._:-]{1,153}")) throw invalid("Waiting answer source");
            fields=immutable(fields); validatePayload(Category.ANSWER,subject,false,fields);
            if(policy<=0||ownConsent<=0||peerConsent<=0||reveal<=0)
                throw invalid("Waiting answer fence");
        }
    }

    /** Must only be called from a proven newly-created local answer diff
     * committed with the existing encrypted personal write-ahead snapshot.
     * No UI/channel or import caller should submit existing history here.
     * Until wired into that atomic adapter this remains an inactive core. */
    SharedJournal stageNewAnswer(String source,String subject,List<String> fields,
                                 Version expectedPolicy,long ownConsent,long peerConsent) {
        requireAnswerScope(subject); requireCurrentCustom(subject,false);
        validatePayload(Category.ANSWER,subject,false,fields);
        if(!autoAnswerPolicy.allowed()||!autoAnswerPolicy.equals(expectedPolicy)||
                !mutuallyAllowed(Category.ANSWER)||
                localConsent(Category.ANSWER).number()!=ownConsent||
                remoteConsent(Category.ANSWER).number()!=peerConsent)
            throw invalid("Automatic answer consent changed");
        WaitingAnswer previous=waitingAnswers.get(source);
        if(previous!=null) {
            if(!previous.subject().equals(subject)||!previous.fields().equals(fields)||
                    previous.policy()!=expectedPolicy.number()||previous.ownConsent()!=ownConsent||
                    previous.peerConsent()!=peerConsent)throw invalid("Conflicting new answer intent");
            return this;
        }
        SourceBinding existing=sourceBinding(Category.ANSWER,source);
        if ((existing!=null&&sent.containsKey(existing.id())) ||
                sourceBindings.values().stream().anyMatch(b->b.category()==Category.ANSWER&&
                        b.source().equals(source)&&b.retired()))
            throw invalid("Answer is not new");
        if(waitingAnswers.size()>=MAX_WAITING_ANSWERS)throw invalid("Waiting answer limit");
        Reservation reserved=reserveSource(Category.ANSWER,source,subject);
        SharedJournal result=new SharedJournal(reserved.next());
        Version reveal=result.localReveal(subject);
        if(!reveal.allowed()) {
            reveal=reveal.change(true);
            result.localReveals.put(subject,reveal);
            result.autoOwnedReveals.add(subject);
            result.retireSubject(subject);
        }
        result.waitingAnswers.put(source,new WaitingAnswer(reserved.binding().id(),source,subject,
                fields,expectedPolicy.number(),ownConsent,peerConsent,reveal.number()));
        return result.promoteWaiting(subject).checked();
    }

    /** Exact same waiting source only; never creates an intent for history. */
    SharedJournal editWaitingAnswer(String source,String subject,List<String> fields,
                                    Version expectedPolicy,long ownConsent,long peerConsent) {
        WaitingAnswer old=waitingAnswers.get(source);
        if(old==null||!old.subject().equals(subject)||!autoAnswerPolicy.equals(expectedPolicy)||
                old.policy()!=expectedPolicy.number()||old.ownConsent()!=ownConsent||
                old.peerConsent()!=peerConsent||!waitingCurrent(old))
            throw invalid("Waiting answer changed");
        WaitingAnswer next=new WaitingAnswer(old.id(),source,subject,fields,
                old.policy(),ownConsent,peerConsent,old.reveal());
        if(next.equals(old))return this;
        SharedJournal result=new SharedJournal(this);result.waitingAnswers.put(source,next);
        return result.promoteWaiting(subject).checked();
    }

    private boolean waitingCurrent(WaitingAnswer w) {
        SourceBinding b=sourceBinding(Category.ANSWER,w.source());
        if(b==null||!b.id().equals(w.id())||!b.subject().equals(w.subject())||
                sent.containsKey(w.id())||!autoAnswerPolicy.allowed()||
                autoAnswerPolicy.number()!=w.policy()||!mutuallyAllowed(Category.ANSWER)||
                localConsent(Category.ANSWER).number()!=w.ownConsent()||
                remoteConsent(Category.ANSWER).number()!=w.peerConsent()||
                !localReveal(w.subject()).allowed()||localReveal(w.subject()).number()!=w.reveal())
            return false;
        try {requireCurrentCustom(w.subject(),false);return true;}
        catch(IllegalArgumentException invalid){return false;}
    }

    private boolean hasWaitingSubject(String q) {
        return waitingAnswers.values().stream().anyMatch(w->w.subject().equals(q));
    }
    private void retireWaiting(WaitingAnswer w) {
        SourceBinding binding=sourceBindings.get(w.id());
        if(binding==null||binding.retired()||binding.category()!=Category.ANSWER||
                !binding.source().equals(w.source())||!binding.subject().equals(w.subject()))
            throw invalid("Waiting answer identity changed");
        sourceBindings.put(binding.id(),binding.retire());
        waitingAnswers.remove(w.source());
    }
    private void cancelWaitingSubject(String q) {
        for(WaitingAnswer w:new ArrayList<>(waitingAnswers.values()))
            if(w.subject().equals(q))retireWaiting(w);
    }
    private void retireAllWaiting() {
        for(WaitingAnswer w:new ArrayList<>(waitingAnswers.values()))retireWaiting(w);
    }
    private void revokeUnusedAutomaticReveal(String q) {
        if(!autoOwnedReveals.contains(q)||hasWaitingSubject(q))return;
        boolean published=sent.values().stream().anyMatch(slot->slot.change()!=null&&
                slot.category()==Category.ANSWER&&slot.subject().equals(q)&&
                !slot.change().deleted()&&isCurrent(slot.change()));
        if(!published) {
            autoOwnedReveals.remove(q);
            localReveals.put(q,localReveal(q).change(false));
            retireSubject(q);
        }
    }
    private SharedJournal promoteWaiting(String q) {
        if(!hasWaitingSubject(q)||!remoteReveal(q).allowed())return this;
        SharedJournal next=this;
        for(WaitingAnswer w:new ArrayList<>(waitingAnswers.values())) {
            if(!w.subject().equals(q))continue;
            if(!next.waitingCurrent(w))throw invalid("Waiting answer authorization changed");
            Fence grant=next.fence(Category.ANSWER,q);
            // Remove the local-only intent before creating the ordinary
            // authenticated outbox slot, in the same candidate journal.
            SharedJournal candidate=new SharedJournal(next);
            candidate.waitingAnswers.remove(w.source());
            next=candidate.shareSource(w.id(),Category.ANSWER,w.source(),q,w.fields(),grant);
        }
        return next;
    }

    enum AutoKind {
        CREATE, UPDATE, DELETE, WAIT_CREATE, WAIT_UPDATE, WAIT_DELETE, PUBLISH_MOOD;
        boolean waiting() {return this==WAIT_CREATE||this==WAIT_UPDATE||this==WAIT_DELETE;}
        boolean deleting() {return this==DELETE||this==WAIT_DELETE;}
        boolean creating() {return this==CREATE||this==WAIT_CREATE;}
    }

    /** A single typed local mutation, never the personal snapshot.
     * A CREATE is permitted only for a record newly created after bilateral
     * authorization; the local snapshot adapter must prove that diff.
     * Existing historical UPDATEs have no automatic authorization unless
     * the exact source was already shared under the current fence.
     */
    record AutoChange(AutoKind kind, Category category, String source, String subject,
                      List<String> fields, Fence proof,long waitingPolicy,
                      String waitingBinding,long waitingLocalReveal,long waitingPeerReveal) {
        AutoChange(AutoKind kind,Category category,String source,String subject,List<String> fields,Fence proof) {
            this(kind,category,source,subject,fields,proof,0,"",0,0);
        }
        AutoChange {
            Objects.requireNonNull(kind); Objects.requireNonNull(category);
            if (category==Category.DAILY) throw invalid("Daily has its own coordinator");
            if (!source.matches("[A-Za-z0-9._:-]{1,160}")) throw invalid("Local source identity");
            fields=immutable(fields);
            validatePayload(category,subject,kind.deleting(),fields);
            if(kind==AutoKind.PUBLISH_MOOD&&(category!=Category.MOOD||!source.equals("mood:"+fields.get(0))||!subject.isEmpty()))
                throw invalid("Explicit mood source");
            Objects.requireNonNull(proof);
            Objects.requireNonNull(waitingBinding);
            if(kind.waiting()) {
                if(category!=Category.ANSWER||waitingPolicy<=0||proof.senderReveal()!=0||proof.receiverReveal()!=0||
                        waitingLocalReveal<0||waitingPeerReveal<0)
                    throw invalid("Waiting answer policy fence");
                if(!waitingBinding.isEmpty())uuid(waitingBinding);
                if(kind!=AutoKind.WAIT_CREATE&&(waitingBinding.isEmpty()||waitingLocalReveal<=0))
                    throw invalid("Exact waiting reservation required");
            } else if (waitingPolicy!=0||!waitingBinding.isEmpty()||waitingLocalReveal!=0||waitingPeerReveal!=0||
                    (category==Category.ANSWER)!=(proof.senderReveal()>0))
                throw invalid("Answer reveal fence");
        }
    }

    record AutoBatch(String id, String epoch, String own, String peer, List<AutoChange> changes) {
        AutoBatch {
            uuid(id); binding(epoch,own); binding(epoch,peer);
            if(own.equals(peer)||changes.isEmpty()||changes.size()>64)throw invalid("Auto batch size/scope");
            changes=immutable(changes);
            Set<String> sources=new HashSet<>();
            for(AutoChange c:changes)if(!sources.add(c.category().name()+"/"+c.source()))
                throw invalid("Duplicate automatic source");
        }
    }

    record AutoApplied(SharedJournal next,int queued,int privateCount,boolean replay) {}

    /** Commit receipt and all eligible item mutations in the SAME encrypted
     * journal write. Replaying a snapshot intent after lost ACK never
     * resurrects a retired source or advances its revision.
     */
    boolean automaticBatchApplied(AutoBatch batch) {
        if(!epoch.equals(batch.epoch())||!own.equals(batch.own())||!peer.equals(batch.peer()))
            throw invalid("Automatic batch scope changed");
        String seen=autoReceipts.get(batch.id());
        if(seen==null)return false;
        if(!seen.equals(autoDigest(batch)))throw invalid("Conflicting automatic replay");
        return true;
    }
    /**
     * The encrypted personal snapshot has exactly one write-ahead intent.
     * Once the adapter has identified that intent (or verified there is none
     * before preparing a fresh one), only its receipt can be needed at the
     * journal-before-intent-clear crash boundary. Validate the exact ID and
     * digest before removing anything, including when migrating a full MCA1
     * journal from an older release. No source, slot, consent or reveal is
     * removed. The caller persists the returned journal atomically.
     *
     * Never use this transition on arbitrary network input or before reading
     * the authenticated snapshot. The direct journal API remains bounded and
     * can still recognize every receipt in an un-compacted legacy journal.
     */
    SharedJournal restrictAutomaticReceipt(AutoBatch batch) {
        boolean seen=automaticBatchApplied(batch); // throws on conflicting ID/scope
        if(autoReceipts.size()==(seen?1:0))return this;
        SharedJournal next=new SharedJournal(this);
        String digest=seen?next.autoReceipts.get(batch.id()):null;
        next.autoReceipts.clear();
        if(seen)next.autoReceipts.put(batch.id(),digest);
        return next;
    }
    record WaitingProof(String id,long localReveal,long peerReveal) {}
    boolean automaticProofCurrent(AutoChange c) {
        try {
            if(c.kind().waiting()) {
                requireAnswerScope(c.subject());
                if(!c.kind().deleting())requireCurrentCustom(c.subject(),false);
                if(!autoAnswerPolicy.equals(new Version(c.waitingPolicy(),true))||
                        !mutuallyAllowed(Category.ANSWER)||
                        localConsent(Category.ANSWER).number()!=c.proof().senderConsent()||
                        remoteConsent(Category.ANSWER).number()!=c.proof().receiverConsent())return false;
                var captured=new WaitingProof(c.waitingBinding(),c.waitingLocalReveal(),c.waitingPeerReveal());
                if(c.kind()==AutoKind.WAIT_CREATE)
                    return captured.equals(newAnswerProof(c.source(),c.subject()));
                WaitingProof waiting=waitingProof(c.source(),c.subject());
                if(waiting!=null)return captured.equals(waiting);
                // A legitimate promotion can occur between preparation and the
                // atomic save. It is exactly the first publication of the
                // SAME reserved network UUID, not an arbitrary current source.
                SourceBinding b=sourceBinding(Category.ANSWER,c.source());
                if(b==null||!b.id().equals(captured.id())||!b.subject().equals(c.subject()))return false;
                Slot slot=sent.get(b.id());
                if(slot==null||slot.revision()!=1||slot.change()==null||slot.change().deleted()||
                        !isCurrent(slot.change()))return false;
                Fence f=slot.change().fence();
                return f.senderReveal()==captured.localReveal()&&
                        f.receiverReveal()>captured.peerReveal()&&
                        localReveal(c.subject()).number()==captured.localReveal();
            }
            return currentProof(c.category(),c.subject()).equals(c.proof());
        } catch(IllegalArgumentException denied){return false;}
    }
    WaitingProof newAnswerProof(String source,String subject) {
        try {
            requireAnswerScope(subject);requireCurrentCustom(subject,false);
            if(!autoAnswerPolicy.allowed()||!mutuallyAllowed(Category.ANSWER)||
                    !source.matches("answer:[A-Za-z0-9._:-]{1,153}")||
                    waitingAnswers.containsKey(source))return null;
            SourceBinding b=sourceBinding(Category.ANSWER,source);
            if(b!=null&&(!b.subject().equals(subject)||sent.containsKey(b.id())))return null;
            if(sourceBindings.values().stream().anyMatch(old->old.category()==Category.ANSWER&&
                    old.source().equals(source)&&old.retired()))return null;
            return new WaitingProof(b==null?"":b.id(),localReveal(subject).number(),remoteReveal(subject).number());
        } catch(IllegalArgumentException denied){return null;}
    }
    WaitingProof waitingProof(String source,String subject) {
        requireAnswerScope(subject);
        WaitingAnswer w=waitingAnswers.get(source);
        if(w==null)return null;
        if(!w.subject().equals(subject)||!waitingCurrent(w)||remoteReveal(subject).allowed())
            throw invalid("Waiting source changed");
        return new WaitingProof(w.id(),w.reveal(),remoteReveal(subject).number());
    }
    boolean waitingSource(String source,String subject) {return waitingProof(source,subject)!=null;}
    AutoApplied applyAutomatic(AutoBatch batch) {
        if(automaticBatchApplied(batch))return new AutoApplied(this,0,0,true);
        String fingerprint=autoDigest(batch);
        if(autoReceipts.size()>=MAX_AUTO_RECEIPTS)throw invalid("Automatic receipt limit");
        SharedJournal next=this;
        int queued=0,privateCount=0;
        for(AutoChange c:batch.changes()) {
            // Recheck the exact bilateral category and reveal at application,
            // not merely the previous UI state. A revoked/regranted change
            // cannot reappear in the next epoch or consent generation.
            if(!next.automaticProofCurrent(c))throw invalid("Automatic authorization changed");
            SourceBinding b=next.lookupSource(c.category(),c.source(),c.subject());
            Slot slot=b==null?null:next.sent.get(b.id());
            boolean published=slot!=null&&slot.change()!=null&&!slot.change().deleted()
                    &&next.isCurrent(slot.change());
            if(c.kind().waiting()) {
                Version policy=new Version(c.waitingPolicy(),true);
                if(c.kind()==AutoKind.WAIT_CREATE) {
                    next=next.stageNewAnswer(c.source(),c.subject(),c.fields(),policy,
                            c.proof().senderConsent(),c.proof().receiverConsent());
                    SourceBinding created=next.lookupSource(Category.ANSWER,c.source(),c.subject());
                    if(created!=null&&next.sent.containsKey(created.id()))queued++;
                } else if(c.kind()==AutoKind.WAIT_UPDATE) {
                    if(next.waitingSource(c.source(),c.subject())) {
                        next=next.editWaitingAnswer(c.source(),c.subject(),c.fields(),policy,
                                c.proof().senderConsent(),c.proof().receiverConsent());
                    } else if(published) {
                        // Peer revealed between preflight and commit; update the
                        // already-promoted exact source, never create history.
                        Fence proof=next.fence(Category.ANSWER,c.subject());
                        SharedJournal proposed=next.shareSource(b.id(),Category.ANSWER,c.source(),c.subject(),c.fields(),proof);
                        if(proposed!=next)queued++;
                        next=proposed;
                    } else privateCount++;
                } else if(b!=null) {
                    Fence proof=published?next.fence(Category.ANSWER,c.subject()):null;
                    next=next.retireSource(b.id(),Category.ANSWER,c.source(),c.subject(),proof);
                    if(published)queued++;else privateCount++;
                } else privateCount++;
                continue;
            }
            if(c.kind()==AutoKind.PUBLISH_MOOD) {
                // The explicit Save action was checked against the current
                // personal day/payload before the durable intent was written.
                // No grant transition or ordinary historic UPDATE enters here.
                Reservation reserved=next.reserveSource(Category.MOOD,c.source(),"");
                next=reserved.next();
                SharedJournal proposed=next.shareSource(reserved.binding().id(),Category.MOOD,
                    c.source(),"",c.fields(),c.proof());
                if(proposed!=next)queued++;
                next=proposed;
            } else if(c.kind()==AutoKind.CREATE) {
                if(published)throw invalid("Automatic creation already shared");
                // Retired watermark or earlier private reservation is not
                // authorization to resurrect an old source. A true new item
                // can reserve only a fresh/unpublished incarnation.
                if(slot!=null)throw invalid("Automatic create would reuse history");
                Reservation reserved=next.reserveSource(c.category(),c.source(),c.subject());
                next=reserved.next();
                next=next.shareSource(reserved.binding().id(),c.category(),c.source(),c.subject(),c.fields(),c.proof());
                queued++;
            } else if(c.kind()==AutoKind.UPDATE) {
                if(!published){privateCount++;continue;}
                SharedJournal proposed=next.shareSource(b.id(),c.category(),c.source(),c.subject(),c.fields(),c.proof());
                if(proposed!=next)queued++;
                next=proposed;
            } else {
                if(b==null){privateCount++;continue;}
                next=next.retireSource(b.id(),c.category(),c.source(),c.subject(),c.proof());
                if(published)queued++;else privateCount++;
            }
        }
        // Add receipt even when every existing historical edit stayed private.
        SharedJournal committed=new SharedJournal(next);
        committed.autoReceipts.put(batch.id(),fingerprint);
        return new AutoApplied(committed.checked(),queued,privateCount,false);
    }

    private static String autoDigest(AutoBatch batch) {
        try {
            ByteArrayOutputStream bytes=new ByteArrayOutputStream();
            DataOutputStream out=new DataOutputStream(bytes);
            writeString(out,batch.id());writeString(out,batch.epoch());
            writeString(out,batch.own());writeString(out,batch.peer());
            out.writeInt(batch.changes().size());
            for(AutoChange c:batch.changes()) {
                writeString(out,c.kind().name());writeCategory(out,c.category());
                writeString(out,c.source());writeString(out,c.subject());writeFence(out,c.proof());
                if(c.kind().waiting()) {
                    out.writeLong(c.waitingPolicy());writeString(out,c.waitingBinding());
                    out.writeLong(c.waitingLocalReveal());out.writeLong(c.waitingPeerReveal());
                }
                out.writeInt(c.fields().size());
                for(String field:c.fields())writeString(out,field);
                if(bytes.size()>MAX_STATE_BYTES)throw invalid("Automatic batch byte limit");
            }
            out.flush();
            return LanState.hex(MessageDigest.getInstance("SHA-256").digest(bytes.toByteArray()),32);
        } catch(Exception e) {throw invalid("Automatic mutation digest");}
    }

    /** Coordinator picks from verified local pool once per civil day.
     * Decision and network event are committed together as one journal.
     * The bounded cycle retains removed IDs so adding them back does not
     * silently repeat them; when exhausted, fail closed rather than evict. */
    DailyResult assignDaily(String day,List<String> eligible,String digest,
                            java.util.function.IntUnaryOperator choose) {
        date(day,false);
        if (!dailyCoordinator()) throw invalid("Only coordinator assigns daily question");
        fence(Category.DAILY,day);
        DailyAssignment existing=dailyAssignments.get(day);
        if (existing!=null) return new DailyResult(this,existing);
        if (!dailyAssignments.isEmpty() && dailyAssignments.lastKey().compareTo(day)>0)
            throw invalid("Cannot backdate daily question");
        if (eligible.isEmpty() || eligible.size()>512 || new HashSet<>(eligible).size()!=eligible.size())
            throw invalid("Invalid eligible question pool");
        for (String id:eligible) questionId(id);
        TreeSet<String> used=new TreeSet<>(cycleUsed);
        List<String> options=new ArrayList<>();
        for (String id:eligible) if (!used.contains(id)) options.add(id);
        boolean reset=options.isEmpty();
        if (reset) { used.clear(); options.addAll(eligible); }
        int index=choose.applyAsInt(options.size());
        if (index<0 || index>=options.size()) throw invalid("Invalid random index");
        DailyAssignment a=new DailyAssignment(day,options.get(index),digest);
        used.add(a.questionId());
        if (used.size()>MAX_CYCLE_USED) throw invalid("Question cycle limit");
        SharedJournal next=queue(dailyId(epoch,day),Category.DAILY,day,false,List.of(a.questionId(),a.poolDigest()));
        next.dailyAssignments.put(day,a);
        next.cycleUsed.clear();
        next.cycleUsed.addAll(used);
        if (cycleStart.isEmpty() || reset) next.cycleStart=day;
        return new DailyResult(next.checked(),a);
    }

    DailyResult assignDaily(String day,List<String> eligible,String digest) {
        return assignDaily(day,eligible,digest,bound->new java.security.SecureRandom().nextInt(bound));
    }

    // The caller may send one pending change only after exchanging current control
    // frames in the same authenticated connection. Recompute after every frame.
    List<Change> pending() {
        List<Change> result = new ArrayList<>();
        for (Slot slot : sent.values()) {
            if (slot.pending() && isCurrent(slot.change()))
                result.add(slot.change());
        }
        return immutable(result);
    }

    /** Only currently authorized published custom questions. Own pending
     * questions are excluded until the peer durably acknowledges the exact
     * record, so a local draft never becomes tomorrow's shared question. */
    List<Change> questionCatalog() {
        if(!mutuallyAllowed(Category.QUESTION))return List.of();
        List<Change> result=new ArrayList<>();
        for(Slot slot:sent.values()) {
            Change c=slot.change();
            if(c!=null&&c.category()==Category.QUESTION&&!slot.pending()&&!c.deleted()&&isCurrent(c))result.add(c);
        }
        // Iterate QUESTION slots directly; peerProjection also evaluates
        // ANSWER fences, which in turn require this catalog.
        for(Slot slot:received.values()) {
            Change c=slot.change();
            if(c!=null&&c.category()==Category.QUESTION&&!c.deleted()&&isCurrent(c))result.add(c);
        }
        result.removeIf(c -> retiredCustom.contains(answerSubject(c.sender(), c.fields().get(0), c.fields().get(1))));
        return immutable(result);
    }
    boolean knownCustomQuestion(String author,String id,String prompt) {
        if(!author.equals(own)&&!author.equals(peer))return false;
        int matches=0;
        for(Change c:questionCatalog())if(c.sender().equals(author)&&c.fields().get(0).equals(id)) {
            if(!c.fields().get(1).equals(prompt))return false;
            matches++;
        }
        return matches==1;
    }

    private void requireCurrentCustom(String subject,boolean includeOwnPending) {
        AnswerRef ref=answerRef(subject);
        if(ref.scope().equals("builtin"))return;
        if(retiredCustom.contains(subject))throw invalid("Custom question edition retired; use a new question identity");
        if(!mutuallyAllowed(Category.QUESTION))throw invalid("Custom catalog not authorized");
        int matches=0;
        for(Change c:questionCatalog())if(c.sender().equals(ref.scope())&&c.fields().get(0).equals(ref.id())) {
            if(!answerSubject(c.sender(),c.fields().get(0),c.fields().get(1)).equals(subject))
                throw invalid("Ambiguous custom question edition");
            matches++;
        }
        if(matches==1)return;
        if(matches>1)throw invalid("Ambiguous custom question identity");
        if(includeOwnPending&&ref.scope().equals(own)) {
            for(Slot slot:sent.values()) {
                Change c=slot.change();
                if(c!=null&&c.category()==Category.QUESTION&&!c.deleted()&&isCurrent(c)&&
                   c.fields().get(0).equals(ref.id())) {
                    if(!answerSubject(c.sender(),c.fields().get(0),c.fields().get(1)).equals(subject))
                        throw invalid("Ambiguous pending custom edition");
                    matches++;
                }
            }
            if(matches==1)return;
        }
        throw invalid("Custom question edition unavailable");
    }

    // Never transmit account/provider identifiers. Keep only an origin flag
    // in the existing three-field record so the other phone also skips export.
    boolean fromGoogle(Change event){
        var binding=sourceBindings.get(event.id());
        return (event.sender().equals(own)&&binding!=null&&binding.source().startsWith("google:"))
            ||event.fields().get(2).startsWith("Duo/1|G|");
    }

    SharedJournal reconcileGoogle(Map<String,List<String>> rows){
        var category=Category.CALENDAR;
        var proof=fence(category,"");
        SharedJournal next=this;
        for(var binding:sourceBindings.values()){
            if(binding.retired()||binding.category()!=category||!binding.source().startsWith("google:"))continue;
            if(!rows.containsKey(binding.source()))
                next=next.retireSource(binding.id(),category,binding.source(),"",proof);
        }
        for(var entry:rows.entrySet()){
            String source=entry.getKey();
            if(!source.startsWith("google:"))throw invalid("Unexpected calendar source");
            var r=next.reserveSource(category,source,"");
            var fields=entry.getValue();
            var marked=List.of(fields.get(0),fields.get(1),"Duo/1|G|||NONE||\n"+fields.get(2));
            next=r.next().shareSource(r.binding().id(),category,source,"",marked,proof);
        }
        return next;
    }

    // Only published calendar rows. Never expose personal history or intimacy.
    List<Change> calendarProjection() {
        List<Change> result=new ArrayList<>();
        for(var slots:List.of(sent,received))for(Slot slot:slots.values()){
            Change c=slot.change();
            if(c!=null&&c.category()==Category.CALENDAR&&!c.deleted()&&isCurrent(c))result.add(c);
        }
        return immutable(result);
    }

    // Resolve a reaction only against our own still-published memory. The
    // personal source key stays on this phone and is never put on the wire.
    String displaySubject(Change row) {
        String tag="Duo/Reaction/1/";
        if(row.category()!=Category.MEMORY||!row.fields().get(0).startsWith(tag))return row.subject();
        String id=row.fields().get(0).substring(tag.length());
        SourceBinding binding=sourceBindings.get(id);
        Slot slot=sent.get(id);
        if(binding==null||binding.retired()||binding.category()!=Category.MEMORY||
           !binding.source().startsWith("entry:")||slot==null||slot.change()==null||
           slot.change().deleted()||!isCurrent(slot.change()))return "";
        return binding.source();
    }

    List<Change> peerProjection() {
        List<Change> result = new ArrayList<>();
        for (Slot slot : received.values()) {
            Change c = slot.change();
            if (c != null && !c.deleted() && isCurrent(c))
                result.add(c);
        }
        return immutable(result);
    }

    private boolean isCurrent(Change c) {
        try {
            Fence localFence = fence(c.category(), c.subject());
            return c.fence().equals(c.sender().equals(own) ? localFence : localFence.reversed());
        } catch (IllegalArgumentException denied) { return false; }
    }

    record Applied(SharedJournal next, Receipt receipt) {}

    /**
     * Receiver never accepts records on behalf of local author.
     * Return receipt only after adapter durably commits next. Retransmit identical
     * revision safely; conflict at same revision fails instead of overwriting.
     */
    Applied accept(Change message) {
        requirePeer(message);
        if (!isCurrent(message)) throw invalid("Stale or missing consent");
        if (message.category() == Category.DAILY && dailyCoordinator())
            throw invalid("Unexpected daily assignment");
        Slot previous = received.get(message.id());
        sameSlot(previous, message.category(), message.subject());
        Receipt ack = new Receipt(epoch, own, message.id(), message.category(),
                message.revision(), message.subject(), message.fence().reversed());
        if (previous != null && message.revision() < previous.revision())
            return new Applied(this, ack); // obsolete but authenticated under current grant
        if (previous != null && message.revision() == previous.revision()) {
            if (!message.equals(previous.change()))
                throw invalid("Conflicting/revoked duplicate");
            return new Applied(this, ack);
        }
        // A deleted/updated record may be first seen because an offline outbox
        // coalesces local revisions. It never resurrects an older revision.
        SharedJournal result = new SharedJournal(this);
        // Even an identical higher revision can coalesce edit-and-restore
        // while offline. Its previous exact edition never regains reveal.
        if(message.category()==Category.QUESTION&&previous!=null&&previous.change()!=null)
            result.retireCustomEdition(previous.change());
        result.received.put(message.id(), new Slot(message.category(), message.subject(),
                message.revision(), message, false));
        return new Applied(result.checked(), ack);
    }

    SharedJournal accept(Receipt message) {
        requirePeer(message);
        Slot slot = sent.get(message.id());
        if (slot == null || !slot.pending()) return this;
        Change pending = slot.change();
        if (message.revision() < pending.revision()) return this;
        if (message.revision() != pending.revision()
                || message.category() != pending.category()
                || !message.subject().equals(pending.subject())
                || !message.fence().equals(pending.fence().reversed())
                || !isCurrent(pending)) throw invalid("Invalid acknowledgement");
        SharedJournal result = new SharedJournal(this);
        result.sent.put(message.id(), slot.delivered());
        return result.checked();
    }

    private void requirePeer(Message m) {
        if (!epoch.equals(m.epoch()) || !peer.equals(m.sender()))
            throw invalid("Wrong peer/epoch");
    }

    private static void sameSlot(Slot slot, Category category, String subject) {
        if (slot != null && (slot.category() != category || !slot.subject().equals(subject)))
            throw invalid("Record identity collision");
    }

    private SharedJournal checked() {
        // Enforce budget before returning candidate. No partial state escapes on failure.
        encode();
        return this;
    }

    private static <T> List<T> immutable(List<T> values) {
        ArrayList<T> copy = new ArrayList<>(values.size());
        for (T value : values) copy.add(Objects.requireNonNull(value));
        return Collections.unmodifiableList(copy);
    }

    static final class CapacityExceeded extends IllegalArgumentException {
        CapacityExceeded(String message){super(message);}
    }
    private static IllegalArgumentException invalid(String s) {
        return new IllegalArgumentException(s);
    }
    private static void binding(String epoch, String pin) {
        uuid(epoch);
        if (pin == null || !pin.matches("[0-9a-f]{64}")) throw invalid("Device identity");
    }
    private static void uuid(String value) {
        if (value == null || !UUID.fromString(value).toString().equals(value))
            throw invalid("Invalid ID");
    }
    private static void questionId(String value) {
        if (value == null || !value.matches("[A-Za-z0-9._:-]{1,160}"))
            throw invalid("Invalid question ID");
    }
    /**
     * Answer grants bind the immutable exact prompt, including custom author
     * scope. A stable ID alone is insufficient: edits and divergent built-in
     * catalogs must get independent reveal consent. Scope is either the fixed
     * built-in namespace or a current pairing member's fingerprint.
     */
    private record AnswerRef(String scope, String id, String digest) {}

    private static AnswerRef answerRef(String value) {
        if (value == null || value.length() > 300) throw invalid("Invalid answer reference");
        String[] parts = value.split("/", -1);
        if (parts.length != 4 || !parts[0].equals("q2")
                || !(parts[1].equals("builtin") || parts[1].matches("[0-9a-f]{64}"))
                || !parts[3].matches("[0-9a-f]{64}")) throw invalid("Invalid answer reference");
        questionId(parts[2]);
        return new AnswerRef(parts[1], parts[2], parts[3]);
    }

    static String answerSubject(String scope, String id, String prompt) {
        string(prompt, 1600, true, false);
        String answer = "q2/" + scope + "/" + id + "/" + promptDigest(prompt);
        answerRef(answer);
        return answer;
    }

    private static String promptDigest(String prompt) {
        try {
            // No normalization: exact UTF-8 prompt bytes bind the displayed version.
            byte[] bytes = MessageDigest.getInstance("SHA-256").digest(utf8(prompt));
            char[] hex = new char[bytes.length * 2];
            String alphabet = "0123456789abcdef";
            for (int i=0; i<bytes.length; i++) {
                hex[2*i] = alphabet.charAt((bytes[i] >>> 4) & 15);
                hex[2*i+1] = alphabet.charAt(bytes[i] & 15);
            }
            return new String(hex);
        } catch (NoSuchAlgorithmException impossible) {
            throw new IllegalStateException("SHA-256 unavailable", impossible);
        }
    }

    private void requireAnswerScope(String reference) {
        AnswerRef ref = answerRef(reference);
        if (!ref.scope().equals("builtin") && !ref.scope().equals(own) && !ref.scope().equals(peer))
            throw invalid("Unknown custom question author");
    }

    static String dailyId(String epoch, String date) {
        uuid(epoch);
        date(date, false);
        // Deterministic identifier, NOT authentication or cryptography.
        return UUID.nameUUIDFromBytes(("miau-daily-v2/" + epoch + "/" + date)
                .getBytes(StandardCharsets.US_ASCII)).toString();
    }
    private static LocalDate date(String value, boolean optional) {
        if (optional && value.isEmpty()) return null;
        if (!value.matches("[0-9]{4}-[0-9]{2}-[0-9]{2}"))
            throw invalid("Invalid date");
        try {
            LocalDate d = LocalDate.parse(value);
            if (d.getYear() < 1900) throw invalid("Invalid date");
            return d;
        } catch (DateTimeParseException e) { throw invalid("Invalid date"); }
    }
    private static void subject(Category category, String value) {
        if (category == Category.ANSWER) answerRef(value);
        else if (category == Category.DAILY) date(value, false);
        else if (!value.isEmpty()) throw invalid("Unexpected subject");
    }
    private static byte[] utf8(String value) {
        try {
            ByteBuffer buffer = StandardCharsets.UTF_8.newEncoder()
                    .onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT)
                    .encode(CharBuffer.wrap(value));
            byte[] bytes = new byte[buffer.remaining()];
            buffer.get(bytes); return bytes;
        } catch (CharacterCodingException e) { throw invalid("Malformed UTF-8"); }
    }
    private static void string(String value, int limit, boolean multiline, boolean optional) {
        if (value == null || (!optional && value.trim().isEmpty()) || utf8(value).length > limit)
            throw invalid("Invalid text length");
        for (int offset = 0; offset < value.length();) {
            int cp = value.codePointAt(offset);
            if ((Character.isISOControl(cp) && !(multiline && (cp == 10 || cp == 13 || cp == 9)))
                    || (!multiline && (cp == 0x2028 || cp == 0x2029)))
                throw invalid("Invalid text control");
            offset += Character.charCount(cp);
        }
    }
    private static void oneOf(String value, String... options) {
        if (!Arrays.asList(options).contains(value)) throw invalid("Invalid value");
    }
    private static void count(List<String> fields, int n) {
        if (fields.size() != n) throw invalid("Wrong record fields");
    }
    private static void validatePayload(Category c, String subject, boolean deleted, List<String> f) {
        subject(c, subject);
        if (deleted) {
            count(f, 0);
            if (c == Category.DAILY) throw invalid("Immutable daily assignment");
            return;
        }
        switch (c) {
            case MOOD -> {
                if (f.size() != 2 && f.size() != 5) throw invalid("Payload field count");
                date(f.get(0), false);
                if (!LanState.MOODS.contains(f.get(1))) throw invalid("Payload enum");
                if (f.size() == 5) {
                    String extrasRaw = f.get(2);
                    if (!extrasRaw.isEmpty()) {
                        String[] extras = extrasRaw.split(",", -1);
                        if (extras.length > 2) throw invalid("Too many extra moods");
                        Set<String> seen = new HashSet<>();
                        seen.add(f.get(1));
                        for (String m : extras) {
                            if (!LanState.MOODS.contains(m) || !seen.add(m))
                                throw invalid("Invalid extra mood");
                        }
                    }
                    string(f.get(3), 500, true, true);
                    String needsRaw = f.get(4);
                    if (!needsRaw.isEmpty()) {
                        String[] needs = needsRaw.split(",", -1);
                        if (needs.length > 9) throw invalid("Too many mood needs");
                        Set<String> seenNeeds = new HashSet<>();
                        for (String n : needs) {
                            oneOf(n, "hug", "talk", "alone", "support", "qualityTime", "vent", "affection", "celebrate", "listen");
                            if (!seenNeeds.add(n)) throw invalid("Duplicate mood need");
                        }
                    }
                }
            }
            case CALENDAR -> {
                count(f, 3); date(f.get(0), false);
                string(f.get(1), 640, false, false); string(f.get(2), 4000, true, true);
            }
            case INTIMACY -> {
                count(f, 1); date(f.get(0), false);
            }
            case ANSWER -> {
                count(f, 3);
                string(f.get(0), 1600, true, false);
                if (!answerRef(subject).digest().equals(promptDigest(f.get(0))))
                    throw invalid("Answer prompt revision mismatch");
                string(f.get(1), 6000, true, false);
                string(f.get(2), 40, false, false);
                try { java.time.Instant.parse(f.get(2)); }
                catch (DateTimeParseException e) { throw invalid("Answer time"); }
            }
            case MEMORY, PLAN, LIST, GIFT -> {
                count(f, 5);
                string(f.get(0), 640, false, false); string(f.get(1), 4000, true, true);
                date(f.get(2), true); oneOf(f.get(3), "0", "1");
                oneOf(f.get(4), "general", "films", "restaurants", "wishes");
            }
            case DATES -> {
                count(f, 3); oneOf(f.get(0), "dating", "marriage", "together");
                LocalDate start = date(f.get(1), true), wedding = date(f.get(2), true);
                if (wedding != null && (start == null || wedding.isBefore(start)))
                    throw invalid("Relationship dates");
            }
            case NAME -> {
                count(f, 1); string(f.get(0), 320, false, false);
            }
            case QUESTION -> {
                count(f,2);questionId(f.get(0));string(f.get(1),1600,true,false);
            }
            case DAILY -> {
                // A preinstalled stable ID or explicitly shared custom question ID,
                // not an arbitrary private answer/profile or local snapshot.
                count(f, 2); questionId(f.get(0));
                if (!f.get(1).matches("[0-9a-f]{64}")) throw invalid("Question pool digest");
            }
        }
    }

    private static void writeString(DataOutputStream out, String value) throws IOException {
        byte[] b = utf8(value);
        if (b.length > MAX_FRAME_BYTES) throw invalid("Field size");
        out.writeInt(b.length); out.write(b);
    }
    private static String readString(DataInputStream in) throws IOException {
        int n = in.readInt();
        if (n < 0 || n > MAX_FRAME_BYTES) throw new IOException("Field size");
        byte[] b = new byte[n];
        in.readFully(b);
        return StandardCharsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(b)).toString();
    }
    private static void writeCategory(DataOutputStream out, Category c) throws IOException {
        // Stable names rather than fragile enum ordinals.
        writeString(out, c.name());
    }
    private static Category readCategory(DataInputStream in) throws IOException {
        return Category.valueOf(readString(in));
    }
    private static void writeVersion(DataOutputStream out, Version v) throws IOException {
        out.writeLong(v.number()); out.writeByte(v.allowed() ? 1 : 0);
    }
    private static boolean readBoolean(DataInputStream in) throws IOException {
        int b = in.readUnsignedByte();
        if (b > 1) throw new IOException("Invalid boolean");
        return b == 1;
    }
    private static Version readVersion(DataInputStream in) throws IOException {
        return new Version(in.readLong(), readBoolean(in));
    }
    private static void writeFence(DataOutputStream out, Fence f) throws IOException {
        out.writeLong(f.senderConsent()); out.writeLong(f.receiverConsent());
        out.writeLong(f.senderReveal()); out.writeLong(f.receiverReveal());
    }
    private static Fence readFence(DataInputStream in) throws IOException {
        return new Fence(in.readLong(), in.readLong(), in.readLong(), in.readLong());
    }

    static byte[] encodeMessage(Message message) {
        try {
            ByteArrayOutputStream b = new ByteArrayOutputStream();
            DataOutputStream out = new DataOutputStream(b);
            out.writeInt(FRAME_MAGIC);
            int type = message instanceof Consent ? 1 : message instanceof Reveal ? 2
                    : message instanceof Change ? 3 : message instanceof Receipt ? 4 : 0;
            if (type == 0) throw invalid("Unknown type");
            out.writeByte(type);
            writeString(out, message.epoch()); writeString(out, message.sender());
            switch (type) {
                case 1 -> {
                    Consent c = (Consent) message;
                    writeCategory(out, c.category()); writeVersion(out, c.value());
                }
                case 2 -> {
                    Reveal r = (Reveal) message;
                    writeString(out, r.question()); out.writeLong(r.senderConsent());
                    out.writeLong(r.receiverConsent()); writeVersion(out, r.value());
                }
                case 3 -> {
                    Change c = (Change) message;
                    writeString(out, c.id()); writeCategory(out, c.category());
                    out.writeLong(c.revision()); writeString(out, c.subject()); writeFence(out, c.fence());
                    out.writeByte(c.deleted() ? 1 : 0); out.writeByte(c.fields().size());
                    for (String s : c.fields()) writeString(out, s);
                }
                case 4 -> {
                    Receipt r = (Receipt) message;
                    writeString(out, r.id()); writeCategory(out, r.category());
                    out.writeLong(r.revision()); writeString(out, r.subject()); writeFence(out, r.fence());
                }
                default -> throw invalid("Unknown type");
            }
            out.flush();
            if (b.size() > MAX_FRAME_BYTES) throw invalid("Frame size");
            return b.toByteArray();
        } catch (IOException e) { throw invalid("Frame encoding"); }
    }

    static Message decodeMessage(byte[] b) throws IOException {
        if (b.length > MAX_FRAME_BYTES) throw new IOException("Frame size");
        try (DataInputStream in = new DataInputStream(new ByteArrayInputStream(b))) {
            if (in.readInt() != FRAME_MAGIC) throw new IOException("Wrong protocol");
            int type = in.readUnsignedByte();
            String epoch = readString(in), sender = readString(in);
            Message result;
            switch (type) {
                case 1 -> result = new Consent(epoch, sender, readCategory(in), readVersion(in));
                case 2 -> result = new Reveal(epoch, sender, readString(in), in.readLong(), in.readLong(), readVersion(in));
                case 3 -> {
                    String id = readString(in);
                    Category category = readCategory(in);
                    long revision = in.readLong();
                    String subject = readString(in);
                    Fence fence = readFence(in);
                    boolean deleted = readBoolean(in);
                    int n = in.readUnsignedByte();
                    if (n > 5) throw new IOException("Field count");
                    ArrayList<String> fields = new ArrayList<>();
                    for (int i = 0; i < n; i++) fields.add(readString(in));
                    result = new Change(epoch, sender, id, category, revision, subject, deleted, fields, fence);
                }
                case 4 -> result = new Receipt(epoch, sender, readString(in), readCategory(in),
                        in.readLong(), readString(in), readFence(in));
                default -> throw new IOException("Unknown type");
            }
            if (in.read() != -1) throw new IOException("Trailing frame");
            return result;
        } catch (IllegalArgumentException | NullPointerException e) {
            throw new IOException("Invalid frame", e);
        }
    }

    /** Bounded payload, read length before allocation; no protocol fallback. */
    static void writeMessage(DataOutputStream out, Message message) throws IOException {
        byte[] b = encodeMessage(message);
        out.writeInt(b.length); out.write(b); out.flush();
    }
    static Message readMessage(DataInputStream in) throws IOException {
        int n = in.readInt();
        if (n < 5 || n > MAX_FRAME_BYTES) throw new IOException("Frame size");
        byte[] b = new byte[n];
        in.readFully(b);
        return decodeMessage(b);
    }

    byte[] encode() {
        if (sent.size() + received.size() > MAX_RECORDS
                || localReveals.size() > MAX_REVEALS || remoteReveals.size() > MAX_REVEALS
                || retiredCustom.size() > MAX_RETIRED_CUSTOM
                || waitingAnswers.size()>MAX_WAITING_ANSWERS || autoOwnedReveals.size()>MAX_REVEALS)
            throw new CapacityExceeded("Journal record limit");
        validateRevealBudget(localReveals);validateRevealBudget(remoteReveals);
        try {
            ByteArrayOutputStream b = new ByteArrayOutputStream();
            DataOutputStream out = new DataOutputStream(b);
            out.writeInt(STATE_MAGIC); writeString(out, epoch); writeString(out, own); writeString(out, peer);
            out.writeInt(Category.values().length);
            for (Category c : Category.values()) {
                writeCategory(out,c); writeVersion(out,localConsent(c)); writeVersion(out,remoteConsent(c));
            }
            writeReveals(out, localReveals); writeReveals(out, remoteReveals);
            writeSlots(out,b,sent); writeSlots(out,b,received);
            if (!sourceBindings.isEmpty() || !dailyAssignments.isEmpty() || !cycleUsed.isEmpty() || !autoReceipts.isEmpty() || !reconnectHost.isEmpty() || reconnectPaused || !retiredCustom.isEmpty()
                    || autoAnswerPolicy.number()>0 || !waitingAnswers.isEmpty() || !autoOwnedReveals.isEmpty()) writeLocal(out);
            out.flush();
            if (b.size() > MAX_STATE_BYTES) throw new CapacityExceeded("Journal byte limit");
            return b.toByteArray();
        } catch (IOException e) { throw invalid("Journal encoding"); }
    }

    private static void writeReveals(DataOutputStream out, Map<String, Version> grants) throws IOException {
        out.writeInt(grants.size());
        for (var e : grants.entrySet()) { writeString(out,e.getKey()); writeVersion(out,e.getValue()); }
    }
    private static void writeSlots(DataOutputStream out, ByteArrayOutputStream b,
                                   Map<String, Slot> slots) throws IOException {
        out.writeInt(slots.size());
        for (var e : slots.entrySet()) {
            Slot s = e.getValue();
            writeString(out,e.getKey()); writeCategory(out,s.category()); writeString(out,s.subject());
            out.writeLong(s.revision()); out.writeByte(s.pending() ? 1 : 0);
            if (s.change() == null) out.writeInt(0);
            else {
                byte[] payload = encodeMessage(s.change());
                if (b.size() + payload.length + 4 > MAX_STATE_BYTES) throw new CapacityExceeded("Journal byte limit");
                out.writeInt(payload.length); out.write(payload);
            }
            if (b.size() > MAX_STATE_BYTES) throw new CapacityExceeded("Journal byte limit");
        }
    }

    static SharedJournal decode(byte[] b, String epoch, String own, String peer) throws IOException {
        if (b.length > MAX_STATE_BYTES) throw new IOException("Journal size");
        try (DataInputStream in = new DataInputStream(new ByteArrayInputStream(b))) {
            if (in.readInt() != STATE_MAGIC) throw new IOException("Wrong journal version");
            SharedJournal result = new SharedJournal(readString(in), readString(in), readString(in));
            if (!result.epoch.equals(epoch) || !result.own.equals(own) || !result.peer.equals(peer))
                throw new IOException("Wrong journal peer/epoch");
            int n = in.readInt();
            if (n != Category.values().length && n != Category.values().length-1) throw new IOException("Consent count");
            for (int i=0; i<n; i++) {
                Category c=readCategory(in);
                if (result.local.put(c,readVersion(in)) != null) throw new IOException("Duplicate consent");
                result.remote.put(c,readVersion(in));
            }
            if(n==Category.values().length-1&&(result.local.containsKey(Category.QUESTION)||result.local.size()!=n))throw new IOException("Legacy consent count");
            readReveals(in,result.localReveals); readReveals(in,result.remoteReveals);
            validateRevealBudget(result.localReveals);validateRevealBudget(result.remoteReveals);
            for (String key : result.localReveals.keySet()) result.requireAnswerScope(key);
            for (String key : result.remoteReveals.keySet()) result.requireAnswerScope(key);
            if (!result.mutuallyAllowed(Category.ANSWER)
                    && (!result.localReveals.isEmpty() || !result.remoteReveals.isEmpty()))
                throw new IOException("Reveal without category consent");
            result.readSlots(in,result.sent,true,MAX_RECORDS);
            result.readSlots(in,result.received,false,MAX_RECORDS-result.sent.size());
            if (in.available()>0) result.readLocal(in);
            for (String q : result.retiredCustom) {
                if (result.localReveal(q).allowed()) throw new IOException("Retired local reveal");
            }
            if (result.autoAnswerPolicy.allowed() && !result.mutuallyAllowed(Category.ANSWER))
                throw new IOException("Automatic answer policy without category consent");
            for (String q : result.autoOwnedReveals)
                if(!result.autoAnswerPolicy.allowed()||!result.localReveal(q).allowed()||result.retiredCustom.contains(q))
                    throw new IOException("Invalid automatically owned reveal");
            for (WaitingAnswer w : result.waitingAnswers.values())
                if(!result.waitingCurrent(w)||result.remoteReveal(w.subject()).allowed())
                    throw new IOException("Invalid waiting answer fence");
            for(Slot slot:result.sent.values())if(slot.change()!=null&&!result.isCurrent(slot.change()))throw new IOException("Outgoing record fence");
            for(Slot slot:result.received.values())if(slot.change()!=null&&!result.isCurrent(slot.change()))throw new IOException("Incoming record fence");
            if (in.read()!=-1) throw new IOException("Trailing journal");
            return result;
        } catch (IllegalArgumentException | NullPointerException e) {
            throw new IOException("Invalid journal",e);
        }
    }
    private void writeLocal(DataOutputStream out) throws IOException {
        if (sourceBindings.size()>MAX_SOURCE_BINDINGS || dailyAssignments.size()>MAX_RECORDS || cycleUsed.size()>MAX_CYCLE_USED)
            throw new CapacityExceeded("Local model limit");
        out.writeInt(LOCAL_MAGIC);
        out.writeInt(sourceBindings.size());
        for (SourceBinding b:sourceBindings.values()) {
            writeString(out,b.id()); writeCategory(out,b.category()); writeString(out,b.source());
            writeString(out,b.subject()); out.writeByte(b.retired()?1:0);
        }
        out.writeInt(dailyAssignments.size());
        for (DailyAssignment a:dailyAssignments.values()) {
            writeString(out,a.day()); writeString(out,a.questionId()); writeString(out,a.poolDigest());
        }
        writeString(out,cycleStart);
        out.writeInt(cycleUsed.size());
        for (String id:cycleUsed) writeString(out,id);
        if(!autoReceipts.isEmpty()) {
            out.writeInt(AUTO_MAGIC);out.writeInt(autoReceipts.size());
            for(var e:autoReceipts.entrySet()){writeString(out,e.getKey());writeString(out,e.getValue());}
        }
        if(!reconnectHost.isEmpty()||reconnectPaused){out.writeInt(RECONNECT_MAGIC);writeString(out,reconnectHost);out.writeByte(reconnectPaused?1:0);}
        if (!retiredCustom.isEmpty()) {
            out.writeInt(RETIRED_CUSTOM_MAGIC); out.writeInt(retiredCustom.size());
            for (String q : retiredCustom) writeString(out, q);
        }
        if (autoAnswerPolicy.number()>0 || !waitingAnswers.isEmpty() || !autoOwnedReveals.isEmpty()) {
            out.writeInt(WAITING_ANSWER_MAGIC); writeVersion(out,autoAnswerPolicy);
            out.writeInt(autoOwnedReveals.size());
            for(String q:autoOwnedReveals)writeString(out,q);
            out.writeInt(waitingAnswers.size());
            for(WaitingAnswer w:waitingAnswers.values()) {
                writeString(out,w.id());writeString(out,w.source());writeString(out,w.subject());
                for(String field:w.fields())writeString(out,field);
                out.writeLong(w.policy());out.writeLong(w.ownConsent());out.writeLong(w.peerConsent());out.writeLong(w.reveal());
            }
        }
    }

    private void readLocal(DataInputStream in) throws IOException {
        if (in.readInt()!=LOCAL_MAGIC) throw new IOException("Unknown local model");
        int n=in.readInt();
        if (n<0 || n>MAX_SOURCE_BINDINGS) throw new IOException("Local binding count");
        Set<String> active=new HashSet<>();
        for (int i=0;i<n;i++) {
            SourceBinding b=new SourceBinding(readString(in),readCategory(in),readString(in),readString(in),readBoolean(in));
            if (b.category()==Category.ANSWER) requireAnswerScope(b.subject());
            if (sourceBindings.put(b.id(),b)!=null || (!b.retired() && !active.add(b.category().name()+"/"+b.source())))
                throw new IOException("Duplicate local binding");
            Slot slot=sent.get(b.id());
            if (slot!=null && (slot.category()!=b.category() || !slot.subject().equals(b.subject())
                    || (b.retired() && slot.change()!=null && !slot.change().deleted())))
                throw new IOException("Local binding inconsistent");
        }
        n=in.readInt();
        if (n<0 || n>MAX_RECORDS || (n>0 && !dailyCoordinator())) throw new IOException("Daily model authority");
        for (int i=0;i<n;i++) {
            DailyAssignment a=new DailyAssignment(readString(in),readString(in),readString(in));
            Slot slot=sent.get(dailyId(epoch,a.day()));
            if (slot==null || slot.category()!=Category.DAILY || slot.revision()!=1 || !slot.subject().equals(a.day())
                    || (slot.change()!=null && !slot.change().fields().equals(List.of(a.questionId(),a.poolDigest())))
                    || dailyAssignments.put(a.day(),a)!=null)
                throw new IOException("Daily model inconsistent");
        }
        cycleStart=readString(in);
        if (dailyAssignments.isEmpty() ? !cycleStart.isEmpty() : !dailyAssignments.containsKey(cycleStart))
            throw new IOException("Question cycle start");
        n=in.readInt();
        if (n<0 || n>MAX_CYCLE_USED) throw new IOException("Question cycle count");
        Set<String> expected=new HashSet<>();
        if (!cycleStart.isEmpty()) for (DailyAssignment a:dailyAssignments.tailMap(cycleStart,true).values()) {
            if (!expected.add(a.questionId())) throw new IOException("Question repeated in cycle");
        }
        for (int i=0;i<n;i++) {
            String id=readString(in); questionId(id);
            if (!cycleUsed.add(id)) throw new IOException("Invalid question cycle");
        }
        if (!expected.equals(cycleUsed)) throw new IOException("Question cycle inconsistent");
        if(in.available()>0) {
            int marker=in.readInt();
            boolean nextMarker=true;
            if(marker==AUTO_MAGIC) {
                n=in.readInt();if(n<=0||n>MAX_AUTO_RECEIPTS)throw new IOException("Automatic receipt count");
                for(int i=0;i<n;i++) {
                    String id=readString(in),digest=readString(in);uuid(id);
                    if(!digest.matches("[0-9a-f]{64}")||autoReceipts.put(id,digest)!=null)
                        throw new IOException("Automatic receipt identity");
                }
                nextMarker=in.available()>0;
                if(nextMarker)marker=in.readInt();
            }
            if(nextMarker&&marker==RECONNECT_MAGIC) {
                reconnectHost=readString(in);reconnectPaused=readBoolean(in);
                if((!reconnectHost.isEmpty()&&!SharedReconnect.validPrivateHost(reconnectHost))||
                    (reconnectHost.isEmpty()&&!reconnectPaused))throw new IOException("Reconnect metadata");
                nextMarker=in.available()>0;
                if(nextMarker)marker=in.readInt();
            }
            if (nextMarker && marker == RETIRED_CUSTOM_MAGIC) {
                n=in.readInt();
                if(n<=0||n>MAX_RETIRED_CUSTOM)throw new IOException("Retired custom edition count");
                for(int i=0;i<n;i++) {
                    String q=readString(in); requireAnswerScope(q);
                    if(answerRef(q).scope().equals("builtin")||!retiredCustom.add(q))
                        throw new IOException("Invalid retired custom edition");
                }
                nextMarker=in.available()>0;
                if(nextMarker)marker=in.readInt();
            }
            if(nextMarker&&marker==WAITING_ANSWER_MAGIC) {
                autoAnswerPolicy=readVersion(in);
                if(autoAnswerPolicy.number()==0)throw new IOException("Empty automatic answer policy");
                n=in.readInt();if(n<0||n>MAX_REVEALS)throw new IOException("Automatic reveal count");
                for(int i=0;i<n;i++) {
                    String q=readString(in);requireAnswerScope(q);
                    if(!autoOwnedReveals.add(q))throw new IOException("Duplicate automatic reveal");
                }
                n=in.readInt();if(n<0||n>MAX_WAITING_ANSWERS)throw new IOException("Waiting answer count");
                for(int i=0;i<n;i++) {
                    WaitingAnswer w=new WaitingAnswer(readString(in),readString(in),readString(in),
                            List.of(readString(in),readString(in),readString(in)),
                            in.readLong(),in.readLong(),in.readLong(),in.readLong());
                    requireAnswerScope(w.subject());
                    if(waitingAnswers.put(w.source(),w)!=null)throw new IOException("Duplicate waiting answer");
                }
                nextMarker=false;
            }
            if(nextMarker)throw new IOException("Unknown local extension");
        }
    }

    private static void readReveals(DataInputStream in, Map<String, Version> target) throws IOException {
        int n=in.readInt();
        if (n < 0 || n > MAX_REVEALS) throw new IOException("Reveal count");
        for (int i=0; i<n; i++) {
            String key=readString(in); answerRef(key);
            if (target.put(key,readVersion(in)) != null) throw new IOException("Duplicate reveal");
        }
    }
    private void readSlots(DataInputStream in, Map<String,Slot> target,
                           boolean outgoing, int limit) throws IOException {
        int n=in.readInt();
        if (n < 0 || n > limit) throw new IOException("Record count");
        for(int i=0; i<n; i++) {
            String id=readString(in); uuid(id); Category c=readCategory(in); String subject=readString(in);
            long revision=in.readLong(); boolean pending=readBoolean(in);
            // Enforce daily authorship even for tombstones/retired watermarks
            // with no Change payload. Never let a corrupt journal appoint both.
            if (c == Category.DAILY && (!id.equals(dailyId(epoch, subject))
                    || revision != 1 || outgoing != dailyCoordinator()))
                throw new IOException("Daily slot authority");
            if (c == Category.ANSWER) requireAnswerScope(subject);
            int length=in.readInt();
            if (length < 0 || length > MAX_FRAME_BYTES) throw new IOException("Record length");
            Change change=null;
            if(length > 0) {
                byte[] payload=new byte[length];
                in.readFully(payload);
                Message message=decodeMessage(payload);
                if(!(message instanceof Change record) || !id.equals(record.id())
                        || !epoch.equals(record.epoch()) || !(outgoing ? own : peer).equals(record.sender()))
                    throw new IOException("Record binding/fence");
                change=record;
            }
            if(!outgoing && pending) throw new IOException("Pending inbound");
            if(target.put(id,new Slot(c,subject,revision,change,pending))!=null)
                throw new IOException("Duplicate record");
        }
    }
}
