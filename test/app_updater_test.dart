// Keep Material UI on the pinned Flutter SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/app_updater.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/app-updater');
  const client = AppUpdaterClient(channel: channel);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('parseReleaseVersion and compareSemver handle tags accurately', () {
    expect(parseReleaseVersion('miau-couple-v0.1.1'), '0.1.1');
    expect(parseReleaseVersion('v1.2.3'), '1.2.3');
    expect(parseReleaseVersion('0.1.0'), '0.1.0');
    expect(parseReleaseVersion('invalid'), isNull);
    expect(compareSemver('miau-couple-v0.1.2', '0.1.1'), greaterThan(0));
    expect(compareSemver('miau-couple-v0.2.0', '0.1.9'), greaterThan(0));
    expect(compareSemver('miau-couple-v0.1.1', '0.1.1'), 0);
    expect(compareSemver('miau-couple-v0.1.0', '0.1.1'), lessThan(0));
    expect(formatBytesMb(1024 * 1024 * 58), '58,0 MB');
  });

  testWidgets('AppUpdateSheet reports up-to-date when on latest version', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      return switch (call.method) {
        'info' => {'versionName': '0.1.1', 'versionCode': 2, 'official': true},
        'status' => {
          'phase': 'idle',
          'received': 0,
          'total': 0,
          'message': '',
          'version': '',
        },
        'check' => {
          'tag': 'miau-couple-v0.1.1',
          'notes': 'Notas',
          'assetName': 'Miau-Duo-0.1.1.apk',
          'url':
              'https://github.com/claralimasilva/miau-couple/releases/download/miau-couple-v0.1.1/Miau-Duo-0.1.1.apk',
          'size': 60000000,
          'sha256': '',
        },
        _ => throw StateError('Unexpected call ${call.method}'),
      };
    });

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: AppUpdateSheet(client: client)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Versão instalada: 0.1.1'), findsOneWidget);
    expect(find.text('Você já está na versão mais recente.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'AppUpdateSheet downloads with progress percentage and launches installer',
    (tester) async {
      var phase = 'idle';
      var received = 0;
      const total = 10 * 1024 * 1024;
      var installOutcome = 'needs_permission';
      messenger.setMockMethodCallHandler(channel, (call) async {
        return switch (call.method) {
          'info' => {
            'versionName': '0.1.0',
            'versionCode': 1,
            'official': true,
          },
          'status' => {
            'phase': phase,
            'received': received,
            'total': total,
            'message': '',
            'version': '0.1.1',
          },
          'check' => {
            'tag': 'miau-couple-v0.1.1',
            'notes': 'Conexão por link adicionada.',
            'assetName': 'Miau-Duo-0.1.1.apk',
            'url':
                'https://github.com/claralimasilva/miau-couple/releases/download/miau-couple-v0.1.1/Miau-Duo-0.1.1.apk',
            'size': total,
            'sha256': '',
          },
          'startDownload' => () {
            phase = 'downloading';
            received = 5 * 1024 * 1024;
            return {
              'phase': phase,
              'received': received,
              'total': total,
              'message': '',
              'version': '0.1.1',
            };
          }(),
          'install' => installOutcome,
          _ => throw StateError('Unexpected call ${call.method}'),
        };
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: AppUpdateSheet(client: client)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Nova versão disponível: 0.1.1'), findsOneWidget);
      expect(find.text('Conexão por link adicionada.'), findsOneWidget);

      await tester.tap(find.text('Baixar atualização'));
      await tester.pump();

      expect(
        find.text('Baixando atualização: 50% · 5,0 MB de 10,0 MB'),
        findsOneWidget,
      );
      expect(find.text('Cancelar download'), findsOneWidget);

      phase = 'ready';
      received = total;
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      expect(
        find.text('Atualização 0.1.1 pronta para instalar.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Instalar atualização'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Instalar apps desconhecidos'),
        findsOneWidget,
      );

      installOutcome = 'launched';
      await tester.tap(find.text('Instalar atualização'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Instalador do Android aberto'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('AppUpdateSheet warns on non-official test builds', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      return switch (call.method) {
        'info' => {'versionName': '0.1.0', 'versionCode': 1, 'official': false},
        'status' => {
          'phase': 'idle',
          'received': 0,
          'total': 0,
          'message': '',
          'version': '',
        },
        'check' => {
          'tag': 'miau-couple-v0.1.1',
          'notes': 'Notas',
          'assetName': 'Miau-Duo-0.1.1.apk',
          'url':
              'https://github.com/claralimasilva/miau-couple/releases/download/miau-couple-v0.1.1/Miau-Duo-0.1.1.apk',
          'size': 60000000,
          'sha256': '',
        },
        _ => throw StateError('Unexpected call ${call.method}'),
      };
    });

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: AppUpdateSheet(client: client)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Baixar atualização'), findsNothing);
    expect(find.textContaining('instalação é de teste'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
