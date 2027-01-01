// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'model.dart';

const _monthlyBodas = <int, String>{
  1: 'Bodas de Beijinho',
  2: 'Bodas de Sorvete',
  3: 'Bodas de Algodão-Doce',
  4: 'Bodas de Pipoca',
  5: 'Bodas de Chocolate',
  6: 'Bodas de Plumas',
  7: 'Bodas de Purpurina',
  8: 'Bodas de Pompom',
  9: 'Bodas de Maternidade',
  10: 'Bodas de Pintinhos',
  11: 'Bodas de Chiclete',
};

const _yearlyBodas = <int, String>{
  1: 'Bodas de Papel',
  2: 'Bodas de Algodão',
  3: 'Bodas de Trigo ou Couro',
  4: 'Bodas de Flores e Frutas',
  5: 'Bodas de Madeira',
  6: 'Bodas de Açúcar ou Perfume',
  7: 'Bodas de Latão ou Lã',
  8: 'Bodas de Papoula ou Barro',
  9: 'Bodas de Cerâmica ou Vime',
  10: 'Bodas de Estanho ou Zinco',
  11: 'Bodas de Aço',
  12: 'Bodas de Seda',
  13: 'Bodas de Linho ou Renda',
  14: 'Bodas de Marfim',
  15: 'Bodas de Cristal',
  20: 'Bodas de Porcelana',
  25: 'Bodas de Prata',
  30: 'Bodas de Pérola',
  35: 'Bodas de Coral',
  40: 'Bodas de Rubi',
  45: 'Bodas de Safira',
  50: 'Bodas de Ouro',
  55: 'Bodas de Esmeralda',
  60: 'Bodas de Diamante',
  65: 'Bodas de Platina',
  70: 'Bodas de Vinho',
  75: 'Bodas de Brilhante',
  80: 'Bodas de Carvalho',
};

String? bodasName(int months) {
  if (months <= 0) return null;
  if (months < 12) return _monthlyBodas[months];
  if (months % 12 != 0) return null;
  return _yearlyBodas[months ~/ 12];
}

List<({String label, String? bodas})> milestoneDetails(
  DateTime day,
  String? start,
  String? wedding,
  RelationshipMode mode,
) {
  final items = <({String label, String? bodas})>[];
  void check(String? raw, String label) {
    if (raw == null) return;
    final from = DateTime.parse(raw);
    final months = (day.year - from.year) * 12 + day.month - from.month;
    if (months <= 0 || months >= 12 && months % 12 != 0) return;
    final last = DateUtils.getDaysInMonth(day.year, day.month);
    if (day.day != (from.day > last ? last : from.day)) return;
    final years = months ~/ 12;
    items.add((
      label:
          '${years == 0
              ? months == 1
                    ? "1 mês"
                    : "$months meses"
              : years == 1
              ? "1 ano"
              : "$years anos"} $label',
      bodas: bodasName(months),
    ));
  }

  check(start, mode == RelationshipMode.dating ? 'de namoro' : 'juntos');
  if (mode == RelationshipMode.marriage) check(wedding, 'de casamento');
  return items;
}

List<String> milestones(
  DateTime day,
  String? start,
  String? wedding,
  RelationshipMode mode,
) => [for (final item in milestoneDetails(day, start, wedding, mode)) item.label];

class AgendaController {
  static const channel = MethodChannel('br.com.miauapps.miau_couple/agenda');
  AgendaController(this.repaint, this.notify,{this.visible, DateTime Function()? clock})
      : _clock = clock ?? DateTime.now {
    channel.setMethodCallHandler((call) async {
      if(call.method!='changed'||disposed)return;
      if(!busy)await sync();
      if(disposed||key==null)return;
      loaded=null;
      if(!busy&&visible?.call()!=false)await load(DateTime.parse(key!),force:true);
    });
  }
  final bool Function()? visible;
  final DateTime Function() _clock;
  int? id;
  String? scope,incoming;
  Future<void> shareGoogle(bool enabled,String grant,DateTime month)=>action(()async{
    await channel.invokeMethod<void>('incoming',{'id':id,'scope':grant,'enabled':enabled});
    if(disposed)return;
    syncFailed=false;
    await load(DateTime.parse(key??dayKey(month)),force:true);
  });

  Iterable<Map> upcoming(String selected,String today,Set<(String,String)> known) =>
    events.where((row){
      final day=row['day'] as String;
      return (day==selected||day.compareTo(today)>=0)&&
        !known.contains((day,row['title'] as String));
    });
  bool syncFailed=false;
  Future<void> sync()async{
    if(disposed)return;
    try{
      await channel.invokeMethod<void>('sync',<String,Object>{});
      if(!disposed&&syncFailed){syncFailed=false;repaint();}
    }on MissingPluginException{
      return;
    }on PlatformException{
      if(!disposed&&!syncFailed){syncFailed=true;repaint();}
    }
  }
  Future<void> mirror(bool enabled,String grant,DateTime month)=>action(()async{
    await channel.invokeMethod<void>('mirror',{'id':id,'scope':grant,'enabled':enabled});
    if(disposed)return;
    syncFailed=false;
    await load(DateTime.parse(key??dayKey(month)),force:true);
  });
  final VoidCallback repaint;
  final ValueChanged<String> notify;
  int serial = 0;
  bool disposed = false, busy = false, write = false, failed = false;
  String? name, key;
  DateTime? loaded;
  List<Map> events = [];
  void dispose() {
    channel.setMethodCallHandler(null);
    disposed = true;
    serial++;
    events = [];
  }

  Future<void> load(DateTime month, {bool force = false}) async {
    final day = dayKey(DateTime(month.year, month.month));
    if (!force &&
        key == day &&
        loaded != null &&
        _clock().difference(loaded!).inSeconds < 60)
      return;
    final token = ++serial;
    if (key != day) {
      events = [];
      loaded = null;
    }
    key = day;
    try {
      final map = await channel.invokeMethod<Map>('month', {'day': day});
      if (disposed || token != serial) return;
      id=map?['id'];
      scope=map?['scope'];
      incoming=map?['incoming'];
      name = map?['name'];
      write = map?['write'] == true;
      events = (map?['events'] as List? ?? []).cast<Map>();
      loaded = _clock();
      failed = false;
    } on MissingPluginException {
      return;
    } catch (_) {
      if (disposed || token != serial) return;
      events = [];
      // A temporary provider error does not revoke the saved connection.
      write = false;
      failed = true;
      loaded = null;
    }
    repaint();
  }

  Future<void> action(Future<void> Function() task) async {
    if (busy || disposed) return;
    busy = true;
    repaint();
    try {
      await task();
    } catch (_) {
      if (!disposed)
        notify('Confira as permissões de agenda nos ajustes do Android.');
    } finally {
      busy = false;
      if (!disposed) repaint();
    }
  }

  Future<void> retry(DateTime month) => action(() async {
    if (await channel.invokeMethod<bool>('allow') != true || disposed) return;
    await load(month, force: true);
    if (!disposed && !failed && id != null) await sync();
  });

  Future<void> connect(BuildContext context, DateTime month) =>
      action(() async {
        if (await channel.invokeMethod<bool>('allow') != true) {
          if (!disposed)
            notify('Permita o acesso à agenda nos ajustes do Android.');
          return;
        }
        if (disposed) return;
        final options = await channel.invokeListMethod<Map>('list') ?? [];
        if (!context.mounted || disposed) return;
        if (options.isEmpty) {
          notify('Nenhuma agenda Google sincronizada e visível neste celular.');
          return;
        }
        final id = await showDialog<int>(
          context: context,
          builder: (ctx) => SimpleDialog(
            title: const Text('Escolha a agenda Google'),
            children: [
              for (final row in options)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, row['id']),
                  child: Text(row['name']),
                ),
            ],
          ),
        );
        if (id == null || disposed) return;
        await channel.invokeMethod('select', {'id': id});
        if (!disposed)
          await load(DateTime.parse(key ?? dayKey(month)), force: true);
      });
  Future<void> disconnect() => action(() async {
    await channel.invokeMethod('disconnect');
    id=null;scope=null;incoming=null;syncFailed=false;
    serial++;
    events = [];
    name = null;
    write = false;
    failed = false;
    loaded = _clock();
  });
  Future<void> saveToGoogle(CalendarEvent event, DateTime month) =>
      action(() async {
        final ok = await channel.invokeMethod<bool>('save', {
          'title': event.title,
          'note': event.note,
          'day': event.day,
        });
        if (disposed) return;
        notify(
          ok == true
              ? 'Evento salvo na agenda.'
              : 'Já existe um evento com esse título e data.',
        );
        await load(DateTime.parse(key ?? dayKey(month)), force: true);
      });
}
