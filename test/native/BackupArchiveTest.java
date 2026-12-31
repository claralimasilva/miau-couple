package br.com.miauapps.miau_couple;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import net.lingala.zip4j.io.inputstream.ZipInputStream;

final class BackupArchiveTest {
    public static void main(String[] args) throws IOException {
        String first = BackupArchive.recoveryCode();
        String second = BackupArchive.recoveryCode();
        check(first.matches("[A-Za-z0-9_-]{32}") && !first.equals(second));
        String fixture = "{\"version\":1,\"fixture\":\"Intimidade sintética 🐾\"}";
        byte[] archive = BackupArchive.encrypt(fixture, first);
        check(!new String(archive, StandardCharsets.UTF_8).contains(fixture));
        check(read(archive, first).equals(fixture));
        try {
            read(archive, second);
            throw new AssertionError("Wrong code accepted");
        } catch (IOException expected) {
            // Wrong recovery codes must fail before any recovery is reported.
        }
    }

    private static String read(byte[] bytes, String code) throws IOException {
        try (var zip = new ZipInputStream(new ByteArrayInputStream(bytes), code.toCharArray())) {
            var entry = zip.getNextEntry();
            check(entry.isEncrypted());
            check(entry.getAesExtraDataRecord().getAesKeyStrength().getKeyLength() == 32);
            return new String(zip.readAllBytes(), StandardCharsets.UTF_8);
        }
    }

    private static void check(boolean correct) {
        if (!correct) throw new AssertionError("Encrypted archive contract");
    }
}
