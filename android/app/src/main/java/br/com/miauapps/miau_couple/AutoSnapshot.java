package br.com.miauapps.miau_couple;

import java.io.*;
import java.nio.ByteBuffer;
import java.nio.charset.*;
import java.util.*;

/** Local encrypted snapshot envelope. The personal JSON is the only part
 * returned by VaultStorage.read/export. A pending typed intent is saved in
 * the same AtomicFile as the personal edit; never transmitted as an envelope. */
final class AutoSnapshot {
    static final int MAX_BYTES=8*1024*1024, MAX_INTENT=1024*1024;
    private static final int MAGIC=0x4d435632; // MCV2
    record State(String personal,SharedJournal.AutoBatch pending) {
        State { Objects.requireNonNull(personal); if(!personal.startsWith("{"))throw new IllegalArgumentException("Invalid personal snapshot"); }
    }
    static byte[] encode(State state) throws IOException {
        byte[] personal=state.personal().getBytes(StandardCharsets.UTF_8);
        if(state.pending()==null) {
            if(personal.length>MAX_BYTES)throw new IOException("Personal snapshot limit");
            return personal; // preserve exact legacy codec for ordinary saves
        }
        byte[] pending=encodeBatch(state.pending());
        if(personal.length+pending.length+12>MAX_BYTES)throw new IOException("Snapshot intent limit");
        ByteArrayOutputStream bytes=new ByteArrayOutputStream();
        DataOutputStream out=new DataOutputStream(bytes);
        out.writeInt(MAGIC);out.writeInt(personal.length);out.write(personal);
        out.writeInt(pending.length);out.write(pending);out.flush();
        Arrays.fill(personal,(byte)0);Arrays.fill(pending,(byte)0);
        return bytes.toByteArray();
    }
    static State decode(byte[] raw) throws IOException {
        if(raw.length==0||raw.length>MAX_BYTES)throw new IOException("Snapshot size");
        // Existing CoupleData JSON always starts with '{'.
        if(raw[0]=='{')return new State(decodeUtf8(raw),null);
        try(DataInputStream in=new DataInputStream(new ByteArrayInputStream(raw))) {
            if(in.readInt()!=MAGIC)throw new IOException("Unknown snapshot envelope");
            byte[] personal=readBytes(in,MAX_BYTES),pending=readBytes(in,MAX_INTENT);
            try {
                if(in.read()!=-1)throw new IOException("Trailing snapshot data");
                return new State(decodeUtf8(personal),decodeBatch(pending));
            } finally {Arrays.fill(personal,(byte)0);Arrays.fill(pending,(byte)0);}
        } catch(IllegalArgumentException e){throw new IOException("Invalid snapshot envelope",e);}
    }
    /** Pure recovery decision used by the Android AtomicFile adapter.
     * Receipt replay is checked before current fences; an already committed
     * waiting intent may have changed its own reveal revision. */
    record Recovery(SharedJournal next,boolean discarded,boolean fenceSession) {}
    static boolean changesAnswerFence(SharedJournal.AutoBatch batch) {
        return batch.changes().stream().anyMatch(item->item.kind().waiting()||
                (item.category()==SharedJournal.Category.ANSWER&&item.kind().deleting()));
    }
    /**
     * Validate the exact transition before writing personal JSON plus intent.
     * Existing intent must first be recovered and durably cleared. Compaction
     * here is only a simulation; the actual journal is not written until the
     * new authenticated intent is durable.
     */
    static void preflight(SharedJournal journal,State previous,SharedJournal.AutoBatch batch) {
        if(previous!=null&&previous.pending()!=null)
            throw new IllegalArgumentException("Previous automatic intent is still pending");
        journal.restrictAutomaticReceipt(batch).applyAutomatic(batch);
    }
    static Recovery recover(SharedJournal journal,SharedJournal.AutoBatch batch) {
        boolean same=journal.epoch().equals(batch.epoch())&&journal.own().equals(batch.own())&&journal.peer().equals(batch.peer());
        if(!same)return new Recovery(journal,true,false);
        // Check a genuine pending receipt before current proof, and keep it
        // while the encrypted snapshot still contains that exact intent.
        // This also migrates old accumulated MCA1 receipts without guessing
        // which UUID is newest or losing the one required for replay.
        if(journal.automaticBatchApplied(batch))
            return new Recovery(journal.restrictAutomaticReceipt(batch),false,false);
        for(var item:batch.changes())if(!journal.automaticProofCurrent(item))
            return new Recovery(journal,true,false);
        SharedJournal compact=journal.restrictAutomaticReceipt(batch);
        SharedJournal next=compact.applyAutomatic(batch).next();
        return new Recovery(next,false,next!=compact&&changesAnswerFence(batch));
    }

    /** Minimal current singleton evidence, parsed from the authenticated
     * personal snapshot by Android. Never serialize the profile object. */
    record CurrentProfile(String displayName,String mode,String start,String wedding) {
        CurrentProfile {
            Objects.requireNonNull(displayName);Objects.requireNonNull(mode);
            Objects.requireNonNull(start);Objects.requireNonNull(wedding);
        }
    }
    static void verifyProfileSeed(List<SharedJournal.ProfileSeed> seeds,CurrentProfile actual) {
        for(var seed:seeds) {
            List<String> expected=switch(seed.category()) {
                case NAME -> List.of(actual.displayName());
                case DATES -> List.of(actual.mode(),actual.start(),actual.wedding());
                default -> throw new IllegalArgumentException("Unexpected current profile seed");
            };
            if(!expected.equals(seed.fields()))throw new IllegalArgumentException("Current profile changed after confirmation");
        }
    }

    /** Only the explicit current-day save may publish a previously private
     * mood. Validate the exact local payload before persisting the intent;
     * later recovery relies on this durable, consent-fenced intent. */
    static void verifyMoodPublication(SharedJournal.AutoBatch batch,String today,List<String> actual) {
        var explicit=batch.changes().stream().filter(c->c.kind()==SharedJournal.AutoKind.PUBLISH_MOOD).toList();
        if(explicit.isEmpty())return;
        if(explicit.size()!=1||batch.changes().size()!=1)
            throw new IllegalArgumentException("Explicit mood must be isolated");
        var item=explicit.get(0);
        if(!item.source().equals("mood:"+today)||actual.isEmpty()||
                !today.equals(actual.get(0))||!actual.equals(item.fields()))
            throw new IllegalArgumentException("Current mood does not match explicit save");
    }

    /** Answer-only local snapshot evidence. Android parses its already
     * authenticated JSON into these rows; no profile/history goes to LAN.
     * IDs from unselected/unrecognized answers are still historical. */
    record AnswerRow(String localId,String questionId,String prompt,String response,String when,
                     boolean peerQuestion,String questionPeer,String questionEpoch) {
        AnswerRow {
            Objects.requireNonNull(localId);Objects.requireNonNull(questionId);Objects.requireNonNull(prompt);
            Objects.requireNonNull(response);Objects.requireNonNull(when);
            Objects.requireNonNull(questionPeer);Objects.requireNonNull(questionEpoch);
            if(!localId.isEmpty()&&!localId.matches("local-[0-9]+"))
                throw new IllegalArgumentException("Invalid local answer ID");
        }
        boolean sameWithoutId(AnswerRow other) {
            return questionId.equals(other.questionId)&&prompt.equals(other.prompt)&&
                    response.equals(other.response)&&when.equals(other.when)&&peerQuestion==other.peerQuestion&&
                    questionPeer.equals(other.questionPeer)&&questionEpoch.equals(other.questionEpoch);
        }
        boolean exactQuestion(SharedJournal.AutoBatch batch,String subject) {
            if(peerQuestion) {
                return questionPeer.equals(batch.peer())&&questionEpoch.equals(batch.epoch())&&
                        subject.equals(SharedJournal.answerSubject(batch.peer(),questionId,prompt));
            }
            if(!questionPeer.isEmpty()||!questionEpoch.isEmpty())return false;
            return subject.equals(SharedJournal.answerSubject("builtin",questionId,prompt))||
                    subject.equals(SharedJournal.answerSubject(batch.own(),questionId,prompt));
        }
        boolean exactFields(List<String> fields) {
            return fields.equals(List.of(prompt,response,when));
        }
    }
    private static Map<String,AnswerRow> indexAnswers(List<AnswerRow> rows) {
        Map<String,AnswerRow> result=new HashMap<>();
        for(AnswerRow row:rows)if(!row.localId().isEmpty()&&result.put(row.localId(),row)!=null)
            throw new IllegalArgumentException("Duplicate local answer identity");
        return result;
    }
    static void verifyAnswerChanges(SharedJournal.AutoBatch batch,List<AnswerRow> before,List<AnswerRow> after) {
        Map<String,AnswerRow> old=indexAnswers(before),fresh=indexAnswers(after);
        for(var item:batch.changes()) {
            if(item.category()!=SharedJournal.Category.ANSWER)continue;
            if(!item.source().startsWith("answer:"))throw new IllegalArgumentException("Answer source");
            String id=item.source().substring(7);
            if(!id.matches("local-[0-9]+"))throw new IllegalArgumentException("Answer source ID");
            AnswerRow previous=old.get(id),current=fresh.get(id);
            if(item.kind().creating()) {
                if(previous!=null||current==null||!current.exactQuestion(batch,item.subject())||
                        !current.exactFields(item.fields())||
                        before.stream().anyMatch(row->row.localId().isEmpty()&&row.sameWithoutId(current)))
                    throw new IllegalArgumentException("Answer history is not a new creation");
            } else if(item.kind().deleting()) {
                if(previous==null||current!=null||!previous.exactQuestion(batch,item.subject()))
                    throw new IllegalArgumentException("Answer removal not proven");
            } else {
                if(previous==null||current==null||!previous.exactQuestion(batch,item.subject())||
                        !current.exactQuestion(batch,item.subject())||!current.exactFields(item.fields()))
                    throw new IllegalArgumentException("Answer update not proven");
            }
        }
    }

    private static byte[] encodeBatch(SharedJournal.AutoBatch batch) throws IOException {
        ByteArrayOutputStream bytes=new ByteArrayOutputStream();
        DataOutputStream out=new DataOutputStream(bytes);
        string(out,batch.id());string(out,batch.epoch());string(out,batch.own());string(out,batch.peer());
        out.writeInt(batch.changes().size());
        for(var c:batch.changes()) {
            string(out,c.kind().name());string(out,c.category().name());string(out,c.source());string(out,c.subject());
            var f=c.proof();out.writeLong(f.senderConsent());out.writeLong(f.receiverConsent());
            out.writeLong(f.senderReveal());out.writeLong(f.receiverReveal());
            if(c.kind().waiting()) {
                out.writeLong(c.waitingPolicy());string(out,c.waitingBinding());
                out.writeLong(c.waitingLocalReveal());out.writeLong(c.waitingPeerReveal());
            }
            out.writeInt(c.fields().size());for(String field:c.fields())string(out,field);
            if(bytes.size()>MAX_INTENT)throw new IOException("Intent size");
        }
        out.flush();return bytes.toByteArray();
    }
    private static SharedJournal.AutoBatch decodeBatch(byte[] raw) throws IOException {
        if(raw.length>MAX_INTENT)throw new IOException("Intent size");
        try(DataInputStream in=new DataInputStream(new ByteArrayInputStream(raw))) {
            String id=string(in),epoch=string(in),own=string(in),peer=string(in);
            int count=in.readInt();if(count<1||count>64)throw new IOException("Intent count");
            List<SharedJournal.AutoChange> items=new ArrayList<>();
            for(int i=0;i<count;i++){
                var kind=SharedJournal.AutoKind.valueOf(string(in));var c=SharedJournal.Category.valueOf(string(in));
                String source=string(in),subject=string(in);
                var proof=new SharedJournal.Fence(in.readLong(),in.readLong(),in.readLong(),in.readLong());
                long waitingPolicy=kind.waiting()?in.readLong():0;
                String waitingBinding=kind.waiting()?string(in):"";
                long waitingLocalReveal=kind.waiting()?in.readLong():0;
                long waitingPeerReveal=kind.waiting()?in.readLong():0;
                int n=in.readInt();if(n<0||n>5)throw new IOException("Intent fields");
                List<String> fields=new ArrayList<>();for(int k=0;k<n;k++)fields.add(string(in));
                items.add(new SharedJournal.AutoChange(kind,c,source,subject,fields,proof,waitingPolicy,
                        waitingBinding,waitingLocalReveal,waitingPeerReveal));
            }
            if(in.read()!=-1)throw new IOException("Trailing intent");
            return new SharedJournal.AutoBatch(id,epoch,own,peer,items);
        }catch(IllegalArgumentException e){throw new IOException("Invalid automatic intent",e);}
    }
    private static void string(DataOutputStream out,String value)throws IOException{
        byte[] b=value.getBytes(StandardCharsets.UTF_8);
        if(b.length>SharedJournal.MAX_FRAME_BYTES)throw new IOException("Intent field size");
        out.writeInt(b.length);out.write(b);
    }
    private static String string(DataInputStream in)throws IOException{return decodeUtf8(readBytes(in,SharedJournal.MAX_FRAME_BYTES));}
    private static byte[] readBytes(DataInputStream in,int limit)throws IOException{
        int n=in.readInt();if(n<0||n>limit||n>in.available())throw new IOException("Envelope length");
        byte[] b=new byte[n];in.readFully(b);return b;
    }
    private static String decodeUtf8(byte[] bytes)throws IOException{
        return StandardCharsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes)).toString();
    }
}
