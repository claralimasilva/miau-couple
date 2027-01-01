// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miau_couple/agenda.dart';
import 'package:miau_couple/main.dart';
import 'package:miau_couple/model.dart';
import 'package:miau_couple/shared_link.dart';
import 'lan_ui_test.dart' show TestLan;
import 'shared_ui_test.dart' show capability, status, revealOnPage;
import 'widget_test.dart' show TestVault, date, screen, tap;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('test/restore');
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(AgendaController.channel, null);
  });
  final saved = {
    'id': 2,
    'name': 'Pessoal',
    'scope': 'abc/1/1',
    'incoming': 'abc/1/1',
    'write': true,
    'events': [
      {'day': dayKey(date), 'title': 'Consulta', 'time': '09:30'},
    ],
  };
  testWidgets(
    'Unlock restores calendar and collapsed settings in Nós without reconnecting',
    (tester) async {
      screen(tester, const Size(360, 800));
      final vault = TestVault()
        ..raw = (CoupleData()..start = '2020-01-01').encode();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'capabilities') return capability(true);
        if (call.method == 'connection') return status();
        return null;
      });
      final calls = <String>[];
      messenger.setMockMethodCallHandler(AgendaController.channel, (
        call,
      ) async {
        calls.add(call.method);
        return saved;
      });
      await tester.pumpWidget(
        MiauCouple(
          vault: vault,
          clock: () => date,
          lan: TestLan(),
          shared: const SharedLink(channel: channel),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> reopen() async {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pumpAndSettle();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
      }

      await tap(tester, find.bySemanticsLabel('Calendário'));
      await reopen();
      await revealOnPage(tester, find.text('Consulta'));
      expect(find.text('Agenda Google'), findsNothing);
      await tap(tester, find.bySemanticsLabel('Nós'));
      await reopen();
      await revealOnPage(tester, find.text('Agenda Google'));
      expect(find.text('Conectada'), findsOneWidget);
      expect(find.text('Pessoal'), findsNothing);
      await tap(tester, find.text('Agenda Google'));
      expect(find.text('Pessoal'), findsOneWidget);
      expect(find.text('Conectar Agenda Google'), findsNothing);
      expect(calls, ['month', 'month', 'month']);
    },
  );

  test(
    'Provider failure retains selection and recovers without selecting again',
    () async {
      var offline = false;
      messenger.setMockMethodCallHandler(AgendaController.channel, (
        call,
      ) async {
        if (call.method == 'allow') return true;
        if (call.method == 'sync') return null;
        expect(call.method, 'month');
        if (offline) throw PlatformException(code: 'AGENDA');
        return saved;
      });
      final a = AgendaController(() {}, fail);
      addTearDown(a.dispose);
      await a.load(date);
      offline = true;
      await a.load(date, force: true);
      expect(a.failed, isTrue);
      expect(a.name, 'Pessoal');
      expect(a.write, isFalse);
      expect(a.events, isEmpty);
      offline = false;
      await a.retry(date);
      expect(a.failed, isFalse);
      expect(a.id, 2);
      expect(a.scope, 'abc/1/1');
      expect(a.incoming, 'abc/1/1');
      expect(a.write, isTrue);
    },
  );
}
