import 'package:flutter/services.dart';

abstract interface class Vault {
  Future<String?> unlock();
  Future<void> lock();
  Future<void> save(String json);
  Future<String> recoveryCode();
  Future<bool> export(String code);
}

class AndroidVault implements Vault {
  const AndroidVault();

  static const _channel = MethodChannel('br.com.miauapps.miau_couple/vault');

  @override
  Future<String?> unlock() => _channel.invokeMethod<String>('unlock');

  @override
  Future<void> lock() => _channel.invokeMethod<void>('lock');

  @override
  Future<void> save(String json) => _channel.invokeMethod<void>('save', json);

  @override
  Future<String> recoveryCode() async =>
      (await _channel.invokeMethod<String>('recoveryCode'))!;

  @override
  Future<bool> export(String code) async =>
      (await _channel.invokeMethod<bool>('export', code)) ?? false;
}
