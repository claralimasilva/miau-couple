package br.com.miauapps.miau_couple;

import java.net.Socket;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.security.cert.CertificateException;
import java.security.cert.X509Certificate;
import java.security.interfaces.ECPublicKey;
import java.security.Principal;
import javax.net.ssl.KeyManager;
import javax.net.ssl.SSLContext;
import javax.net.ssl.SSLEngine;
import javax.net.ssl.SSLSocket;
import javax.net.ssl.TrustManager;
import javax.net.ssl.X509ExtendedKeyManager;
import javax.net.ssl.X509TrustManager;

/** TLS 1.3, mutual certificates. A null pin is invitation-only, before human confirmation. */
final class LanTls {
    record Identity(PrivateKey key, X509Certificate certificate) {}

    static String fingerprint(X509Certificate cert) throws Exception {
        return LanState.hex(MessageDigest.getInstance("SHA-256").digest(cert.getEncoded()), 32);
    }

    static void verifyCertificate(X509Certificate[] chain, String pin) throws CertificateException {
        try {
            if (chain == null || chain.length != 1 ||
                !(chain[0].getPublicKey() instanceof ECPublicKey key) ||
                key.getParams().getOrder().bitLength() < 256)
                throw new CertificateException("Invalid peer certificate");
            X509Certificate cert = chain[0];
            cert.checkValidity();
            cert.verify(cert.getPublicKey());
            if (pin != null && !MessageDigest.isEqual(
                pin.getBytes(java.nio.charset.StandardCharsets.US_ASCII),
                fingerprint(cert).getBytes(java.nio.charset.StandardCharsets.US_ASCII)))
                throw new CertificateException("Wrong peer certificate");
        } catch (CertificateException failure) {
            throw failure;
        } catch (Exception failure) {
            throw new CertificateException("Invalid peer certificate", failure);
        }
    }

    static SSLContext context(Identity identity, String pin) throws Exception {
        if (pin != null && !LanState.validPin(pin))
            throw new IllegalArgumentException("Invalid certificate pin");
        X509ExtendedKeyManager keys = new X509ExtendedKeyManager() {
            private String alias(String type) {
                return "EC".equals(type) || "ECDSA".equals(type) ? "local" : null;
            }
            private String choose(String[] types) {
                if (types != null) for (String type : types)
                    if (alias(type) != null) return "local";
                return null;
            }
            @Override public String[] getClientAliases(String type, Principal[] issuers) {
                return alias(type) == null ? null : new String[]{"local"};
            }
            @Override public String chooseClientAlias(String[] types, Principal[] issuers, Socket socket) {
                return choose(types);
            }
            @Override public String[] getServerAliases(String type, Principal[] issuers) {
                return getClientAliases(type, issuers);
            }
            @Override public String chooseServerAlias(String type, Principal[] issuers, Socket socket) {
                return alias(type);
            }
            @Override public String chooseEngineClientAlias(String[] types, Principal[] issuers, SSLEngine engine) {
                return choose(types);
            }
            @Override public String chooseEngineServerAlias(String type, Principal[] issuers, SSLEngine engine) {
                return alias(type);
            }
            @Override public X509Certificate[] getCertificateChain(String alias) {
                return "local".equals(alias) ? new X509Certificate[]{identity.certificate()} : null;
            }
            @Override public PrivateKey getPrivateKey(String alias) {
                return "local".equals(alias) ? identity.key() : null;
            }
        };
        X509TrustManager trust = new X509TrustManager() {
            @Override public void checkClientTrusted(X509Certificate[] chain, String type) throws CertificateException {
                verifyCertificate(chain, pin);
            }
            @Override public void checkServerTrusted(X509Certificate[] chain, String type) throws CertificateException {
                verifyCertificate(chain, pin);
            }
            @Override public X509Certificate[] getAcceptedIssuers() { return new X509Certificate[0]; }
        };
        SSLContext context = SSLContext.getInstance("TLS");
        context.init(new KeyManager[]{keys}, new TrustManager[]{trust}, null);
        return context;
    }

    static SSLSocket secure(Socket raw, Identity identity, String pin, boolean server) throws Exception {
        SSLSocket socket = (SSLSocket) context(identity, pin).getSocketFactory().createSocket(
            raw, raw.getInetAddress().getHostAddress(), raw.getPort(), true);
        try {
            socket.setUseClientMode(!server);
            if (server) socket.setNeedClientAuth(true);
            socket.setEnabledProtocols(new String[]{"TLSv1.3"});
            socket.setSoTimeout(15000);
            socket.startHandshake();
            if (!"TLSv1.3".equals(socket.getSession().getProtocol()))
                throw new CertificateException("Unexpected TLS protocol");
            return socket;
        } catch (Exception failure) {
            socket.close();
            throw failure;
        }
    }

    static String peerPin(SSLSocket socket) throws Exception {
        return fingerprint((X509Certificate) socket.getSession().getPeerCertificates()[0]);
    }
}
