import 'dart:typed_data';

/// Contracts reserved for a future transport. The individual app registers no implementation.
enum SharedResource { mood, answerReveal, giftList }

typedef PeerId = String;
typedef MessageId = String;

/// The QR carries an expiring invitation and authenticated identity binding.
/// Implementations must confirm the same peer on both devices.
abstract interface class PartnerPairing {
  Future<Uint8List> createQrInvitation();
  Future<PeerId> authenticateQrInvitation(Uint8List invitation);
  Future<void> revokePeer(PeerId peer);
}

/// Temporary signaling envelopes expire and carry no application records.
abstract interface class EphemeralSignaling {
  Future<void> send(String rendezvous, Uint8List envelope, DateTime expiresAt);
  Stream<Uint8List> receive(String rendezvous);
}

/// Implementations must authenticate the WebRTC peer against the QR identity.
abstract interface class AuthenticatedPeerTransport {
  Future<void> send(PeerId peer, Uint8List encryptedEnvelope);
  Stream<Uint8List> receive(PeerId peer);
}

abstract interface class SharingConsent {
  Future<bool> allowsSend(PeerId peer, SharedResource resource, String subject);
  Future<bool> allowsReceipt(
    PeerId peer,
    SharedResource resource,
    String subject,
  );
  Future<void> revoke(PeerId peer, SharedResource resource, String subject);
}

/// Queue only authorized, encrypted envelopes. Check consent before enqueue,
/// retry, and receipt; keep partner plaintext out of storage before consent.
abstract interface class LocalDeliveryQueue {
  Future<void> enqueue(PeerId peer, MessageId id, Uint8List encryptedEnvelope);
  Future<void> recordAuthenticatedReceipt(PeerId peer, MessageId id);
  Future<void> discardRevoked(
    PeerId peer,
    SharedResource resource,
    String subject,
  );
}
