import 'package:flutter/services.dart';

import 'model.dart';

typedef LanStatus = ({
  String phase,
  String message,
  String qr,
  String matrix,
  String code,
  String confirmationToken,
  bool paired,
  bool pending,
  Mood? peerMood,
  int receivedAt,
  int receivedSequence,
});

const LanStatus emptyLanStatus = (
  phase: 'offline',
  message: '',
  qr: '',
  matrix: '',
  code: '',
  confirmationToken: '',
  paired: false,
  pending: false,
  peerMood: null,
  receivedAt: 0,
  receivedSequence: 0,
);

const LanStatus unavailableLanStatus = (
  phase: 'unavailable',
  message:
      'Conexão local indisponível. Confira se o aparelho está desbloqueado.',
  qr: '',
  matrix: '',
  code: '',
  confirmationToken: '',
  paired: false,
  pending: false,
  peerMood: null,
  receivedAt: 0,
  receivedSequence: 0,
);

/// Only the user-selected mood is accepted by the transport. No snapshot or
/// question data crosses this bridge.
abstract interface class LanLink {
  Future<LanStatus> status();
  Future<void> action(String method, [String? value]);
  Future<bool> requestCamera();
  Future<String?> takeScan();
}

class AndroidLanLink implements LanLink {
  const AndroidLanLink();
  static const _channel = MethodChannel('br.com.miauapps.miau_couple/lan');

  @override
  Future<LanStatus> status() async {
    final raw = (await _channel.invokeMapMethod<String, dynamic>('status'))!;
    final mood = raw['peerMood'] as String;
    return (
      phase: raw['phase'] as String,
      message: raw['message'] as String,
      qr: raw['qr'] as String,
      matrix: raw['matrix'] as String,
      code: raw['code'] as String,
      confirmationToken: raw['confirmationToken'] as String,
      paired: raw['paired'] as bool,
      pending: raw['pending'] as bool,
      peerMood: mood.isEmpty ? null : Mood.values.byName(mood),
      receivedAt: raw['receivedAt'] as int,
      receivedSequence: raw['receivedSequence'] as int,
    );
  }

  @override
  Future<void> action(String method, [String? value]) async {
    const allowed = {
      'invite',
      'connect',
      'confirm',
      'cancel',
      'shareMood',
      'forget',
    };
    if (!allowed.contains(method)) throw ArgumentError('Ação desconhecida');
    if (method == 'confirm' && (value == null || value.isEmpty)) {
      throw ArgumentError('Confirmação sem tentativa exibida');
    }
    await _channel.invokeMethod<void>(method, value);
  }

  @override
  Future<bool> requestCamera() async =>
      await _channel.invokeMethod<bool>('requestCamera') ?? false;

  @override
  Future<String?> takeScan() => _channel.invokeMethod<String>('takeScan');
}
