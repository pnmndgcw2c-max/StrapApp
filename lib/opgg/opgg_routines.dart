// Paket 17 (Jonas, 04.12.): the Routinen tab, yellow. Things that repeat
// (daily, on weekdays, X times a week, every N days, monthly), for many
// kinds: Aufgabe, Training, Fokus, Messwert, Mahlzeit, Wind-down, Erinnerung.
//
// There is no "erledigt" column: the state comes from the other tables, the
// last entry of each kind (Jonas, 04.12.) — tasks by name and "Erledigt am",
// Trainings, Sessions, Körperwerte, Mahlzeiten; Wind-down and Erinnerung
// from "Routinen-Log". Ticking a routine off enters it in the right tab.
// A routine with a time makes the band buzz then, while it is still open —
// only while the app is connected to the band.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart' show CupertinoDatePicker, CupertinoDatePickerMode, CupertinoTheme, CupertinoThemeData, CupertinoTextThemeData;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/app_state.dart';
import '../state/prefs.dart';
import 'opgg_body.dart' show BodyStore, BodyMetric;
import 'opgg_charts.dart';
import 'opgg_fitness.dart' show FitStore;
import 'opgg_food.dart' show allMeals, openMealSheet;
import 'opgg_style.dart';
import 'opgg_sync.dart';
import 'opgg_toast.dart';

// ── model ────────────────────────────────────────────────────────────────────

/// Kind → tab it belongs to (colour, where ticking leads).
const kKindTab = {
  'Aufgabe': 'tasks',
  'Training': 'fitness',
  'Fokus': 'focus',
  'Messwert': 'body',
  'Mahlzeit': 'nutrition',
  'Wind-down': 'sleep',
  'Erinnerung': 'routines',
};

Color kindColor(String k) => O.accentOf(kKindTab[k] ?? 'routines');

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);
String _key(DateTime d) => '${d.year}-${pad2(d.month)}-${pad2(d.day)}';
DateTime _monday(DateTime d) => _day(d).subtract(Duration(days: d.weekday - 1));

class Routine {
  final String lid; // local id ('l…') or 'p' + Notion id
  final String? pid; // Notion page
  final String name, kind, rhythm;
  final int count;
  final Set<int> days; // 1 = Mo … 7 = So
  final String? time; // "07:30"
  final bool active;
  final String? ref; // Bezug
  final DateTime? start;
  final String? energy, effort, area; // Paket 18c: for the task of kind "Aufgabe"
  final bool waiting;
  const Routine(
      {required this.lid,
      this.pid,
      required this.name,
      required this.kind,
      required this.rhythm,
      this.count = 1,
      this.days = const {},
      this.time,
      this.active = true,
      this.ref,
      this.start,
      this.energy,
      this.effort,
      this.area,
      this.waiting = false});

  /// The routine's id for "Routinen-Log": its page, or its local id.
  String get rid => pid ?? lid;

  Map<String, Object?> fields({bool? active}) => {
        'name': name,
        'kind': kind,
        'rhythm': rhythm,
        'count': count,
        'days': [for (final d in days.toList()..sort()) kWd[d - 1]],
        'time': time ?? '',
        'active': active ?? this.active,
        'ref': ref ?? '',
        'start': start?.millisecondsSinceEpoch,
        'energy': energy,
        'effort': effort,
        'area': area,
      };

  static Routine ofFields(String lid, String? pid, Map f, {bool waiting = false}) {
    final s = (f['start'] as num?)?.toInt();
    String? nz(Object? v) => v == null || '$v'.trim().isEmpty ? null : '$v'.trim();
    return Routine(
      lid: lid,
      pid: pid,
      name: nz(f['name']) ?? 'Routine',
      kind: kRoutKinds.contains(f['kind']) ? '${f['kind']}' : 'Erinnerung',
      rhythm: kRhythms.contains(f['rhythm']) ? '${f['rhythm']}' : 'täglich',
      count: math.max(1, (f['count'] as num?)?.round() ?? 1),
      days: {for (final d in (f['days'] as List? ?? const [])) if (kWd.contains('$d')) kWd.indexOf('$d') + 1},
      time: _time(nz(f['time'])),
      active: f['active'] != false,
      ref: nz(f['ref']),
      start: s == null ? null : DateTime.fromMillisecondsSinceEpoch(s),
      energy: kEnergies.contains(f['energy']) ? '${f['energy']}' : null,
      effort: kEfforts.contains(f['effort']) ? '${f['effort']}' : null,
      area: kAreas.contains(f['area']) ? '${f['area']}' : null,
      waiting: waiting,
    );
  }

  /// "7:30", "07.30", "7" → "07:30"; anything else → null.
  static String? _time(String? t) {
    if (t == null) return null;
    final m = RegExp(r'^(\d{1,2})(?:[:.](\d{2}))?$').firstMatch(t.trim());
    if (m == null) return null;
    final h = int.parse(m[1]!), mi = int.parse(m[2] ?? '0');
    if (h > 23 || mi > 59) return null;
    return '${pad2(h)}:${pad2(mi)}';
  }

  String get rhythmText => switch (rhythm) {
        'Wochentage' => days.isEmpty ? 'Wochentage' : [for (final d in days.toList()..sort()) kWd[d - 1]].join(' '),
        'pro Woche' => '$count× pro Woche',
        'alle N Tage' => count == 1 ? 'täglich' : 'alle $count Tage',
        'monatlich' => '$count× im Monat',
        _ => 'täglich',
      };
}

/// All routines: Notion "Routinen" with the changes still waiting, plus new
/// ones still waiting; deleted ones (waiting) left out.
List<Routine> allRoutines() {
  final n = NotionStore.instance;
  String bare(String s) => s.replaceAll('-', '');
  final gone = <String>{
    for (final o in n.pendingOps('routine_del')) ...[
      if (o['pid'] != null) bare('${o['pid']}'),
      '${o['lid']}',
    ]
  };
  final ops = [...n.pendingOps('routine')];
  final out = <Routine>[];
  for (final r in n.mRout.rows) {
    final pid = r.id;
    if (gone.contains(bare(pid))) continue;
    final op = ops.where((o) => o['pid'] != null && bare('${o['pid']}') == bare(pid)).lastOrNull ??
        ops.where((o) {
          final p = n.pageOf('routine', '${o['lid']}');
          return p != null && bare(p) == bare(pid);
        }).lastOrNull;
    if (op != null) {
      out.add(Routine.ofFields('${op['lid']}', pid, (op['f'] as Map?) ?? const {}, waiting: true));
      continue;
    }
    out.add(Routine.ofFields('p${bare(pid)}', pid, {
      'name': r.s('Name'),
      'kind': r.s('Art'),
      'rhythm': r.s('Rhythmus'),
      'count': r.n('Anzahl'),
      'days': r.p['Wochentage'] is List ? r.p['Wochentage'] : const [],
      'time': r.s('Uhrzeit'),
      'active': r.p['Aktiv'] != false,
      'ref': r.s('Bezug'),
      'start': r.start('Start')?.millisecondsSinceEpoch,
      'energy': r.s('Energie'),
      'effort': r.s('Aufwand'),
      'area': r.s('Bereich'),
    }));
  }
  for (final o in ops) {
    final lid = '${o['lid']}';
    if (o['pid'] != null || gone.contains(lid) || n.pageOf('routine', lid) != null) continue;
    out.add(Routine.ofFields(lid, null, (o['f'] as Map?) ?? const {}, waiting: true));
  }
  return out;
}

/// A tick from "Routinen-Log" (or one still waiting).
typedef LogTick = ({String? pid, String? uid, Map<String, dynamic>? op, DateTime at});

List<LogTick> _logOf(Routine r) {
  final n = NotionStore.instance;
  String bare(String s) => s.replaceAll('-', '');
  final ids = {bare(r.rid), r.lid, if (r.pid != null) bare(r.pid!)};
  final gone = {for (final o in n.pendingOps('rlog_del')) bare('${o['pid']}')};
  return [
    for (final x in n.mRlog.rows)
      if (!gone.contains(bare(x.id)) && x.rel('Routine').any((id) => ids.contains(bare(id))))
        if (x.start('Datum') case final at?) (pid: x.id, uid: null, op: null, at: at),
    for (final o in n.pendingOps('rlog'))
      if (ids.contains(bare('${o['rid']}')) || ids.contains('${o['rid']}'))
        (pid: null, uid: '${o['uid']}', op: o, at: DateTime.fromMillisecondsSinceEpoch((o['t'] as num).toInt())),
  ];
}

bool _hit(String text, Routine r) {
  final t = text.toLowerCase();
  return t.contains(r.name.toLowerCase()) || (r.ref != null && t.contains(r.ref!.toLowerCase()));
}

BodyMetric? _metricOf(Routine r) {
  final want = (r.ref ?? r.name).toLowerCase();
  return BodyStore.instance.metrics.where((m) => m.name.toLowerCase() == want).firstOrNull;
}

/// When [r] was done, from the tables of its kind and "Routinen-Log".
List<DateTime> doneTimes(Routine r) {
  final n = NotionStore.instance;
  final out = <DateTime>[for (final t in _logOf(r)) t.at];
  switch (r.kind) {
    case 'Aufgabe':
      for (final t in n.done) {
        if (t.doneAt != null && _hit(t.name, r)) out.add(t.doneAt!);
      }
    case 'Training':
      for (final x in n.mTrain.rows) {
        final e = x.s('Einheit') ?? x.s('Name') ?? '';
        if (r.ref != null && !e.toLowerCase().contains(r.ref!.toLowerCase())) continue;
        if (x.start('Zeit') case final at?) out.add(at);
      }
    case 'Fokus':
      for (final x in n.mSessions.rows) {
        if (r.ref != null && !(x.s('Name') ?? '').toLowerCase().contains(r.ref!.toLowerCase())) continue;
        if (x.start('Zeit') case final at?) out.add(at);
      }
    case 'Messwert':
      final m = _metricOf(r);
      if (m != null) {
        for (final e in BodyStore.instance.entries[m.id] ?? const []) {
          out.add(e.at);
        }
      }
    case 'Mahlzeit':
      for (final m in allMeals()) {
        if (r.ref == null || (m.kind ?? '').toLowerCase() == r.ref!.toLowerCase()) out.add(m.at);
      }
  }
  return out;
}

/// Today's state of a routine.
class RState {
  final bool due; // in "Heute dran" (open in its period or done today)
  final bool doneToday;
  final int got, target; // this week (month for "monatlich")
  final String note; // "wieder fällig bis Fr 6.12." etc.
  final Set<String> doneDays; // day keys
  const RState(this.due, this.doneToday, this.got, this.target, this.note, this.doneDays);
  bool get open => due && !doneToday;
}

RState stateOf(Routine r, {DateTime? now}) {
  final t = _day(now ?? DateTime.now());
  final dd = {for (final d in doneTimes(r)) _key(d)};
  final doneToday = dd.contains(_key(t));
  final started = r.start == null || !_day(r.start!).isAfter(t);
  final mon = _monday(t);
  final week = [for (var i = 0; i < 7; i++) mon.add(Duration(days: i))];
  final inWeek = week.where((d) => dd.contains(_key(d))).length;
  if (!r.active || !started) {
    return RState(false, doneToday, inWeek, 0, r.active ? 'ab ${wdDm(r.start!)}' : 'pausiert', dd);
  }
  switch (r.rhythm) {
    case 'Wochentage':
      final due = r.days.contains(t.weekday);
      final got = week.where((d) => r.days.contains(d.weekday) && dd.contains(_key(d))).length;
      final next = [for (var i = 1; i <= 7; i++) t.add(Duration(days: i))].where((d) => r.days.contains(d.weekday)).firstOrNull;
      return RState(due, doneToday, got, r.days.length, due || next == null ? '' : 'nächstes Mal ${wdDm(next)}', dd);
    case 'pro Woche':
      final left = r.count - inWeek;
      return RState(left > 0 || doneToday, doneToday, inWeek, r.count,
          left > 0 ? 'noch $left× bis So' : 'Woche geschafft', dd);
    case 'alle N Tage':
      // Jonas 04.12.: done on the 4th, every 3 days → due again from the 5th,
      // at the latest on the 7th.
      final before = [
        for (final k in dd)
          if (DateTime.parse(k).isBefore(t)) DateTime.parse(k)
      ]..sort();
      final last = before.lastOrNull;
      final by = last?.add(Duration(days: r.count));
      final due = by == null || !by.isAfter(t);
      final target = (7 / r.count).ceil();
      return RState(due || doneToday, doneToday, inWeek, target,
          doneToday ? 'wieder bis ${wdDm(t.add(Duration(days: r.count)))}' : due ? (last == null ? '' : 'seit ${wdDm(by!)} fällig') : 'wieder bis ${wdDm(by)}',
          dd);
    case 'monatlich':
      final m = dd.where((k) {
        final d = DateTime.parse(k);
        return d.year == t.year && d.month == t.month;
      }).length;
      final left = r.count - m;
      return RState(left > 0 || doneToday, doneToday, m, r.count, left > 0 ? 'noch $left× im Monat' : 'Monat geschafft', dd);
    default: // täglich
      return RState(true, doneToday, inWeek, 7, '', dd);
  }
}

/// How often [r] was due and done in [days] (Verlauf).
({int due, int done}) scoreOf(Routine r, List<DateTime> days, Set<String> dd) {
  final ds = [for (final d in days) if (r.start == null || !d.isBefore(_day(r.start!))) d];
  if (ds.isEmpty) return (due: 0, done: 0);
  final hits = ds.where((d) => dd.contains(_key(d))).length;
  int part(double per) => math.max(1, (per * ds.length).round());
  switch (r.rhythm) {
    case 'Wochentage':
      final due = ds.where((d) => r.days.contains(d.weekday)).toList();
      return (due: due.length, done: due.where((d) => dd.contains(_key(d))).length);
    case 'pro Woche':
      final due = part(r.count / 7);
      return (due: due, done: math.min(hits, due));
    case 'alle N Tage':
      final due = (ds.length / r.count).ceil();
      return (due: due, done: math.min(hits, due));
    case 'monatlich':
      final due = part(r.count / 30);
      return (due: due, done: math.min(hits, due));
    default:
      return (due: ds.length, done: hits);
  }
}

// ── store: tasks made when due, band buzz ────────────────────────────────────

class RoutineStore {
  RoutineStore._();
  static final RoutineStore instance = RoutineStore._();

  static const _kMade = 'opgg_p17_tasks_made', _kBuzzed = 'opgg_p17_buzzed';

  Future<void> Function()? buzz;
  bool Function()? connected;
  Timer? _timer;
  int _seenOk = 0;
  bool _busy = false;

  void start() {
    if (_timer != null) return;
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => _tick());
    NotionStore.instance.addListener(_afterSync);
  }

  Map<String, String> _map(String k) {
    try {
      final j = jsonDecode(Prefs.getString(k, '{}'));
      return {if (j is Map) for (final e in j.entries) '${e.key}': '${e.value}'};
    } catch (_) {
      return {};
    }
  }

  /// After each finished sync (fresh task list): a routine of kind
  /// "Aufgabe" that is open today and has no open task with its name gets
  /// one in Notion — at most one per routine and day (Annahme Paket 17).
  void _afterSync() {
    final n = NotionStore.instance;
    if (_busy || n.syncing || !n.configured || n.offline || n.lastOk <= _seenOk) return;
    _seenOk = n.lastOk;
    unawaited(_autoTasks());
  }

  Future<void> _autoTasks() async {
    _busy = true;
    try {
      final n = NotionStore.instance;
      final today = _key(DateTime.now());
      final made = _map(_kMade);
      for (final r in allRoutines()) {
        if (r.kind != 'Aufgabe' || r.waiting || made[r.lid] == today) continue;
        if (!stateOf(r).open) continue;
        if (n.tasks.any((t) => _hit(t.name, r))) continue;
        made[r.lid] = today;
        Prefs.setString(_kMade, jsonEncode(made));
        final res = await n.createTask(
            name: r.name, energy: r.energy, effort: r.effort, area: r.area, due: DateTime.now());
        if (res.id != null) n.addLog('Notion', true, 'Routine „${r.name}“: Aufgabe angelegt');
      }
    } catch (_) {
    } finally {
      _busy = false;
    }
  }

  /// Every minute: an open routine whose time has come (within half an hour)
  /// buzzes the band once that day, if the band is connected.
  void _tick() {
    if (buzz == null || !(connected?.call() ?? false)) return;
    final now = DateTime.now();
    final today = _key(now);
    final done = _map(_kBuzzed)..removeWhere((k, v) => v != today);
    var go = false;
    for (final r in allRoutines()) {
      final t = r.time;
      if (t == null || done.containsKey(r.lid)) continue;
      final at = DateTime(now.year, now.month, now.day, int.parse(t.substring(0, 2)), int.parse(t.substring(3)));
      final late = now.difference(at);
      if (late.isNegative || late > const Duration(minutes: 30)) continue;
      if (!stateOf(r, now: now).open) continue;
      done[r.lid] = today;
      go = true;
    }
    if (!go) return;
    Prefs.setString(_kBuzzed, jsonEncode(done));
    unawaited(buzz!());
  }

  /// Open routines of today (to-do dot of the tab).
  List<Routine> openToday() => [for (final r in allRoutines()) if (stateOf(r).open) r];
}

// ── Heute ────────────────────────────────────────────────────────────────────

class RoutinesToday extends StatelessWidget {
  /// Opens another tab by its id (Training → Fitness etc.).
  final void Function(String tab) onOpen;
  const RoutinesToday({super.key, required this.onOpen});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([NotionStore.instance, BodyStore.instance]),
        builder: (context, _) {
          final n = NotionStore.instance;
          final rs = allRoutines()..sort((a, b) => (a.time ?? '99').compareTo(b.time ?? '99'));
          final st = {for (final r in rs) r.lid: stateOf(r)};
          final due = [for (final r in rs) if (st[r.lid]!.due) r];
          final doneN = due.where((r) => st[r.lid]!.doneToday).length;
          final active = [for (final r in rs) if (r.active) r];
          final paused = [for (final r in rs) if (!r.active) r];
          final mon = _monday(DateTime.now());
          return ListView(
            padding: pagePad(context),
            children: [
              if (!n.configured) ...[
                _note('Routinen stehen in Notion. Verbinde Notion in den Einstellungen, '
                    'dann legt Phylax die Tabellen „Routinen“ und „Routinen-Log“ an.'),
                const SizedBox(height: 12),
              ],
              _Card(
                title: 'Heute dran',
                hint: due.isEmpty ? null : '$doneN/${due.length}',
                children: [
                  if (rs.isEmpty)
                    const _Empty('Noch keine Routinen. Lege mit „+ Routine“ die erste an.')
                  else if (due.isEmpty)
                    const _Empty('Heute ist nichts dran.'),
                  for (final r in due)
                    _TodayRow(r, st[r.lid]!,
                        onTick: () => _tick(context, r, st[r.lid]!), onTap: () => openRoutineSheet(context, r)),
                ],
              ),
              if (active.isNotEmpty) ...[
                const SizedBox(height: 12),
                _Card(
                  title: 'Diese Woche',
                  hint: '${wdDm(mon).substring(3)} – ${wdDm(mon.add(const Duration(days: 6))).substring(3)}',
                  children: [
                    for (final r in active)
                      _WeekRow(r, st[r.lid]!, mon, onTap: () => openRoutineSheet(context, r)),
                  ],
                ),
              ],
              if (paused.isNotEmpty) ...[
                const SizedBox(height: 12),
                _Card(title: 'Pausiert', children: [
                  for (final r in paused)
                    Press(
                      onTap: () => openRoutineSheet(context, r),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(children: [
                          Expanded(child: Text(r.name, style: TextStyle(fontSize: 15, color: O.muted))),
                          Text(r.rhythmText, style: O.small),
                        ]),
                      ),
                    ),
                ]),
              ],
              const SizedBox(height: 14),
              OButton('+ Routine', height: 50, onTap: n.configured ? () => openRoutineSheet(context, null) : null),
            ],
          );
        },
      );

  /// Ticking off enters it where it belongs (Jonas, 04.12.).
  Future<void> _tick(BuildContext context, Routine r, RState s) async {
    final n = NotionStore.instance;
    if (s.doneToday) {
      // Only a tick of the Routinen-Log can be taken back here.
      final t = DateTime.now();
      final log = _logOf(r).where((x) => _key(x.at) == _key(t)).toList();
      if (log.isEmpty) {
        OToast.instance.show('Erledigt im Tab ${_tabName(r)} – dort zurücknehmen');
        return;
      }
      for (final x in log) {
        if (x.pid != null) {
          final h = n.queueRlogDelete(x.pid!);
          OToast.instance.show('„${r.name}“ wieder offen', undo: () => n.undoHeld([h]));
        } else if (x.uid != null) {
          final op = x.op;
          n.takeBack(x.uid);
          OToast.instance.show('„${r.name}“ wieder offen',
              undo: op == null ? null : () => n.takeBack('-', restore: op));
        }
      }
      return;
    }
    switch (r.kind) {
      case 'Aufgabe':
        final t = n.tasks.where((t) => _hit(t.name, r)).firstOrNull;
        if (t == null) return _log(r);
        final snap = n.snapshot();
        final uid = n.completeTask(t);
        OToast.instance.show('„${t.name}“ erledigt · in Notion', undo: () => n.undo(uid, snap));
      case 'Training':
        onOpen('fitness');
        OToast.instance.show('Gezählt wird das Training, sobald es beendet ist');
      case 'Fokus':
        onOpen('focus');
        OToast.instance.show('Gezählt wird die Session, sobald sie beendet ist');
      case 'Messwert':
        final m = _metricOf(r);
        if (m == null) {
          onOpen('body');
          OToast.instance.show('Messwert „${r.ref ?? r.name}“ gibt es in Körper nicht');
          return;
        }
        final v = await _askValue(context, m);
        if (v == null || !context.mounted) return;
        final undo = BodyStore.instance.saveTo(context.read<AppState>(), m, v);
        OToast.instance.show('${m.name} ${de(v, m.dec)} ${m.unit} eingetragen', undo: undo);
      case 'Mahlzeit':
        await openMealSheet(context, kind: kMealKinds.contains(r.ref) ? r.ref : null);
      default:
        _log(r);
    }
  }

  static void _log(Routine r) {
    final n = NotionStore.instance;
    final now = DateTime.now();
    final h = n.queueRlog('l${now.microsecondsSinceEpoch}', r.rid, '${r.name} · ${now.day}.${now.month}.', now);
    OToast.instance.show('„${r.name}“ erledigt · an Notion', undo: () => n.undoHeld([h]));
  }

  static String _tabName(Routine r) => switch (kKindTab[r.kind]) {
        'tasks' => 'Aufgaben',
        'fitness' => 'Fitness',
        'focus' => 'Fokus',
        'body' => 'Körper',
        'nutrition' => 'Ernährung',
        _ => 'Routinen',
      };

  static Future<double?> _askValue(BuildContext context, BodyMetric m) {
    final c = TextEditingController(text: BodyStore.instance.lastOf(m.id) == null
        ? ''
        : de(BodyStore.instance.lastOf(m.id)!.v, m.dec));
    return showModalBottomSheet<double>(
      context: context,
      isScrollControlled: true,
      backgroundColor: O.tile,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (s) => Padding(
        padding: EdgeInsets.fromLTRB(16, 18, 16, 16 + MediaQuery.of(s).viewInsets.bottom),
        child: SafeArea(
          top: false,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('${m.name} eintragen', style: O.body, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            TextField(
              controller: c,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              style: TextStyle(color: O.ink, fontSize: 20, letterSpacing: -0.3, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback),
              cursorColor: O.ink,
              decoration: InputDecoration(
                suffixText: m.unit,
                filled: true,
                fillColor: O.well,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
              ),
            ),
            const SizedBox(height: 14),
            OButton('Eintragen',
                height: 50,
                accent: O.accentOf('body'),
                onTap: () => Navigator.of(s).pop(double.tryParse(c.text.trim().replaceAll(',', '.')))),
          ]),
        ),
      ),
    );
  }
}

Widget _note(String t) => Container(
      padding: const EdgeInsets.all(14),
      decoration: tileDeco(),
      child: Text(t, style: O.small),
    );

class _Empty extends StatelessWidget {
  final String text;
  const _Empty(this.text);
  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.symmetric(vertical: 10), child: Text(text, style: O.small));
}

class _Card extends StatelessWidget {
  final String title;
  final String? hint;
  final List<Widget> children;
  const _Card({required this.title, this.hint, required this.children});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        decoration: wellDeco(),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            ChartTitle(title),
            const Spacer(),
            if (hint != null) Text(hint!, style: TextStyle(fontSize: 12, color: O.ink2)),
          ]),
          const SizedBox(height: 4),
          ...children,
        ]),
      );
}

class _TodayRow extends StatelessWidget {
  final Routine r;
  final RState s;
  final VoidCallback onTick, onTap;
  const _TodayRow(this.r, this.s, {required this.onTick, required this.onTap});
  @override
  Widget build(BuildContext context) {
    final a = O.tone(TabAccent.of(context));
    final sub = [
      r.kind,
      r.rhythmText,
      ?r.time,
      if (s.note.isNotEmpty) s.note,
      if (r.waiting) 'wartet auf Sync',
    ].join(' · ');
    return Press(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTick,
            child: Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: s.doneToday ? a : null,
                  border: s.doneToday ? null : Border.all(color: O.gray2, width: 2),
                ),
                child: s.doneToday ? Icon(Icons.check, size: 16, color: O.black) : null,
              ),
            ),
          ),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(r.name,
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: s.doneToday ? O.muted : O.ink,
                      decoration: s.doneToday ? TextDecoration.lineThrough : null,
                      decorationColor: O.muted)),
              const SizedBox(height: 2),
              Text.rich(TextSpan(children: [
                TextSpan(text: '● ', style: TextStyle(color: kindColor(r.kind), fontSize: 11)),
                TextSpan(text: sub),
              ]), style: TextStyle(fontSize: 11, color: O.ink3), maxLines: 2),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _WeekRow extends StatelessWidget {
  final Routine r;
  final RState s;
  final DateTime mon;
  final VoidCallback onTap;
  const _WeekRow(this.r, this.s, this.mon, {required this.onTap});
  @override
  Widget build(BuildContext context) {
    final a = O.tone(TabAccent.of(context));
    final today = _day(DateTime.now());
    final met = s.target > 0 && s.got >= s.target;
    return Press(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(r.name, style: O.body),
              const SizedBox(height: 2),
              Text([r.rhythmText, if (s.note.isNotEmpty && !s.due) s.note].join(' · '),
                  style: TextStyle(fontSize: 11, color: O.ink3)),
              const SizedBox(height: 6),
              Row(children: [
                for (var i = 0; i < 7; i++) ...[
                  if (i > 0) const SizedBox(width: 5),
                  Builder(builder: (_) {
                    final d = mon.add(Duration(days: i));
                    final on = s.doneDays.contains(_key(d));
                    return Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: on ? a : O.gray5,
                        border: d == today ? Border.all(color: O.gray2, width: 1.5) : null,
                      ),
                    );
                  }),
                ],
              ]),
            ]),
          ),
          Text(s.target == 0 ? '—' : '${math.min(s.got, s.target)}/${s.target}',
              style: TextStyle(fontSize: 15, color: met ? O.green : O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
        ]),
      ),
    );
  }
}

// ── + Routine / bearbeiten ───────────────────────────────────────────────────

Future<void> openRoutineSheet(BuildContext context, Routine? r) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: O.tile,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (c) => TabAccent(color: O.accentOf('routines'), tab: 'routines', child: _RoutineSheet(r)),
    );

class _RoutineSheet extends StatefulWidget {
  final Routine? r;
  const _RoutineSheet(this.r);
  @override
  State<_RoutineSheet> createState() => _RoutineSheetState();
}

class _RoutineSheetState extends State<_RoutineSheet> {
  late final _name = TextEditingController(text: widget.r?.name ?? '');
  late final _ref = TextEditingController(text: widget.r?.ref ?? '');
  late final _count = TextEditingController(text: '${widget.r?.count ?? 3}');
  late String _kind = widget.r?.kind ?? 'Aufgabe';
  late String _rhythm = widget.r?.rhythm ?? 'pro Woche';
  late Set<int> _days = {...?widget.r?.days};
  late String? _time = widget.r?.time;
  late int _energy = kEnergies.indexOf(widget.r?.energy ?? ''),
      _effort = kEfforts.indexOf(widget.r?.effort ?? ''),
      _area = kAreas.indexOf(widget.r?.area ?? '');
  String? _err;
  // Paket 19: kinds with a pick list instead of typing the "Bezug".
  late String? _pick = widget.r?.ref;
  String? _autoName; // name the last pick filled in (overwritten on the next pick)

  static const _kAny = {
    'Training': 'Jedes Training',
    'Fokus': 'Jede Session',
    'Mahlzeit': 'Jede Mahlzeit',
  };

  bool get _picks => const {'Training', 'Messwert', 'Mahlzeit', 'Fokus'}.contains(_kind);

  /// The choices for [_kind]; a saved choice that's gone stays selectable.
  List<String> _options() {
    final List<String> out = switch (_kind) {
      'Training' => [for (final t in FitStore.instance.templates) t.name],
      'Messwert' => [for (final m in BodyStore.instance.metrics) m.name],
      'Mahlzeit' => [...kMealKinds],
      'Fokus' => _recentFocus(),
      _ => const [],
    };
    final keep = widget.r?.kind == _kind ? widget.r?.ref : null;
    if (keep != null && !out.any((o) => o.toLowerCase() == keep.toLowerCase())) out.add(keep);
    return out;
  }

  static List<String> _recentFocus() {
    final rows = [...NotionStore.instance.mSessions.rows]
      ..sort((a, b) => (b.start('Zeit') ?? DateTime(0)).compareTo(a.start('Zeit') ?? DateTime(0)));
    final out = <String>[];
    for (final x in rows) {
      final s = (x.s('Name') ?? '').trim();
      if (s.isEmpty || out.any((o) => o.toLowerCase() == s.toLowerCase())) continue;
      out.add(s);
      if (out.length == 8) break;
    }
    return out;
  }

  String get _pickLabel => switch (_kind) {
        'Training' => 'EINHEIT',
        'Messwert' => 'MESSWERT',
        'Mahlzeit' => 'MAHLZEIT',
        _ => 'SESSION',
      };

  String get _emptyHint => switch (_kind) {
        'Training' => 'Noch keine Einheiten – anlegen in Fitness.',
        'Messwert' => 'Noch keine Messwerte – anlegen in Körper.',
        _ => 'Noch keine Fokus-Sessions.',
      };

  void _choose(String? v) {
    _pick = v;
    final auto = v ?? _kAny[_kind];
    final cur = _name.text.trim();
    if (auto != null && (cur.isEmpty || cur == _autoName)) {
      _name.text = auto;
      _autoName = auto;
    }
    _err = null;
  }

  void _setKind(String k) {
    if (k == _kind) return;
    final cur = _name.text.trim();
    if (cur.isNotEmpty && cur == _autoName) _name.clear();
    _autoName = null;
    _kind = k;
    _pick = widget.r?.kind == k ? widget.r?.ref : null;
    _err = null;
  }

  @override
  void dispose() {
    _name.dispose();
    _ref.dispose();
    _count.dispose();
    super.dispose();
  }

  String get _refHint => switch (_kind) {
        'Aufgabe' => 'Teil des Aufgaben-Namens (leer = Name)',
        _ => 'Notiz (optional)',
      };

  String? get _countLabel => switch (_rhythm) {
        'pro Woche' => 'MAL PRO WOCHE',
        'alle N Tage' => 'ALLE … TAGE',
        'monatlich' => 'MAL IM MONAT',
        _ => null,
      };

  Widget _label(String t) => Padding(padding: const EdgeInsets.only(top: 12, bottom: 6), child: Text(t, style: O.label));

  Widget _chips(List<String> opts, bool Function(String) on, void Function(String) pick,
          {Color? Function(String)? dot}) =>
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final o in opts)
          Press(
            borderRadius: BorderRadius.circular(16),
            onTap: () => setState(() => pick(o)),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(color: on(o) ? O.sel : O.gray5, borderRadius: BorderRadius.circular(16)),
              child: Text.rich(TextSpan(children: [
                if (dot?.call(o) case final c?) TextSpan(text: '● ', style: TextStyle(color: c, fontSize: 11)),
                TextSpan(text: o),
              ]), style: TextStyle(fontSize: 13, color: on(o) ? O.ink : O.ink2)),
            ),
          ),
      ]);

  InputDecoration _deco(String hint) => InputDecoration(
        isDense: true,
        hintText: hint,
        hintStyle: TextStyle(color: O.ink3, fontSize: 13),
        filled: true,
        fillColor: O.well,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      );

  Routine? _build({bool? active}) {
    if (_kind == 'Messwert' && _pick == null) {
      setState(() => _err = 'Bitte einen Messwert wählen');
      return null;
    }
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _err = 'Bitte einen Namen eingeben');
      return null;
    }
    if (_rhythm == 'Wochentage' && _days.isEmpty) {
      setState(() => _err = 'Bitte mindestens einen Wochentag wählen');
      return null;
    }
    final r = widget.r;
    return Routine(
      lid: r?.lid ?? 'l${DateTime.now().microsecondsSinceEpoch}',
      pid: r?.pid,
      name: name,
      kind: _kind,
      rhythm: _rhythm,
      count: math.max(1, int.tryParse(_count.text.trim()) ?? 1),
      days: _days,
      time: _time,
      active: active ?? r?.active ?? true,
      ref: _picks ? _pick : (_ref.text.trim().isEmpty ? null : _ref.text.trim()),
      start: r?.start ?? _day(DateTime.now()),
      energy: _kind == 'Aufgabe' && _energy >= 0 ? kEnergies[_energy] : null,
      effort: _kind == 'Aufgabe' && _effort >= 0 ? kEfforts[_effort] : null,
      area: _kind == 'Aufgabe' && _area >= 0 ? kAreas[_area] : null,
    );
  }

  void _save({bool? active}) {
    final r = _build(active: active);
    if (r == null) return;
    final n = NotionStore.instance;
    final h = n.queueRoutine(r.lid, r.pid, r.fields());
    Navigator.of(context).pop();
    OToast.instance.show(
        widget.r == null
            ? '„${r.name}“ angelegt · an Notion'
            : active == false
                ? '„${r.name}“ pausiert'
                : active == true
                    ? '„${r.name}“ läuft wieder'
                    : '„${r.name}“ geändert',
        undo: () => n.undoHeld([h]));
  }

  void _delete() {
    final r = widget.r!;
    final n = NotionStore.instance;
    final h = n.queueRoutineDelete(r.lid, r.pid);
    Navigator.of(context).pop();
    OToast.instance.show('„${r.name}“ gelöscht', undo: () => n.undoHeld([h]));
  }

  @override
  Widget build(BuildContext context) {
    final edit = widget.r != null;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 18, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(edit ? 'Routine bearbeiten' : 'Neue Routine', style: O.body, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            // Paket 19: kind first, then what fits it; the name follows the pick.
            _label('ART'),
            _chips(kRoutKinds, (o) => o == _kind, _setKind, dot: kindColor),
            if (_picks) ...[
              _label(_pickLabel),
              Builder(builder: (context) {
                final opts = _options();
                final any = _kAny[_kind];
                return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  _chips([?any, ...opts], (o) => o == any ? _pick == null : _pick?.toLowerCase() == o.toLowerCase(),
                      (o) => _choose(o == any ? null : o)),
                  if (opts.isEmpty && _kind != 'Mahlzeit')
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(_emptyHint, style: TextStyle(fontSize: 12, color: O.ink3)),
                    ),
                ]);
              }),
            ],
            _label('NAME'),
            TextField(
              controller: _name,
              autofocus: !edit && !_picks,
              style: TextStyle(color: O.ink, fontSize: 15),
              cursorColor: O.ink,
              decoration: _deco(_picks ? 'füllt sich aus der Auswahl' : 'z. B. Dehnen'),
            ),
            _label('RHYTHMUS'),
            _chips(const ['täglich', 'Wochentage', 'pro Woche', 'alle N Tage', 'monatlich'], (o) => o == _rhythm,
                (o) => _rhythm = o),
            if (_rhythm == 'Wochentage') ...[
              _label('WOCHENTAGE'),
              _chips(kWd, (o) => _days.contains(kWd.indexOf(o) + 1), (o) {
                final d = kWd.indexOf(o) + 1;
                _days = _days.contains(d) ? ({..._days}..remove(d)) : {..._days, d};
              }),
            ],
            Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              if (_countLabel != null) ...[
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    _label(_countLabel!),
                    TextField(
                      controller: _count,
                      keyboardType: TextInputType.number,
                      style: TextStyle(color: O.ink, fontSize: 15, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback),
                      cursorColor: O.ink,
                      decoration: _deco('3'),
                    ),
                  ]),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _label('UHRZEIT · BAND VIBRIERT'),
                  // Paket 18c: own window with a wheel like Apple's alarm.
                  OButton(_time ?? 'Keine', primary: false, height: 44, onTap: () async {
                    final t = await pickVibrationTime(context, _time);
                    if (t != null) setState(() => _time = t.isEmpty ? null : t);
                  }),
                ]),
              ),
            ]),
            // Paket 18c: the task this routine makes gets these values.
            if (_kind == 'Aufgabe') ...[
              _label('ENERGIE'),
              Seg(labels: const ['–', ...kEnergies], index: _energy + 1, height: 32,
                  onPick: (i) => setState(() => _energy = i - 1)),
              _label('AUFWAND'),
              Seg(labels: const ['–', ...kEfforts], index: _effort + 1, height: 32,
                  onPick: (i) => setState(() => _effort = i - 1)),
              _label('BEREICH'),
              Seg(labels: const ['–', ...kAreas], index: _area + 1, height: 32,
                  onPick: (i) => setState(() => _area = i - 1)),
            ],
            if (!_picks) ...[
              _label(_kind == 'Aufgabe' ? 'BEZUG' : 'NOTIZ'),
              TextField(
                controller: _ref,
                style: TextStyle(color: O.ink, fontSize: 15),
                cursorColor: O.ink,
                decoration: _deco(_refHint),
              ),
            ],
            if (_err != null) ...[
              const SizedBox(height: 10),
              Text(_err!, style: TextStyle(fontSize: 12, color: O.red), textAlign: TextAlign.center),
            ],
            const SizedBox(height: 16),
            OButton(edit ? 'Speichern' : 'Anlegen', height: 50, onTap: _save),
            if (edit) ...[
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  child: OButton(widget.r!.active ? 'Pausieren' : 'Fortsetzen',
                      primary: false, height: 46, onTap: () => _save(active: !widget.r!.active)),
                ),
                const SizedBox(width: 8),
                Expanded(child: OButton('Löschen', primary: false, height: 46, onTap: _delete)),
              ]),
            ],
          ]),
        ),
      ),
    );
  }
}

// ── Verlauf ──────────────────────────────────────────────────────────────────

class RoutinesPeriod extends StatelessWidget {
  final int n;
  const RoutinesPeriod({super.key, required this.n});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([NotionStore.instance, BodyStore.instance]),
        builder: (context, _) {
          final days = lastDays(periodDataDays(n));
          final rs = [for (final r in allRoutines()) if (r.active) r];
          final dd = {for (final r in rs) r.lid: stateOf(r).doneDays};
          final sc = {for (final r in rs) r.lid: scoreOf(r, days, dd[r.lid]!)};
          final due = sc.values.fold<int>(0, (a, s) => a + s.due);
          final done = sc.values.fold<int>(0, (a, s) => a + s.done);
          // Best streak: days on which everything due daily (täglich,
          // Wochentage) was done; days with nothing due don't break it.
          var best = 0, cur = 0;
          final today = _day(DateTime.now());
          for (final d in days) {
            final need = [
              for (final r in rs)
                if ((r.start == null || !d.isBefore(_day(r.start!))) &&
                    (r.rhythm == 'täglich' || (r.rhythm == 'Wochentage' && r.days.contains(d.weekday))))
                  r
            ];
            if (need.isEmpty) continue;
            if (need.every((r) => dd[r.lid]!.contains(_key(d)))) {
              cur++;
              best = math.max(best, cur);
            } else if (d != today) {
              cur = 0;
            }
          }
          final perDay = [
            for (final d in days) rs.where((r) => dd[r.lid]!.contains(_key(d))).length.toDouble(),
          ];
          final a = O.tone(TabAccent.of(context));
          return ListView(
            padding: pagePad(context),
            children: [
              PeriodHead(n, hint: '${wdDm(days.first)} – ${wdDm(days.last)}'),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                decoration: wellDeco(),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const ChartTitle('Geschafft'),
                  const SizedBox(height: 4),
                  Text.rich(
                    TextSpan(children: [
                      TextSpan(text: due == 0 ? '—' : '${(done / due * 100).round()}'),
                      if (due > 0)
                        TextSpan(text: ' % der fälligen', style: TextStyle(fontSize: 13, color: O.ink3)),
                    ]),
                    style: TextStyle(fontSize: 28, letterSpacing: -0.5, fontWeight: FontWeight.w500, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback),
                  ),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: _Stat('erledigt', '$done')),
                    const SizedBox(width: 8),
                    Expanded(child: _Stat('fällig', '$due')),
                    const SizedBox(width: 8),
                    Expanded(child: _Stat('beste Serie', best == 0 ? '—' : '$best ${best == 1 ? 'Tag' : 'Tage'}')),
                  ]),
                ]),
              ),
              const SizedBox(height: 12),
              _Card(title: 'Je Routine', children: [
                if (rs.isEmpty) const _Empty('Noch keine Routinen.'),
                for (final r in rs)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(r.name, style: O.body),
                          Text(r.rhythmText, style: TextStyle(fontSize: 11, color: O.ink3)),
                          const SizedBox(height: 5),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: LinearProgressIndicator(
                              minHeight: 4,
                              value: sc[r.lid]!.due == 0 ? 0 : sc[r.lid]!.done / sc[r.lid]!.due,
                              backgroundColor: O.gray5,
                              color: a,
                            ),
                          ),
                        ]),
                      ),
                      const SizedBox(width: 12),
                      Text(sc[r.lid]!.due == 0 ? '—' : '${(sc[r.lid]!.done / sc[r.lid]!.due * 100).round()} %',
                          style: TextStyle(fontSize: 15, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
                    ]),
                  ),
              ]),
              const SizedBox(height: 12),
              TrendCard(
                spec: const TrendSpec('routines_day', 'Pro Tag', 'erledigt'),
                days: days,
                values: rs.isEmpty ? [for (final _ in days) null] : perDay,
                emptyNote: 'noch keine Routinen',
              ),
            ],
          );
        },
      );
}

class _Stat extends StatelessWidget {
  final String label, value;
  const _Stat(this.label, this.value);
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: O.gray5, borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontSize: 11, color: O.ink3)),
          const SizedBox(height: 2),
          Text(value,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
        ]),
      );
}

// ── Uhrzeit fürs Vibrieren (Paket 18c) ───────────────────────────────────────

/// Own window with a wheel like Apple's alarm (Jonas, 05.12.). Returns
/// "HH:MM", "" for "Keine Uhrzeit", or null when closed without a choice.
Future<String?> pickVibrationTime(BuildContext context, String? now) {
  var h = 8, m = 0;
  if (now != null) {
    h = int.parse(now.substring(0, 2));
    m = int.parse(now.substring(3));
  }
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: O.tile,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    builder: (c) => TabAccent(
      color: O.accentOf('routines'),
      tab: 'routines',
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Band vibriert um', style: O.body, textAlign: TextAlign.center),
            const SizedBox(height: 4),
            Text('nur wenn die Routine dann noch offen ist', style: O.small, textAlign: TextAlign.center),
            SizedBox(
              height: 200,
              child: CupertinoTheme(
                data: CupertinoThemeData(
                  brightness: O.brightness,
                  textTheme: CupertinoTextThemeData(
                      dateTimePickerTextStyle: TextStyle(fontSize: 22, letterSpacing: -0.4, color: O.ink)),
                ),
                child: CupertinoDatePicker(
                  mode: CupertinoDatePickerMode.time,
                  use24hFormat: true,
                  initialDateTime: DateTime(2000, 1, 1, h, m),
                  onDateTimeChanged: (d) {
                    h = d.hour;
                    m = d.minute;
                  },
                ),
              ),
            ),
            const SizedBox(height: 8),
            OButton('Übernehmen', height: 50, onTap: () => Navigator.of(c).pop('${pad2(h)}:${pad2(m)}')),
            const SizedBox(height: 8),
            OButton('Keine Uhrzeit', primary: false, height: 46, onTap: () => Navigator.of(c).pop('')),
          ]),
        ),
      ),
    ),
  );
}
