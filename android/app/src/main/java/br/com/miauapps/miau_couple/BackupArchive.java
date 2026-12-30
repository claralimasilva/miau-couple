package br.com.miauapps.miau_couple;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.Base64;
import net.lingala.zip4j.io.outputstream.ZipOutputStream;
import net.lingala.zip4j.model.ZipParameters;
import net.lingala.zip4j.model.enums.AesKeyStrength;
import net.lingala.zip4j.model.enums.EncryptionMethod;

final class BackupArchive {
    private BackupArchive() {}

    static String recoveryCode() {
        byte[] random = new byte[24];
        new SecureRandom().nextBytes(random);
        try {
            return Base64.getUrlEncoder().withoutPadding().encodeToString(random);
        } finally {
            Arrays.fill(random, (byte) 0);
        }
    }

    static byte[] encrypt(String snapshot, String recoveryCode) throws IOException {
        byte[] data = snapshot.getBytes(StandardCharsets.UTF_8);
        char[] password = recoveryCode.toCharArray();
        try {
            var output = new ByteArrayOutputStream();
            var options = new ZipParameters();
            options.setFileNameInZip("miau-couple.json");
            options.setEncryptFiles(true);
            options.setEncryptionMethod(EncryptionMethod.AES);
            options.setAesKeyStrength(AesKeyStrength.KEY_STRENGTH_256);
            try (var zip = new ZipOutputStream(output, password)) {
                zip.putNextEntry(options);
                zip.write(data);
                zip.closeEntry();
            }
            return output.toByteArray();
        } finally {
            Arrays.fill(data, (byte) 0);
            Arrays.fill(password, '\0');
        }
    }
}
