// Paket 27b: Gesundheit (Pink, heart). OpenStrap's sickness hint with
// "Krankheit eintragen" / "Mir geht's gut", an illness log, and own goals
// for six values. Everything Jonas enters lives in Notion (Krankheiten,
// Ziele, Hinweise); the measured values come from OpenStrap as they are.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/app_state.dart';
import 'opgg_body.dart' show BodyStore;
import 'opgg_charts.dart';
import 'opgg_data.dart';
import 'opgg_move.dart' show stepGoalOf;
import 'opgg_style.dart';
import 'opgg_sync.dart';
import 'opgg_toast.dart';

DateTime _day(DateTime t) => DateTime(t.year, t.month, t.day);
String _dm(DateTime d) => '${d.day}.${d.month}.';

// ── Werte und Ziele ─────────────────────────────────────────────────────────

/// One value with a goal. [key] is the getChart key (null: Gewicht from Körper).
class HMetric {
  final String name, unit;
  final String? key;
  final int dec;
  final double Function(double) map;
  const HMetric(this.name, this.unit, this.key, {this.dec = 0, this.map = _id});
  static double _id(double v) => v;
}

double _h(double m) => m / 60;

const kHMetrics = [
  HMetric('Ruhepuls', 'bpm', 'resting_hr'),
  HMetric('HRV', 'ms', 'hrv'),
  HMetric('Schlaf', 'h', 'sleep', dec: 1, map: _h),
  HMetric('Schritte', '', 'steps'),
  HMetric('Gewicht', 'kg', null, dec: 1),
  HMetric('Atemfrequenz', '/min', 'resp_rate', dec: 1),
];

/// A goal: "höchstens" uses [to], "mindestens" uses [from], "Bereich" both.
class HGoal {
  final String kind;
  final double? from, to;
  final Rec? rec;
  const HGoal(this.kind, this.from, this.to, [this.rec]);

  bool contains(double v) => switch (kind) {
        'höchstens' => to != null && v <= to!,
        'mindestens' => from != null && v >= from!,
        _ => from != null && to != null && v >= from! && v <= to!,
      };

  String text(HMetric m) {
    String f(double? x) => x == null ? '—' : de(x, m.dec);
    final u = m.unit.isEmpty ? '' : ' ${m.unit}';
    return switch (kind) {
      'höchstens' => 'höchstens ${f(to)}$u',
      'mindestens' => 'mindestens ${f(from)}$u',
      _ => '${f(from)}–${f(to)}$u',
    };
  }
}

/// The goal of [m]: from "Ziele"; Schritte always uses the step goal
/// (Paket 22), set in Fitness.
HGoal? goalOf(HMetric m, AppState app) {
  if (m.name == 'Schritte') return HGoal('mindestens', stepGoalOf(app).toDouble(), null);
  final r = NotionStore.instance.recs('goals').where((r) => r.s('Name') == m.name).firstOrNull;
  if (r == null || !kGoalKinds.contains(r.s('Art'))) return null;
  return HGoal(r.s('Art')!, r.n('Von')?.toDouble(), r.n('Bis')?.toDouble(), r);
}

/// The value of [m] on [day], or null.
double? valueOn(HMetric m, OpggDay d, DateTime day) {
  if (m.key == null) {
    final es = BodyStore.instance.entries['w'] ?? const [];
    final on = es.where((e) => _day(e.at) == _day(day));
    return on.isEmpty ? null : on.last.v;
  }
  final v = d.on(m.key!, day);
  return v == null ? null : m.map(v);
}

/// Newest value of [m] (with its day), at most 7 days old.
({double v, DateTime day})? latestOf(HMetric m, OpggDay d) {
  if (m.key == null) {
    final e = BodyStore.instance.lastOf('w');
    return e == null ? null : (v: e.v, day: _day(e.at));
  }
  final p = d.recent(m.key!, maxAgeDays: 7);
  return p == null ? null : (v: m.map(p.v), day: p.day);
}

// ── Krankheiten und Hinweise ─────────────────────────────────────────────────

List<Rec> illnesses() => NotionStore.instance.recs('ill').where((r) => r.d('Von') != null).toList()
  ..sort((a, b) => b.d('Von')!.compareTo(a.d('Von')!));

/// Whether [day] lies in an entered illness (no "Bis" = still running).
bool sickOn(DateTime day, List<Rec> ill) {
  final d = _day(day);
  for (final r in ill) {
    final from = _day(r.d('Von')!);
    final to = r.d('Bis') == null ? _day(DateTime.now()) : _day(r.d('Bis')!);
    if (!d.isBefore(from) && !d.isAfter(to)) return true;
  }
  return false;
}

/// OpenStrap's sentence for one `recent[]` row, or null when nothing stood out.
String? flagText(Map<String, dynamic> r) {
  final out = [
    if (r['illness'] == true) 'Ruhepuls erhöht',
    if (r['temp'] == true) 'Haut wärmer als üblich',
    if (r['anomaly'] == true) 'ungewöhnliche Werte',
  ];
  if (out.isEmpty) return null;
  final s = out.join(', ');
  return '${s[0].toUpperCase()}${s.substring(1)} – mögliches Zeichen, dass dein Körper gegen etwas kämpft.';
}

/// Newest flags read (for the Übersicht card, which cannot wait).
final healthFlags = ValueNotifier<List<(DateTime, String)>?>(null);

/// Set by the Übersicht card "Krankheit eintragen": the form opens.
final illFormOpen = ValueNotifier<bool>(false);

Rec? hintRecOf(DateTime day) =>
    NotionStore.instance.recs('hints').where((r) => r.d('Datum') != null && _day(r.d('Datum')!) == _day(day)).firstOrNull;

/// The flagged nights (settled only), oldest first: (day, sentence).
Future<List<(DateTime, String)>> loadFlags(AppState app) async {
  final repo = app.repo;
  if (repo == null) return const [];
  try {
    final raw = (await repo.getInsights())['recent'];
    if (raw is! List) return const [];
    final out = <(DateTime, String)>[];
    for (final r in raw) {
      if (r is! Map || r['date'] is! String || r['unsettled'] == true) continue;
      final t = flagText(r.cast<String, dynamic>());
      final d = DateTime.tryParse(r['date'] as String);
      if (t != null && d != null) out.add((_day(d), t));
    }
    out.sort((a, b) => a.$1.compareTo(b.$1));
    healthFlags.value = out;
    return out;
  } catch (_) {
    return const [];
  }
}

/// Stores what came of a hint ([result] from kHintResults).
VoidCallback answerHint(DateTime day, String text, String result) {
  final had = hintRecOf(day);
  final n = NotionStore.instance;
  return had == null
      ? n.putRec('hints', {'Name': 'Hinweis · ${_dm(day)}', 'Datum': _day(day), 'Befund': text, 'Ergebnis': result})
      : n.putRec('hints', {'Ergebnis': result}, r: had);
}

// ── Heute ────────────────────────────────────────────────────────────────────

class HealthToday extends StatefulWidget {
  final OpggDay day;
  final VoidCallback onSettings;
  const HealthToday({super.key, required this.day, required this.onSettings});
  @override
  State<HealthToday> createState() => _HealthTodayState();
}

class _HealthTodayState extends State<HealthToday> {
  List<(DateTime, String)>? _flags;
  bool _form = false;
  String _kind = kIllKinds.first;
  String _level = kIllLevels[1];
  DateTime _from = _day(DateTime.now());
  DateTime? _to;
  final _own = TextEditingController();
  final _note = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (illFormOpen.value) {
      illFormOpen.value = false;
      _form = true;
    }
    loadFlags(context.read<AppState>()).then((f) {
      if (mounted) setState(() => _flags = f);
    });
  }

  @override
  void dispose() {
    _own.dispose();
    _note.dispose();
    super.dispose();
  }

  void _openForm({DateTime? from}) => setState(() {
        _form = true;
        _from = from ?? _day(DateTime.now());
        _to = null;
      });

  void _saveIll() {
    final kind = _kind == 'eigene' ? _own.text.trim() : _kind;
    if (kind.isEmpty) {
      OToast.instance.show('Art fehlt');
      unawaited(Buzz.error()); // Paket 29d
      return;
    }
    Buzz.done();
    final undo = NotionStore.instance.putRec('ill', {
      'Name': '$kind · ${_dm(_from)}',
      'Art': kind,
      'Stärke': _level,
      'Von': _from,
      'Bis': _to,
      'Notiz': _note.text.trim(),
    });
    _own.clear();
    _note.clear();
    FocusScope.of(context).unfocus();
    setState(() => _form = false);
    OToast.instance.show('Krankheit eingetragen · an Notion', undo: undo);
  }

  Future<DateTime?> _pick(DateTime init) => showDatePicker(
        context: context,
        initialDate: init,
        firstDate: DateTime.now().subtract(const Duration(days: 730)),
        lastDate: DateTime.now(),
        builder: (c, w) => Theme(data: ThemeData.dark(), child: w!),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([NotionStore.instance, BodyStore.instance]),
        builder: (context, _) {
          final n = NotionStore.instance;
          if (!n.configured) {
            return ListView(padding: pagePad(context), children: [
              Container(
                padding: const EdgeInsets.all(18),
                decoration: wellDeco(),
                child: Column(children: [
                  const Text('Gesundheit speichert Krankheiten und Ziele in Notion. Einmal verbinden, dann legt Delta die Tabellen selbst an.',
                      textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: O.ink3)),
                  const SizedBox(height: 14),
                  SizedBox(width: 240, child: OButton('Einrichten', onTap: widget.onSettings, height: 46)),
                ]),
              ),
            ]);
          }
          final app = context.read<AppState>();
          final now = DateTime.now();
          final accent = TabAccent.of(context);
          final ill = illnesses();
          final running = ill.where((r) => r.d('Bis') == null).toList();
          // The newest hint of the last two days that is still open.
          final fresh = (_flags ?? const <(DateTime, String)>[])
              .where((f) => !f.$1.isBefore(_day(now).subtract(const Duration(days: 2))))
              .lastOrNull;
          final freshRec = fresh == null ? null : hintRecOf(fresh.$1);
          final open = fresh != null && (freshRec == null || freshRec.s('Ergebnis') == 'offen');
          return ListView(
            padding: pagePad(context),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(children: [
                  const Text('HEUTE', style: O.label),
                  const Spacer(),
                  Text(wdDm(now), style: const TextStyle(fontSize: 12, color: O.ink2)),
                ]),
              ),
              const SizedBox(height: 10),
              // Hinweis von OpenStrap
              Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                decoration: wellDeco(),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    Dot(open ? accent : O.green, size: 8, blink: open),
                    const SizedBox(width: 8),
                    Text(open ? 'HINWEIS VON OPENSTRAP · ${_dm(fresh.$1)}' : 'HINWEIS VON OPENSTRAP', style: O.label),
                  ]),
                  const SizedBox(height: 10),
                  if (_flags == null)
                    const Text('wird geladen …', style: O.small)
                  else if (open) ...[
                    Text(fresh.$2, style: const TextStyle(fontSize: 15, color: O.ink, height: 1.4)),
                    const SizedBox(height: 6),
                    const Text('Kein Befund, nur ein Muster in deinen Nachtwerten.', style: O.small),
                    const SizedBox(height: 14),
                    Row(children: [
                      Expanded(
                          child: OButton('Krankheit eintragen', height: 46, onTap: () {
                        final undo = answerHint(fresh.$1, fresh.$2, 'wurde krank');
                        OToast.instance.show('Notiert · an Notion', undo: undo);
                        _openForm(from: fresh.$1);
                      })),
                      const SizedBox(width: 8),
                      Expanded(
                          child: OButton("Mir geht's gut", primary: false, height: 46, onTap: () {
                        final undo = answerHint(fresh.$1, fresh.$2, 'war nichts');
                        OToast.instance.show('Notiert · an Notion', undo: undo);
                      })),
                    ]),
                  ] else
                    Text(
                        fresh != null
                            ? 'Hinweis vom ${_dm(fresh.$1)}: ${freshRec?.s('Ergebnis') ?? '—'}.'
                            : 'Nichts Auffälliges in den letzten Nächten.',
                        style: const TextStyle(fontSize: 15, color: O.ink2)),
                ]),
              ),
              const SizedBox(height: 24),
              SectionHead('Krankheit',
                  trailing: _form
                      ? null
                      : GestureDetector(
                          onTap: _openForm,
                          child: Text('+ eintragen', style: TextStyle(fontSize: 13, color: accent)))),
              const SizedBox(height: 10),
              for (final r in running)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
                  decoration: tileDeco(),
                  child: Row(children: [
                    Dot(accent, size: 8, blink: false),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text('${r.s('Art') ?? '—'} · seit ${_dm(r.d('Von')!)} · ${r.s('Stärke') ?? '—'}',
                          style: O.body),
                    ),
                    SizedBox(
                      width: 110,
                      child: OButton('Gesund seit heute', primary: false, height: 36, onTap: () {
                        final undo = NotionStore.instance.putRec('ill', {'Bis': _day(now)}, r: r);
                        OToast.instance.show('Beendet · an Notion', undo: undo);
                      }),
                    ),
                  ]),
                ),
              if (_form) _illForm(accent) else if (running.isEmpty)
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: tileDeco(),
                  child: const Text('Gerade nichts eingetragen.', style: O.small),
                ),
              const SizedBox(height: 24),
              const SectionHead('Deine Werte · Ziel'),
              const SizedBox(height: 10),
              Container(
                decoration: tileDeco(),
                child: Column(children: [
                  for (final (i, m) in kHMetrics.indexed) ...[
                    if (i > 0) const Divider(height: 1, thickness: 1, color: O.line, indent: 14),
                    _GoalRow(m: m, day: widget.day, goal: goalOf(m, app), accent: accent),
                  ],
                ]),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 6, 4, 0),
                child: Text('Tippen, um ein Ziel zu setzen. Das Schrittziel stellst du in Fitness ein.', style: O.small),
              ),
              const SizedBox(height: 24),
              const SectionHead('Protokoll'),
              const SizedBox(height: 10),
              Container(
                decoration: tileDeco(),
                child: Column(children: [
                  if (ill.isEmpty)
                    const Padding(
                        padding: EdgeInsets.all(14),
                        child: Align(alignment: Alignment.centerLeft, child: Text('Noch nichts.', style: O.small))),
                  for (final (i, r) in ill.take(12).indexed) ...[
                    if (i > 0) const Divider(height: 1, thickness: 1, color: O.line, indent: 14),
                    GestureDetector(
                      onLongPress: () {
                        Buzz.done();
                        final undo = NotionStore.instance.delRec('ill', r);
                        OToast.instance.show('Gelöscht', undo: undo);
                      },
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                        child: Row(children: [
                          Expanded(child: Text(r.s('Art') ?? '—', style: O.body)),
                          Text(
                              '${_dm(r.d('Von')!)} – ${r.d('Bis') == null ? 'läuft' : _dm(r.d('Bis')!)} · ${r.s('Stärke') ?? '—'}',
                              style: const TextStyle(fontSize: 13, color: O.ink2)),
                        ]),
                      ),
                    ),
                  ],
                ]),
              ),
              if (ill.isNotEmpty)
                const Padding(
                  padding: EdgeInsets.fromLTRB(4, 6, 4, 0),
                  child: Text('Lange drücken zum Löschen.', style: O.small),
                ),
            ],
          );
        },
      );

  Widget _chip(String label, bool on, VoidCallback tap) => GestureDetector(
        onTap: tap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(color: on ? O.sel : O.pill, borderRadius: BorderRadius.circular(999)),
          child: Text(label, style: TextStyle(fontSize: 13, color: on ? O.ink : O.ink2)),
        ),
      );

  Widget _illForm(Color accent) => Container(
        padding: const EdgeInsets.all(14),
        decoration: wellDeco(),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('ART', style: O.label),
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final k in [...kIllKinds, 'eigene']) _chip(k, _kind == k, () => setState(() => _kind = k)),
          ]),
          if (_kind == 'eigene') ...[
            const SizedBox(height: 8),
            _field(_own, 'z. B. Allergie', 1),
          ],
          const SizedBox(height: 14),
          Row(children: [
            Expanded(
              child: _dateBox('SEIT', _dm(_from), () async {
                final d = await _pick(_from);
                if (d != null) setState(() => _from = d);
              }),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _dateBox('BIS', _to == null ? 'läuft noch' : _dm(_to!), () async {
                final d = await _pick(_to ?? DateTime.now());
                if (d != null) setState(() => _to = d.isBefore(_from) ? _from : d);
              }, onClear: _to == null ? null : () => setState(() => _to = null)),
            ),
          ]),
          const SizedBox(height: 14),
          const Text('STÄRKE', style: O.label),
          const SizedBox(height: 8),
          Row(children: [
            for (final (i, l) in kIllLevels.indexed) ...[
              if (i > 0) const SizedBox(width: 6),
              Expanded(
                child: GestureDetector(
                  onTap: () => setState(() => _level = l),
                  child: Container(
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                        color: _level == l ? accent.withValues(alpha: .25) : O.pill,
                        border: Border.all(color: _level == l ? accent : Colors.transparent),
                        borderRadius: BorderRadius.circular(10)),
                    child: Text(l, style: TextStyle(fontSize: 13, color: _level == l ? O.ink : O.ink2)),
                  ),
                ),
              ),
            ],
          ]),
          const SizedBox(height: 14),
          _field(_note, 'Notiz (optional)', 3),
          const SizedBox(height: 14),
          Row(children: [
            Expanded(child: OButton('Abbrechen', primary: false, height: 46, onTap: () => setState(() => _form = false))),
            const SizedBox(width: 8),
            Expanded(child: OButton('Speichern', height: 46, onTap: _saveIll)),
          ]),
        ]),
      );

  Widget _dateBox(String label, String value, VoidCallback onTap, {VoidCallback? onClear}) => GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 10),
          decoration: BoxDecoration(color: O.pill, borderRadius: BorderRadius.circular(12)),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: O.label),
                const SizedBox(height: 2),
                Text(value, style: const TextStyle(fontSize: 15, color: O.ink)),
              ]),
            ),
            if (onClear != null)
              Semantics(
                button: true,
                label: '$label leeren', // Paket 29c
                child: GestureDetector(onTap: onClear, child: const Icon(Icons.close, size: 18, color: O.ink3))),
          ]),
        ),
      );

  Widget _field(TextEditingController c, String hint, int lines) => TextField(
        controller: c,
        minLines: 1,
        maxLines: lines,
        style: const TextStyle(color: O.ink, fontSize: 15),
        cursorColor: O.ink,
        decoration: InputDecoration(
          isDense: true,
          hintText: hint,
          hintStyle: const TextStyle(color: O.ink3, fontSize: 13),
          filled: true,
          fillColor: O.well,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
        ),
      );
}

/// One value: latest reading, goal text, and a bar with the goal range.
class _GoalRow extends StatelessWidget {
  final HMetric m;
  final OpggDay day;
  final HGoal? goal;
  final Color accent;
  const _GoalRow({required this.m, required this.day, required this.goal, required this.accent});

  @override
  Widget build(BuildContext context) {
    final l = latestOf(m, day);
    final g = goal;
    final inside = l == null || g == null ? null : g.contains(l.v);
    final u = m.unit.isEmpty ? '' : ' ${m.unit}';
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: m.name == 'Schritte' ? null : () => _editGoal(context, m, g),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(m.name, style: O.body)),
            Text(l == null ? '—' : '${de(l.v, m.dec)}$u',
                style: TextStyle(
                    fontSize: 15,
                    color: inside == false ? O.orange : O.ink,
                    fontFeatures: O.tabular,
                    fontWeight: FontWeight.w500)),
          ]),
          const SizedBox(height: 4),
          Row(children: [
            Expanded(
                child: Text(g == null ? 'kein Ziel · tippen' : 'Ziel ${g.text(m)}',
                    style: const TextStyle(fontSize: 12, color: O.ink3))),
            if (l != null && _day(l.day) != _day(DateTime.now()))
              Text('vom ${_dm(l.day)}', style: const TextStyle(fontSize: 12, color: O.ink3)),
          ]),
          if (g != null && l != null) ...[
            const SizedBox(height: 8),
            _Bar(goal: g, v: l.v, accent: accent),
          ],
        ]),
      ),
    );
  }
}

/// The scale runs from the goal's edges ±50 % of its width; the goal is the
/// lit part, the dot the latest value.
class _Bar extends StatelessWidget {
  final HGoal goal;
  final double v;
  final Color accent;
  const _Bar({required this.goal, required this.v, required this.accent});
  @override
  Widget build(BuildContext context) {
    final a = goal.from ?? goal.to!, b = goal.to ?? goal.from!;
    final w = (b - a).abs() < 1e-9 ? (a.abs() * .2 + 1) : (b - a);
    var lo = a - w * .6, hi = b + w * .6;
    if (v < lo) lo = v - w * .1;
    if (v > hi) hi = v + w * .1;
    double x(double t) => ((t - lo) / (hi - lo)).clamp(0.0, 1.0);
    final gl = goal.kind == 'mindestens' ? x(a) : goal.kind == 'höchstens' ? 0.0 : x(a);
    final gr = goal.kind == 'mindestens' ? 1.0 : x(b);
    return LayoutBuilder(builder: (context, c) {
      final W = c.maxWidth;
      return SizedBox(
        height: 12,
        child: Stack(clipBehavior: Clip.none, children: [
          Positioned(
              left: 0, right: 0, top: 4, height: 4,
              child: Container(decoration: BoxDecoration(color: O.pill, borderRadius: BorderRadius.circular(2)))),
          Positioned(
              left: W * gl, width: W * (gr - gl), top: 4, height: 4,
              child: Container(
                  decoration: BoxDecoration(color: accent.withValues(alpha: .55), borderRadius: BorderRadius.circular(2)))),
          Positioned(
              left: W * x(v) - 6, top: 0, width: 12, height: 12,
              child: Container(
                  decoration: BoxDecoration(
                      color: goal.contains(v) ? O.ink : O.orange,
                      shape: BoxShape.circle,
                      border: Border.all(color: O.black, width: 2)))),
        ]),
      );
    });
  }
}

void _editGoal(BuildContext context, HMetric m, HGoal? g) {
  var kind = g?.kind ?? (m.name == 'Ruhepuls' ? 'höchstens' : 'mindestens');
  final from = TextEditingController(text: g?.from == null ? '' : de(g!.from!, m.dec));
  final to = TextEditingController(text: g?.to == null ? '' : de(g!.to!, m.dec));
  double? num(String s) => double.tryParse(s.trim().replaceAll(',', '.'));
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: O.raised,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (c) => StatefulBuilder(
      builder: (c, set) {
        Widget box(TextEditingController t, String hint) => Expanded(
              child: TextField(
                controller: t,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                style: const TextStyle(color: O.ink, fontSize: 17),
                cursorColor: O.ink,
                decoration: InputDecoration(
                  hintText: hint,
                  suffixText: m.unit,
                  hintStyle: const TextStyle(color: O.ink3),
                  filled: true,
                  fillColor: O.well,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                ),
              ),
            );
        return Padding(
          padding: EdgeInsets.fromLTRB(18, 18, 18, 18 + MediaQuery.of(c).viewInsets.bottom + MediaQuery.of(c).padding.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Ziel · ${m.name}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: O.ink)),
            const SizedBox(height: 14),
            Seg(
              labels: kGoalKinds,
              index: kGoalKinds.indexOf(kind),
              onPick: (i) => set(() => kind = kGoalKinds[i]),
            ),
            const SizedBox(height: 14),
            Row(children: [
              if (kind != 'höchstens') box(from, kind == 'Bereich' ? 'von' : 'mindestens'),
              if (kind == 'Bereich') const SizedBox(width: 8),
              if (kind != 'mindestens') box(to, kind == 'Bereich' ? 'bis' : 'höchstens'),
            ]),
            const SizedBox(height: 16),
            Row(children: [
              if (g?.rec != null) ...[
                Expanded(
                  child: OButton('Ziel löschen', primary: false, height: 46, onTap: () {
                    final undo = NotionStore.instance.delRec('goals', g!.rec!);
                    Navigator.pop(c);
                    OToast.instance.show('Ziel gelöscht', undo: undo);
                  }),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: OButton('Speichern', height: 46, onTap: () {
                  final f = kind == 'höchstens' ? null : num(from.text);
                  final t = kind == 'mindestens' ? null : num(to.text);
                  if ((kind != 'höchstens' && f == null) || (kind != 'mindestens' && t == null)) {
                    OToast.instance.show('Zahl fehlt');
                    return;
                  }
                  final vals = {'Art': kind, 'Von': f, 'Bis': t, 'Einheit': m.unit};
                  final undo = g?.rec == null
                      ? NotionStore.instance.putRec('goals', {'Name': m.name, ...vals})
                      : NotionStore.instance.putRec('goals', vals, r: g!.rec);
                  Navigator.pop(c);
                  OToast.instance.show('Ziel gespeichert · an Notion', undo: undo);
                }),
              ),
            ]),
          ]),
        );
      },
    ),
  );
}

// ── Verlauf ──────────────────────────────────────────────────────────────────

class HealthPeriod extends StatefulWidget {
  final OpggDay day;
  final int n;
  const HealthPeriod({super.key, required this.day, required this.n});
  @override
  State<HealthPeriod> createState() => _HealthPeriodState();
}

class _HealthPeriodState extends State<HealthPeriod> {
  List<(DateTime, String)>? _flags;

  @override
  void initState() {
    super.initState();
    loadFlags(context.read<AppState>()).then((f) {
      if (mounted) setState(() => _flags = f);
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([NotionStore.instance, BodyStore.instance]),
        builder: (context, _) {
          final app = context.read<AppState>();
          final n = widget.n;
          final accent = TabAccent.of(context);
          final days = lastDays(periodDataDays(n));
          final shown = n == 1 ? days.sublist(days.length - 1) : days;
          final ill = illnesses();
          final sick = [for (final d in shown) sickOn(d, ill)];
          final sickDays = sick.where((s) => s).length;
          final flags = [
            for (final f in _flags ?? const <(DateTime, String)>[])
              if (!f.$1.isBefore(shown.first)) f
          ];
          // Werte im Ziel: every (value, day) that has a goal and a value.
          var hit = 0, all = 0;
          final perMetric = <(HMetric, int, int)>[];
          for (final m in kHMetrics) {
            final g = goalOf(m, app);
            if (g == null) continue;
            var h = 0, a = 0;
            for (final d in shown) {
              final v = valueOn(m, widget.day, d);
              if (v == null) continue;
              a++;
              if (g.contains(v)) h++;
            }
            perMetric.add((m, h, a));
            hit += h;
            all += a;
          }
          final rhrGoal = goalOf(kHMetrics.first, app);
          final answered = [for (final f in flags) hintRecOf(f.$1)?.s('Ergebnis')];
          final wasSick = answered.where((e) => e == 'wurde krank').length;
          final wasNot = answered.where((e) => e == 'war nichts').length;
          return ListView(
            padding: pagePad(context),
            children: [
              PeriodHead(n, hint: '${wdDm(shown.first)} – ${wdDm(shown.last)}'),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                    child: SumTile('Kranktage', '$sickDays',
                        'von ${shown.length} · ${flags.length} ${flags.length == 1 ? 'Hinweis' : 'Hinweise'}',
                        height: 118)),
                const SizedBox(width: 8),
                Expanded(
                    child: SumTile('Werte im Ziel', all == 0 ? '—' : '${(hit * 100 / all).round()} %',
                        all == 0 ? 'noch keine Ziele oder Werte' : '$hit von $all Tageswerten',
                        bar: all == 0 ? null : hit / all, height: 118)),
              ]),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                decoration: tileDeco(),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const ChartTitle('Wann warst du krank?'),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 26,
                    child: Row(children: [
                      for (final (i, d) in shown.indexed)
                        Expanded(
                          child: Container(
                            margin: EdgeInsets.symmetric(horizontal: shown.length > 60 ? 0 : 1),
                            decoration: BoxDecoration(
                                color: sick[i] ? accent : O.pill,
                                borderRadius: BorderRadius.circular(shown.length > 60 ? 0 : 3)),
                            alignment: Alignment.center,
                            child: flags.any((f) => f.$1 == _day(d))
                                ? Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(color: sick[i] ? O.black : O.orange, shape: BoxShape.circle))
                                : null,
                          ),
                        ),
                    ]),
                  ),
                  const SizedBox(height: 6),
                  Row(children: [
                    Text(_dm(shown.first), style: O.small),
                    const Spacer(),
                    Text(_dm(shown.last), style: O.small),
                  ]),
                  const SizedBox(height: 6),
                  const Text('Farbe = krank eingetragen · Punkt = Hinweis von OpenStrap',
                      style: TextStyle(fontSize: 11, color: O.ink3)),
                ]),
              ),
              const SizedBox(height: 12),
              TrendCard(
                spec: TrendSpec('resting_hr', 'Ruhepuls', 'bpm',
                    goal: rhrGoal?.kind == 'mindestens' ? rhrGoal?.from : rhrGoal?.to,
                    goalLabel: rhrGoal == null ? null : 'Ziel'),
                days: days,
                values: [for (final d in days) valueOn(kHMetrics.first, widget.day, d)],
              ),
              const SizedBox(height: 18),
              const SectionHead('Tage im Ziel'),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
                decoration: tileDeco(),
                child: Column(children: [
                  if (perMetric.isEmpty)
                    const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text('Setz unter Heute ein Ziel, dann steht hier, wie oft du drin warst.', style: O.small))),
                  for (final (m, h, a) in perMetric)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Row(children: [
                        SizedBox(width: 100, child: Text(m.name, style: O.body)),
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: LinearProgressIndicator(
                                value: a == 0 ? 0 : h / a, minHeight: 6, backgroundColor: O.pill, color: accent),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                            width: 64,
                            child: Text(a == 0 ? '—' : '$h von $a',
                                textAlign: TextAlign.right, style: const TextStyle(fontSize: 13, color: O.ink2))),
                      ]),
                    ),
                ]),
              ),
              const SizedBox(height: 18),
              const SectionHead('Hinweise'),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
                decoration: tileDeco(),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (_flags == null)
                    const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('wird geladen …', style: O.small))
                  else if (flags.isEmpty)
                    const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8), child: Text('Keine Hinweise im Zeitraum.', style: O.small))
                  else ...[
                    for (final (i, f) in flags.reversed.indexed)
                      Container(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        decoration: i == 0 ? null : const BoxDecoration(border: Border(top: BorderSide(color: O.line))),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          SizedBox(width: 48, child: Text(_dm(f.$1), style: const TextStyle(fontSize: 13, color: O.ink2))),
                          Expanded(child: Text(f.$2, style: const TextStyle(fontSize: 13, color: O.ink, height: 1.35))),
                          const SizedBox(width: 8),
                          Text(hintRecOf(f.$1)?.s('Ergebnis') ?? 'offen',
                              style: const TextStyle(fontSize: 12, color: O.ink3)),
                        ]),
                      ),
                    if (wasSick + wasNot > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 4, bottom: 8),
                        child: Text('Treffer: $wasSick von ${wasSick + wasNot} beantworteten Hinweisen wurdest du krank.',
                            style: O.small),
                      ),
                  ],
                ]),
              ),
            ],
          );
        },
      );
}
