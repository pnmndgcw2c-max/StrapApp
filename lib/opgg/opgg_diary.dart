// Paket 27a: Tagebuch (Cyan, book with a bookmark). Built like Körper:
// influences as chips, a value with − / + (or ja/nein), "Eintragen"; own
// influences; "Wie ging's dir?" (mood and free text). Everything lives in
// Notion (Tagebuch, Tagebuch-Tage, Einflüsse) and is also handed to
// OpenStrap's own journal (tags + note + mood), whose correlation engine
// compares nights with and without an influence ("Was es mit dir macht").

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../data/day_label.dart';
import '../data/journal_fields.dart' show JournalMetricValue;
import '../state/app_state.dart';
import 'opgg_charts.dart';
import 'opgg_data.dart';
import 'opgg_style.dart';
import 'opgg_sync.dart';
import 'opgg_toast.dart';

bool _same(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
DateTime _day(DateTime t) => DateTime(t.year, t.month, t.day);
String _dm(DateTime d) => '${d.day}.${d.month}.';

/// One influence (a chip): from "Einflüsse", or the starting six until the
/// first sync made the table.
class Infl {
  final String name, unit;
  final bool yes;
  final int order;
  const Infl(this.name, this.unit, this.yes, this.order);
}

List<Infl> influences() {
  final rs = NotionStore.instance.recs('infl');
  if (rs.isEmpty) {
    return [for (final (i, (n, u, y)) in kInflSeed.indexed) Infl(n, u, y, i + 1)];
  }
  final out = [
    for (final r in rs)
      if (r.s('Name') != null) Infl(r.s('Name')!, r.s('Einheit') ?? '', r.b('Ja/Nein'), (r.n('Reihenfolge') ?? 99).toInt()),
  ]..sort((a, b) => a.order.compareTo(b.order));
  return out;
}

/// The entries of [day] (one per influence).
List<Rec> diaryOn(DateTime day) => [
      for (final r in NotionStore.instance.recs('diary'))
        if (r.d('Datum') != null && _same(r.d('Datum')!, day) && r.s('Einfluss') != null) r,
    ];

Rec? dayRecOf(DateTime day) =>
    NotionStore.instance.recs('days').where((r) => r.d('Datum') != null && _same(r.d('Datum')!, day)).firstOrNull;

int? moodOf(Rec? r) {
  final i = kMoods.indexOf(r?.s('Stimmung') ?? '');
  return i < 0 ? null : i;
}

String fmtInfl(Infl? f, num v) => f != null && f.yes ? (v > 0 ? 'ja' : 'nein') : de(v, v == v.roundToDouble() ? 0 : 1);

/// Hands the day to OpenStrap's journal: tags = influences with a value,
/// note = free text, mood as its 1–5 field. Best effort: Notion stays the
/// source, OpenStrap only gets a copy for its own comparison.
Future<void> diaryToOpenStrap(AppState app, DateTime day) async {
  final repo = app.repo;
  if (repo == null) return;
  try {
    final label = dayLabelOf(day);
    final tags = [for (final r in diaryOn(day)) if ((r.n('Wert') ?? 0) > 0) r.s('Einfluss')!];
    final d = dayRecOf(day);
    await repo.postJournal(label, tags, d?.s('Notiz') ?? '');
    final mood = moodOf(d);
    await repo.editJournalMetrics(label, (m) {
      if (mood == null) {
        m.remove('mood');
      } else {
        m['mood'] = JournalMetricValue(mood + 1.0);
      }
    });
  } catch (_) {}
}

// ── "Was es mit dir macht" (OpenStrap's journal insights) ──────────────────

const _kOutcome = {'readiness': 'Recovery', 'rmssd': 'HRV', 'rhr': 'Ruhepuls', 'efficiency': 'Schlafeffizienz'};

class DiaryEffects extends StatefulWidget {
  final int days; // look-back in days for "ab … Einträgen"
  const DiaryEffects({super.key, this.days = 90});
  @override
  State<DiaryEffects> createState() => _DiaryEffectsState();
}

class _DiaryEffectsState extends State<DiaryEffects> {
  List<Map<String, dynamic>>? _rows;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = context.read<AppState>().repo;
    if (repo == null) {
      setState(() => _rows = const []);
      return;
    }
    try {
      final j = await repo.getJournalInsights(range: '${math.max(widget.days, 30)}d');
      final rows = [for (final r in (j['insights'] as List? ?? const [])) if (r is Map) r.cast<String, dynamic>()];
      if (mounted) setState(() => _rows = rows);
    } catch (_) {
      if (mounted) setState(() => _rows = const []);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    final infl = influences();
    final since = _day(DateTime.now()).subtract(Duration(days: widget.days));
    final all = NotionStore.instance.recs('diary');
    int daysWith(String name) => {
          for (final r in all)
            if (r.s('Einfluss') == name && (r.n('Wert') ?? 0) > 0 && r.d('Datum') != null && r.d('Datum')!.isAfter(since))
              dayLabelOf(r.d('Datum')!),
        }.length;
    String effect(Map<String, dynamic> r) {
      final d = (r['delta'] as num?)?.toDouble();
      final u = '${r['unit'] ?? ''}';
      final name = _kOutcome[r['outcome']] ?? '${r['outcome_label'] ?? ''}';
      if (d == null) return name;
      return '$name ${d >= 0 ? '+' : '−'}${de(d.abs(), d.abs() < 10 ? 1 : 0)}${u.isEmpty ? '' : ' $u'}';
    }

    final lines = <(String, String, bool)>[]; // name, text, has a finding
    for (final f in infl) {
      final mine = rows == null ? const <Map<String, dynamic>>[] : rows.where((r) => r['tag'] == f.name).toList();
      final n = daysWith(f.name);
      if (mine.isNotEmpty) {
        lines.add((f.name, mine.take(2).map(effect).join(' · '), true));
      } else if (n < 4) {
        lines.add((f.name, n == 0 ? 'noch nicht eingetragen' : 'ab 4 Tagen mit Eintrag ($n bisher)', false));
      } else {
        lines.add((f.name, 'kein deutlicher Unterschied', false));
      }
    }
    lines.sort((a, b) => (b.$3 ? 1 : 0) - (a.$3 ? 1 : 0));
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      decoration: tileDeco(),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('OpenStrap vergleicht die Nacht nach Tagen mit und ohne Einfluss. Keine Ursache, keine Diagnose.',
            style: TextStyle(fontSize: 12, color: O.ink3, height: 1.4)),
        const SizedBox(height: 6),
        if (rows == null)
          const Padding(padding: EdgeInsets.symmetric(vertical: 10), child: Text('wird geladen …', style: O.small))
        else
          for (final (i, l) in lines.indexed)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: i == 0 ? null : const BoxDecoration(border: Border(top: BorderSide(color: O.line))),
              child: Row(children: [
                Expanded(child: Text(l.$1, style: O.body)),
                const SizedBox(width: 10),
                Flexible(
                  flex: 2,
                  child: Text(l.$2,
                      textAlign: TextAlign.right,
                      style: TextStyle(fontSize: 13, color: l.$3 ? O.ink2 : O.ink3)),
                ),
              ]),
            ),
      ]),
    );
  }
}

// ── Heute ────────────────────────────────────────────────────────────────────

class DiaryToday extends StatefulWidget {
  final VoidCallback onSettings;
  const DiaryToday({super.key, required this.onSettings});
  @override
  State<DiaryToday> createState() => _DiaryTodayState();
}

class _DiaryTodayState extends State<DiaryToday> {
  String? _cur; // influence picked
  final Map<String, num> _draft = {};
  int? _mood;
  final _note = TextEditingController();
  final _name = TextEditingController();
  final _unit = TextEditingController();
  bool _noteSet = false;

  @override
  void dispose() {
    _note.dispose();
    _name.dispose();
    _unit.dispose();
    super.dispose();
  }

  void _save(Infl f, num v, Rec? had) {
    HapticFeedback.mediumImpact();
    final n = NotionStore.instance;
    final now = DateTime.now();
    final undo = had == null
        ? n.putRec('diary', {
            'Name': '${f.name} · ${_dm(now)}',
            'Einfluss': f.name,
            'Wert': v,
            'Einheit': f.yes ? '' : f.unit,
            'Datum': now,
          })
        : n.putRec('diary', {'Wert': v, 'Datum': now}, r: had);
    _draft.remove(f.name);
    OToast.instance.show('${f.name} eingetragen · an Notion', undo: undo);
    unawaited(diaryToOpenStrap(context.read<AppState>(), now));
  }

  void _saveDay(Rec? had) {
    HapticFeedback.mediumImpact();
    final now = DateTime.now();
    final f = <String, Object?>{
      'Stimmung': _mood == null ? null : kMoods[_mood!],
      'Notiz': _note.text.trim(),
    };
    final n = NotionStore.instance;
    final undo = had == null
        ? n.putRec('days', {'Name': 'Tagebuch · ${_dm(now)}', 'Datum': _day(now), ...f})
        : n.putRec('days', f, r: had);
    FocusScope.of(context).unfocus();
    OToast.instance.show('Gespeichert · an Notion', undo: undo);
    unawaited(diaryToOpenStrap(context.read<AppState>(), now));
  }

  void _addInfl() {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    final have = influences();
    if (have.any((f) => f.name.toLowerCase() == name.toLowerCase())) {
      OToast.instance.show('„$name“ gibt es schon');
      return;
    }
    final unit = _unit.text.trim();
    final undo = NotionStore.instance.putRec('infl', {
      'Name': name,
      'Einheit': unit,
      'Ja/Nein': unit.isEmpty, // without a unit it is a yes/no influence
      'Reihenfolge': have.fold<int>(0, (a, f) => math.max(a, f.order)) + 1,
    });
    _name.clear();
    _unit.clear();
    FocusScope.of(context).unfocus();
    setState(() => _cur = name);
    OToast.instance.show('Einfluss angelegt', undo: undo);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: NotionStore.instance,
        builder: (context, _) {
          final n = NotionStore.instance;
          if (!n.configured) {
            return ListView(padding: pagePad(context), children: [
              Container(
                padding: const EdgeInsets.all(18),
                decoration: wellDeco(),
                child: Column(children: [
                  const Text('Das Tagebuch speichert in Notion. Einmal verbinden, dann legt Delta die Tabellen selbst an.',
                      textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: O.ink3)),
                  const SizedBox(height: 14),
                  SizedBox(width: 240, child: OButton('Einrichten', onTap: widget.onSettings, height: 46)),
                ]),
              ),
            ]);
          }
          final now = DateTime.now();
          final infl = influences();
          final f = infl.where((x) => x.name == _cur).firstOrNull ?? infl.firstOrNull;
          final today = diaryOn(now);
          final had = f == null ? null : today.where((r) => r.s('Einfluss') == f.name).firstOrNull;
          final v = f == null ? 0 : (_draft[f.name] ?? had?.n('Wert') ?? 0);
          final dayRec = dayRecOf(now);
          if (!_noteSet) {
            _noteSet = true;
            _note.text = dayRec?.s('Notiz') ?? '';
            _mood = moodOf(dayRec);
          }
          final accent = TabAccent.of(context);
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
              SizedBox(
                height: 36,
                child: ListView(scrollDirection: Axis.horizontal, children: [
                  for (final x in infl)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: GestureDetector(
                        onTap: () => setState(() => _cur = x.name),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                              color: x.name == f?.name ? O.sel : O.pill, borderRadius: BorderRadius.circular(999)),
                          child: Text(x.name, style: TextStyle(fontSize: 13, color: x.name == f?.name ? O.ink : O.ink2)),
                        ),
                      ),
                    ),
                ]),
              ),
              const SizedBox(height: 10),
              if (f != null)
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                  decoration: wellDeco(),
                  child: Column(children: [
                    Text(f.name.toUpperCase(), style: O.label),
                    const SizedBox(height: 12),
                    Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      _Round(Icons.remove, '${f.name} weniger',
                          v <= 0 ? null : () => setState(() => _draft[f.name] = f.yes ? 0 : math.max(0, v - 1))),
                      const SizedBox(width: 18),
                      ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 130),
                        child: Text.rich(
                          TextSpan(children: [
                            TextSpan(
                                text: fmtInfl(f, v),
                                style: const TextStyle(
                                    fontSize: 48, fontWeight: FontWeight.w200, color: O.ink, fontFeatures: O.tabular)),
                            if (!f.yes && f.unit.isNotEmpty)
                              TextSpan(text: ' ${f.unit}', style: const TextStyle(fontSize: 16, color: O.ink3)),
                          ]),
                          textAlign: TextAlign.center,
                        ),
                      ),
                      const SizedBox(width: 18),
                      _Round(Icons.add, '${f.name} mehr',
                          f.yes && v >= 1 ? null : () => setState(() => _draft[f.name] = f.yes ? 1 : v + 1)),
                    ]),
                    const SizedBox(height: 8),
                    Text(had == null ? 'heute noch nicht eingetragen' : 'eingetragen um ${hhmm(had.d('Datum')!)}',
                        style: O.small),
                    const SizedBox(height: 14),
                    OButton(had == null ? 'Eintragen' : 'Eintrag aktualisieren',
                        height: 50, onTap: () => _save(f, v, had)),
                  ]),
                ),
              const SizedBox(height: 24),
              const SectionHead('Heute eingetragen'),
              const SizedBox(height: 10),
              Container(
                decoration: tileDeco(),
                child: Column(children: [
                  if (today.isEmpty)
                    const Padding(
                        padding: EdgeInsets.all(14),
                        child: Align(alignment: Alignment.centerLeft, child: Text('Noch nichts.', style: O.small))),
                  for (final (i, r) in today.indexed) ...[
                    if (i > 0) const Divider(height: 1, thickness: 1, color: O.line, indent: 14),
                    _row(r, infl.where((x) => x.name == r.s('Einfluss')).firstOrNull, accent),
                  ],
                  const Divider(height: 1, thickness: 1, color: O.line),
                  Padding(
                    padding: const EdgeInsets.all(10),
                    child: Row(children: [
                      Expanded(child: _field(_name, 'Neuer Einfluss, z. B. Sauna', 24)),
                      const SizedBox(width: 6),
                      SizedBox(width: 70, child: _field(_unit, 'Einheit', 8)),
                      const SizedBox(width: 6),
                      SizedBox(width: 44, child: OButton('+', height: 44, onTap: _addInfl)),
                    ]),
                  ),
                ]),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 6, 4, 0),
                child: Text('Ohne Einheit ist es ein Ja/Nein-Einfluss.', style: O.small),
              ),
              const SizedBox(height: 24),
              const SectionHead("Wie ging's dir?"),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: wellDeco(),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    for (var i = 0; i < kMoods.length; i++) ...[
                      if (i > 0) const SizedBox(width: 6),
                      Expanded(
                        child: GestureDetector(
                          onTap: () => setState(() => _mood = _mood == i ? null : i),
                          child: Container(
                            height: 44,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                                color: _mood == i ? accent.withValues(alpha: .25) : O.pill,
                                border: Border.all(color: _mood == i ? accent : Colors.transparent),
                                borderRadius: BorderRadius.circular(10)),
                            child: Text(kMoods[i],
                                style: TextStyle(fontSize: 12, color: _mood == i ? O.ink : O.ink2)),
                          ),
                        ),
                      ),
                    ],
                  ]),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _note,
                    minLines: 3,
                    maxLines: 8,
                    style: const TextStyle(color: O.ink, fontSize: 14, height: 1.45),
                    cursorColor: O.ink,
                    decoration: InputDecoration(
                      hintText: 'Wie hast du dich gefühlt? Was war heute anders?',
                      hintStyle: const TextStyle(color: O.ink3, fontSize: 13),
                      filled: true,
                      fillColor: O.well,
                      contentPadding: const EdgeInsets.all(12),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                    ),
                  ),
                  const SizedBox(height: 12),
                  OButton('Speichern · an Notion', primary: false, height: 44, onTap: () => _saveDay(dayRec)),
                ]),
              ),
              const SizedBox(height: 24),
              const SectionHead('Was es mit dir macht'),
              const SizedBox(height: 10),
              const DiaryEffects(),
            ],
          );
        },
      );

  Widget _row(Rec r, Infl? f, Color accent) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
        child: Row(children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: accent, shape: BoxShape.circle)),
          const SizedBox(width: 10),
          Expanded(child: Text(r.s('Einfluss') ?? '—', style: O.body)),
          Text('${fmtInfl(f, r.n('Wert') ?? 0)}${f != null && !f.yes && f.unit.isNotEmpty ? ' ${f.unit}' : ''}',
              style: const TextStyle(fontSize: 15, color: O.ink2, fontFeatures: O.tabular)),
          const SizedBox(width: 10),
          SizedBox(
            width: 44,
            child: Text(r.pending ? 'wartet' : hhmm(r.d('Datum')!),
                textAlign: TextAlign.right, style: const TextStyle(fontSize: 12, color: O.ink3)),
          ),
        ]),
      );

  Widget _field(TextEditingController c, String hint, int max) => TextField(
        controller: c,
        maxLength: max,
        style: const TextStyle(color: O.ink, fontSize: 14),
        cursorColor: O.ink,
        onSubmitted: (_) => _addInfl(),
        decoration: InputDecoration(
          counterText: '',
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

class _Round extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  const _Round(this.icon, this.label, this.onTap);
  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        child: Opacity(
          opacity: onTap == null ? .35 : 1,
          child: GestureDetector(
            onTap: onTap == null
                ? null
                : () {
                    HapticFeedback.selectionClick();
                    onTap!();
                  },
            child: Container(
              width: 46,
              height: 46,
              decoration: const BoxDecoration(color: O.raised, shape: BoxShape.circle),
              child: Icon(icon, color: O.ink, size: 22),
            ),
          ),
        ),
      );
}

// ── Verlauf ──────────────────────────────────────────────────────────────────

class DiaryPeriod extends StatelessWidget {
  final int n;
  final OpggDay day;
  const DiaryPeriod({super.key, required this.n, required this.day});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: NotionStore.instance,
        builder: (context, _) {
          final days = lastDays(periodDataDays(n));
          final shown = n == 1 ? days.sublist(days.length - 1) : days;
          final infl = influences();
          final per = [for (final d in days) diaryOn(d)];
          final moods = [for (final d in days) moodOf(dayRecOf(d))?.toDouble()];
          final withEntry = [
            for (var i = 0; i < days.length; i++)
              if (days[i].compareTo(shown.first) >= 0 && (per[i].isNotEmpty || dayRecOf(days[i]) != null)) i
          ];
          final notes = [for (final d in shown) if ((dayRecOf(d)?.s('Notiz') ?? '').isNotEmpty) d].length;
          final shownMoods = moods.sublist(days.length - shown.length).whereType<double>().toList();
          final avg = shownMoods.isEmpty ? null : shownMoods.reduce((a, b) => a + b) / shownMoods.length;
          return ListView(
            padding: pagePad(context),
            children: [
              PeriodHead(n, hint: '${wdDm(shown.first)} – ${wdDm(shown.last)}'),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                    child: SumTile('Tage mit Eintrag', withEntry.isEmpty ? '—' : '${withEntry.length}',
                        'von ${shown.length} · Freitext an $notes', height: 118)),
                const SizedBox(width: 8),
                Expanded(
                    child: SumTile('Ø Stimmung', avg == null ? '—' : kMoods[avg.round().clamp(0, 4)],
                        avg == null ? 'noch keine Stimmung' : 'an ${shownMoods.length} Tagen', height: 118)),
              ]),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                decoration: tileDeco(),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  ChartTitle(shown.length <= 7 ? 'Einflüsse pro Tag' : 'Einflüsse im Zeitraum'),
                  const SizedBox(height: 10),
                  if (shown.length <= 7)
                    _Grid(days: shown, infl: infl, per: per.sublist(days.length - shown.length))
                  else
                    for (final f in infl)
                      Builder(builder: (_) {
                        final vals = [
                          for (final l in per)
                            for (final r in l)
                              if (r.s('Einfluss') == f.name && (r.n('Wert') ?? 0) > 0) r.n('Wert')!
                        ];
                        final avgV = vals.isEmpty ? null : vals.fold<num>(0, (a, b) => a + b) / vals.length;
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(children: [
                            Expanded(child: Text(f.name, style: O.body)),
                            Text(
                                vals.isEmpty
                                    ? '—'
                                    : 'an ${vals.length} Tagen${f.yes || avgV == null ? '' : ' · Ø ${de(avgV, 1)}${f.unit.isEmpty ? '' : ' ${f.unit}'}'}',
                                style: const TextStyle(fontSize: 13, color: O.ink2)),
                          ]),
                        );
                      }),
                ]),
              ),
              const SizedBox(height: 12),
              TrendCard(
                spec: const TrendSpec('mood', 'Stimmung', '', min: 0),
                days: days,
                values: moods,
                emptyNote: 'noch keine Stimmung eingetragen',
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 6, 4, 0),
                child: Text('0 = schlecht · 1 = mäßig · 2 = okay · 3 = gut · 4 = super', style: O.small),
              ),
              const SizedBox(height: 12),
              // "Stimmung über Schlafdauer": the nights under the same days.
              TrendCard(
                spec: _sleepSpec,
                days: days,
                values: valuesFor(day, _sleepSpec, days),
              ),
              const SizedBox(height: 18),
              const SectionHead('Mit und ohne'),
              const SizedBox(height: 10),
              DiaryEffects(days: math.max(periodDataDays(n), 90)),
            ],
          );
        },
      );
}

double _h(double m) => m / 60;
const _sleepSpec = TrendSpec('sleep', 'Schlafdauer', 'h', dec: 1, map: _h, tab: 'sleep');

class _Grid extends StatelessWidget {
  final List<DateTime> days;
  final List<Infl> infl;
  final List<List<Rec>> per;
  const _Grid({required this.days, required this.infl, required this.per});
  @override
  Widget build(BuildContext context) {
    final accent = TabAccent.of(context);
    return Column(children: [
      Row(children: [
        const SizedBox(width: 96),
        for (final d in days)
          Expanded(child: Text(kWd[d.weekday - 1], textAlign: TextAlign.center, style: O.small)),
      ]),
      const SizedBox(height: 6),
      for (final f in infl)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            SizedBox(
                width: 96,
                child: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: O.ink2))),
            for (var i = 0; i < days.length; i++)
              Expanded(
                child: Builder(builder: (_) {
                  final v = per[i].where((r) => r.s('Einfluss') == f.name).firstOrNull?.n('Wert');
                  final on = v != null && v > 0;
                  return Center(
                    child: Container(
                      width: 22,
                      height: 22,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                          color: on ? accent : (v == null ? O.pill : O.dim), borderRadius: BorderRadius.circular(6)),
                      child: on && !f.yes
                          ? Text(de(v, 0), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: O.black))
                          : null,
                    ),
                  );
                }),
              ),
          ]),
        ),
      const SizedBox(height: 6),
      const Align(
        alignment: Alignment.centerLeft,
        child: Text('Zahl = Menge, voll = ja, dunkel = 0/nein, leer = nichts eingetragen.', style: TextStyle(fontSize: 11, color: O.ink3)),
      ),
    ]);
  }
}
