import 'dart:async';

// Keep Material UI on the pinned Flutter SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Parses a release tag like `miau-couple-v0.1.1` or `v0.1.1` into `0.1.1`.
String? parseReleaseVersion(String tag) {
  final cleaned = tag.trim();
  final match = RegExp(
    r'^(?:miau-couple-v|v)?([0-9]+\.[0-9]+\.[0-9]+)$',
  ).firstMatch(cleaned);
  return match?.group(1);
}

/// Returns > 0 if [remote] is newer than [current], 0 if equal, < 0 if older.
int compareSemver(String remote, String current) {
  final r = parseReleaseVersion(remote);
  final c = parseReleaseVersion(current);
  if (r == null || c == null) return 0;
  final rp = r.split('.').map(int.parse).toList();
  final cp = c.split('.').map(int.parse).toList();
  for (var i = 0; i < 3; i++) {
    if (rp[i] != cp[i]) return rp[i] - cp[i];
  }
  return 0;
}

String formatBytesMb(int bytes) {
  final mb = bytes / (1024 * 1024);
  return '${mb.toStringAsFixed(1).replaceAll('.', ',')} MB';
}

class AppUpdateInfo {
  const AppUpdateInfo({
    required this.versionName,
    required this.versionCode,
    required this.official,
  });
  final String versionName;
  final int versionCode;
  final bool official;

  factory AppUpdateInfo.fromMap(Map<Object?, Object?> map) => AppUpdateInfo(
    versionName: (map['versionName'] as String?) ?? '',
    versionCode: (map['versionCode'] as int?) ?? 0,
    official: map['official'] == true,
  );
}

class RemoteRelease {
  const RemoteRelease({
    required this.tag,
    required this.version,
    required this.notes,
    required this.assetName,
    required this.url,
    required this.size,
    required this.sha256,
  });
  final String tag;
  final String version;
  final String notes;
  final String assetName;
  final String url;
  final int size;
  final String sha256;

  factory RemoteRelease.fromMap(Map<Object?, Object?> map) {
    final tag = (map['tag'] as String?) ?? '';
    final rawVersion = (map['version'] as String?) ?? '';
    final version =
        parseReleaseVersion(rawVersion) ?? parseReleaseVersion(tag) ?? '';
    return RemoteRelease(
      tag: tag,
      version: version,
      notes: (map['notes'] as String?) ?? '',
      assetName: (map['assetName'] as String?) ?? 'Miau-Duo.apk',
      url: (map['url'] as String?) ?? '',
      size: (map['size'] as int?) ?? 0,
      sha256: (map['sha256'] as String?) ?? '',
    );
  }
}

class DownloadProgress {
  const DownloadProgress({
    required this.phase,
    required this.received,
    required this.total,
    required this.message,
    required this.version,
  });
  final String phase;
  final int received;
  final int total;
  final String message;
  final String version;

  double? get fraction =>
      total > 0 ? (received / total).clamp(0.0, 1.0).toDouble() : null;

  factory DownloadProgress.fromMap(Map<Object?, Object?> map) =>
      DownloadProgress(
        phase: (map['phase'] as String?) ?? 'idle',
        received: (map['received'] as int?) ?? 0,
        total: (map['total'] as int?) ?? 0,
        message: (map['message'] as String?) ?? '',
        version: (map['version'] as String?) ?? '',
      );
}

class AppUpdaterClient {
  const AppUpdaterClient({
    MethodChannel channel = const MethodChannel(
      'br.com.miauapps.miau_couple/updater',
    ),
  }) : _channel = channel;

  final MethodChannel _channel;

  Future<AppUpdateInfo> info() async {
    final raw = await _channel.invokeMapMethod<Object?, Object?>('info');
    if (raw == null) throw const FormatException('Versão indisponível');
    return AppUpdateInfo.fromMap(raw);
  }

  Future<RemoteRelease> check() async {
    final raw = await _channel.invokeMapMethod<Object?, Object?>('check');
    if (raw == null) throw const FormatException('Resposta vazia');
    return RemoteRelease.fromMap(raw);
  }

  Future<DownloadProgress> status() async {
    final raw = await _channel.invokeMapMethod<Object?, Object?>('status');
    if (raw == null) throw const FormatException('Estado indisponível');
    return DownloadProgress.fromMap(raw);
  }

  Future<DownloadProgress> startDownload(RemoteRelease release) async {
    final raw = await _channel
        .invokeMapMethod<Object?, Object?>('startDownload', {
          'url': release.url,
          'size': release.size,
          'sha256': release.sha256,
          'version': release.version,
        });
    if (raw == null) throw const FormatException('Download indisponível');
    return DownloadProgress.fromMap(raw);
  }

  Future<void> cancel() => _channel.invokeMethod<void>('cancel');

  Future<String> install() async =>
      (await _channel.invokeMethod<String>('install')) ?? 'unavailable';
}

class AppUpdateSheet extends StatefulWidget {
  const AppUpdateSheet({super.key, this.client = const AppUpdaterClient()});

  final AppUpdaterClient client;

  @override
  State<AppUpdateSheet> createState() => _AppUpdateSheetState();
}

class _AppUpdateSheetState extends State<AppUpdateSheet> {
  AppUpdateInfo? current;
  RemoteRelease? latest;
  DownloadProgress progress = const DownloadProgress(
    phase: 'idle',
    received: 0,
    total: 0,
    message: '',
    version: '',
  );
  Timer? poll;
  bool checking = false;
  bool upToDate = false;
  String? error;
  String? infoMessage;

  @override
  void initState() {
    super.initState();
    unawaited(initialize());
  }

  @override
  void dispose() {
    poll?.cancel();
    super.dispose();
  }

  void ensurePolling() {
    final active =
        progress.phase == 'downloading' || progress.phase == 'verifying';
    if (active && poll == null) {
      poll = Timer.periodic(const Duration(milliseconds: 250), (_) {
        unawaited(refreshStatus());
      });
    } else if (!active) {
      poll?.cancel();
      poll = null;
    }
  }

  Future<void> initialize() async {
    setState(() {
      checking = true;
      error = null;
    });
    try {
      final appInfo = await widget.client.info();
      final status = await widget.client.status();
      if (!mounted) return;
      setState(() {
        current = appInfo;
        progress = status;
      });
      ensurePolling();
      await check();
    } on MissingPluginException {
      if (!mounted) return;
      setState(() {
        checking = false;
        error = 'Atualizações pelo app não estão disponíveis nesta versão.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        checking = false;
        error = 'Não foi possível verificar atualizações agora.';
      });
    }
  }

  Future<void> check() async {
    final appInfo = current;
    if (appInfo == null) return;
    setState(() {
      checking = true;
      error = null;
      infoMessage = null;
      upToDate = false;
    });
    try {
      final remote = await widget.client.check();
      if (!mounted) return;
      final newer = compareSemver(remote.version, appInfo.versionName) > 0;
      setState(() {
        latest = remote;
        upToDate = !newer;
        checking = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        checking = false;
        error =
            'Não foi possível consultar o GitHub agora. Confira sua conexão.';
      });
    }
  }

  Future<void> refreshStatus() async {
    try {
      final status = await widget.client.status();
      if (!mounted) return;
      setState(() => progress = status);
      ensurePolling();
    } catch (_) {
      poll?.cancel();
      poll = null;
    }
  }

  Future<void> download() async {
    final release = latest;
    if (release == null) return;
    setState(() {
      error = null;
      infoMessage = null;
    });
    try {
      final status = await widget.client.startDownload(release);
      if (!mounted) return;
      setState(() => progress = status);
      ensurePolling();
    } catch (_) {
      if (!mounted) return;
      setState(() => error = 'Não foi possível iniciar o download.');
    }
  }

  Future<void> cancel() async {
    try {
      await widget.client.cancel();
      await refreshStatus();
    } catch (_) {}
  }

  Future<void> install() async {
    setState(() {
      error = null;
      infoMessage = null;
    });
    try {
      final outcome = await widget.client.install();
      if (!mounted) return;
      switch (outcome) {
        case 'needs_permission':
          setState(
            () => infoMessage =
                'Permita “Instalar apps desconhecidos” nas configurações do Android e depois toque em Instalar novamente.',
          );
        case 'launched':
          setState(
            () => infoMessage =
                'Instalador do Android aberto. Confirme para concluir a atualização.',
          );
        case 'missing':
          setState(
            () => error =
                'O arquivo da atualização não foi encontrado. Baixe novamente.',
          );
        default:
          setState(
            () => error =
                'A instalação pelo app só está disponível na versão oficial do Miau Duo.',
          );
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => error = 'Não foi possível abrir o instalador do Android.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appInfo = current;
    final release = latest;
    final downloading = progress.phase == 'downloading';
    final verifying = progress.phase == 'verifying';
    final ready =
        progress.phase == 'ready' &&
        release != null &&
        (progress.version.isEmpty || progress.version == release.version);
    final fraction = progress.fraction;
    final percentText = fraction == null
        ? ''
        : '${(fraction * 100).round()}% · ';

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Atualizações', style: Theme.of(context).textTheme.titleLarge),
            if (appInfo != null) ...[
              const SizedBox(height: 6),
              Text('Versão instalada: ${appInfo.versionName}'),
            ],
            const SizedBox(height: 14),
            if (checking) ...[
              const LinearProgressIndicator(),
              const SizedBox(height: 8),
              const Text('Verificando novidades no GitHub…'),
            ] else if (downloading) ...[
              LinearProgressIndicator(value: fraction),
              const SizedBox(height: 8),
              Semantics(
                liveRegion: true,
                child: Text(
                  progress.total > 0
                      ? 'Baixando atualização: $percentText${formatBytesMb(progress.received)} de ${formatBytesMb(progress.total)}'
                      : 'Baixando atualização: ${formatBytesMb(progress.received)}',
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: cancel,
                child: const Text('Cancelar download'),
              ),
            ] else if (verifying) ...[
              const LinearProgressIndicator(),
              const SizedBox(height: 8),
              const Text('Verificando a integridade do arquivo (SHA-256)…'),
            ] else if (ready) ...[
              Text(
                'Atualização ${release.version} pronta para instalar.',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: install,
                icon: const Icon(Icons.install_mobile),
                label: const Text('Instalar atualização'),
              ),
            ] else if (upToDate) ...[
              const Text('Você já está na versão mais recente.'),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: check,
                icon: const Icon(Icons.refresh),
                label: const Text('Verificar novamente'),
              ),
            ] else if (release != null && appInfo != null && !upToDate) ...[
              Text(
                'Nova versão disponível: ${release.version}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (release.size > 0) ...[
                const SizedBox(height: 4),
                Text('Tamanho: ${formatBytesMb(release.size)}'),
              ],
              if (release.notes.trim().isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.secondaryContainer,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    release.notes.trim(),
                    style: TextStyle(color: colors.onSecondaryContainer),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              if (appInfo.official)
                FilledButton.icon(
                  onPressed: download,
                  icon: const Icon(Icons.download),
                  label: const Text('Baixar atualização'),
                )
              else
                const Text(
                  'Esta instalação é de teste. O APK oficial é um aplicativo separado e deve ser instalado pelo GitHub.',
                ),
            ],
            if (progress.phase == 'error' && progress.message.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(progress.message, style: TextStyle(color: colors.error)),
              if (release != null && appInfo?.official == true) ...[
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: download,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Tentar novamente'),
                ),
              ],
            ],
            if (progress.phase == 'cancelled') ...[
              const SizedBox(height: 10),
              const Text('Download cancelado.'),
              if (release != null && appInfo?.official == true) ...[
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: download,
                  icon: const Icon(Icons.download),
                  label: const Text('Baixar novamente'),
                ),
              ],
            ],
            if (error != null) ...[
              const SizedBox(height: 10),
              Semantics(
                liveRegion: true,
                child: Text(error!, style: TextStyle(color: colors.error)),
              ),
              if (!checking && current != null) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: check,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Tentar novamente'),
                ),
              ],
            ],
            if (infoMessage != null) ...[
              const SizedBox(height: 10),
              Semantics(liveRegion: true, child: Text(infoMessage!)),
            ],
            const SizedBox(height: 10),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Fechar'),
            ),
          ],
        ),
      ),
    );
  }
}
