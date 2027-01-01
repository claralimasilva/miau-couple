// Keep the three-field encrypted calendar protocol. The first line is
// versioned and parsed strictly. Plain legacy notes remain plain text.
class EventSchedule {
  EventSchedule({
    this.start = '',
    this.end = '',
    this.place = '',
    this.repeat = 'NONE',
    this.google = false,
    this.notes = '',
    Set<int>? alerts,
  }) : alerts = alerts ?? {};
  String start, end, place, repeat, notes;
  bool google;
  final Set<int> alerts;
  static const frequencies = {
    'NONE': 'Não se repete',
    'DAILY': 'Diariamente',
    'WEEKLY': 'Semanalmente',
    'MONTHLY': 'Mensalmente',
    'YEARLY': 'Anualmente',
  };
  static const reminders = {
    5: '5 min',
    10: '10 min',
    15: '15 min',
    30: '30 min',
    60: '1 hora',
    120: '2 horas',
    1440: '1 dia',
    2880: '2 dias',
  };
  static final time = RegExp(r'^([01]\d|2[0-3]):[0-5]\d$');
  bool get valid => start.isEmpty
      ? end.isEmpty
      : time.hasMatch(start) && time.hasMatch(end) && start.compareTo(end) < 0;
  String encode(String text) =>
      'Duo/1|${google ? "G" : "M"}|$start|$end|$repeat|${alerts.join(",")}|${place.replaceAll(RegExp(r"[\r\n]"), " ").trim()}\n$text';
  factory EventSchedule.read(String raw) {
    final split = raw.indexOf('\n');
    if (split >= 0) {
      final p = raw.substring(0, split).split('|');
      if (p.length >= 7 &&
          p.first == 'Duo/1' &&
          const ['G', 'M'].contains(p[1]) &&
          frequencies.containsKey(p[4])) {
        final s = EventSchedule(
          google: p[1] == 'G',
          start: p[2],
          end: p[3],
          repeat: p[4],
          place: p.skip(6).join('|'),
          notes: raw.substring(split + 1),
        );
        if (s.valid &&
            (p[5].isEmpty ||
                p[5]
                    .split(',')
                    .every((v) => reminders.containsKey(int.tryParse(v))))) {
          if (p[5].isNotEmpty) s.alerts.addAll(p[5].split(',').map(int.parse));
          return s;
        }
      }
    }
    return EventSchedule(notes: raw);
  }
  String get summary => [
    if (google) 'Agenda Google',
    if (start.isNotEmpty) '$start – $end',
    if (place.isNotEmpty) place,
    if (repeat != 'NONE') frequencies[repeat]!,
    if (alerts.isNotEmpty)
      'Avisos · ${alerts.map((v) => reminders[v]).join(", ")} antes',
    if (notes.isNotEmpty) notes,
  ].join('\n');

  Iterable<String> inMonth(String first, DateTime month) sync* {
    if (repeat == 'NONE') {
      if (first.startsWith(month.toIso8601String().substring(0, 7))) yield first;
      return;
    }
    final origin = DateTime.parse('${first}T00:00:00Z');
    final last = DateTime.utc(month.year, month.month + 1, 0).day;
    for (int i = 1; i <= last; i++) {
      final d = DateTime.utc(month.year, month.month, i);
      if (d.isBefore(origin)) continue;
      if (switch (repeat) {
        'DAILY' => true,
        'WEEKLY' => d.weekday == origin.weekday,
        'MONTHLY' => i == origin.day,
        'YEARLY' => i == origin.day && month.month == origin.month,
        _ => d == origin,
      })
        yield d.toIso8601String().substring(0, 10);
    }
  }
}
