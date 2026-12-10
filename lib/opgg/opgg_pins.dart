// Paket 26: the Übersicht is a page of pinned cards from every tab –
// favourite numbers and favourite functions. "Anpassen" removes (−), adds (+,
// from a list grouped by tab) and reorders (hold and drag). The choice lives
// on this iPhone only (Prefs), not in Notion. A value without data shows "—".

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/app_state.dart';
import '../state/prefs.dart';
import 'opgg_body.dart' show BodyStore, bodyEntryOpen;
import 'opgg_data.dart';
import 'opgg_diary.dart' show diaryOn;
import 'opgg_fitness.dart' show FitStore;
import 'opgg_focus.dart' show FocusStore;
import 'opgg_health.dart' show healthFlags, hintRecOf, illFormOpen, loadFlags;
import 'opgg_food.dart' show allMeals, fmtThousands, kcalTarget, mealsOn, sumOf;
import 'opgg_move.dart' show stepGoalOf;
import 'opgg_overview.dart' show Energy, pick;
import 'opgg_pins_more.dart';
import 'opgg_routines.dart' show allRoutines, stateOf;
import 'opgg_shell.dart' show OTab;
import 'opgg_sleep.dart' show nextAlarm, openWindDown;
import 'opgg_sleepinsight.dart' show SleepInsights;
import 'opgg_style.dart';
import 'opgg_sync.dart';
import 'opgg_tasks.dart' show suggest;
import 'opgg_week.dart' show WeekReviewCard;

/// What a card shows: the big value, its unit, a small line, an optional bar.
class PinVal {
  final String value, unit, sub;
  final double? bar; // 0–1
  const PinVal(this.value, {this.unit = '', this.sub = '', this.bar});
}

class PinDef {
  final String id, tab, name;
  final bool action; // Funktion (true) or Statistik
  final bool wide;
  final PinVal Function(AppState app, OpggDay d) val;
  final VoidCallback? before; // runs before the tab opens
  // Paket 31 (30d): a small graphic under the value (curve, bars, ring …).
  final Widget Function(BuildContext c, AppState app, OpggDay d)? graphic;
  const PinDef(this.id, this.tab, this.name, this.val,
      {this.action = false, this.wide = false, this.before, this.graphic});
}

String _n(double? v) => v == null ? '—' : '${v.round()}';
double? _ratio(num? a, num? b) => a == null || b == null || b <= 0 ? null : (a / b).clamp(0.0, 1.0).toDouble();

/// Every card that can be pinned, in tab order.
final List<PinDef> kPins = [
  PinDef('energie', 'body', 'Energie', (app, d) {
    final t = Energy.of(d).total;
    return PinVal(_n(t), unit: '/100', sub: 'Schlaf · Recovery · Ruhe', bar: t == null ? null : t / 100);
  }),
  PinDef('puls', 'body', 'Puls', (app, d) {
    final hr = app.isConnected ? app.liveHr : null;
    final rhr = pick(d.today.restingHr.value, d, 'resting_hr');
    return PinVal(hr == null ? '—' : '$hr', unit: 'bpm', sub: 'Ruhepuls ${_n(rhr)}');
  }),
  PinDef('wert', 'body', 'Wert eintragen', (app, d) => const PinVal('+', sub: 'Gewicht, eigene Werte'),
      action: true, before: () => bodyEntryOpen.value = true),
  PinDef('schlaf', 'sleep', 'Letzte Nacht', (app, d) {
    final e = Energy.of(d);
    final dur = e.sleepMin;
    return PinVal(dur == null ? '—' : hMin(dur),
        sub: '${e.needIsGoal ? 'Ziel' : 'Bedarf'} ${hMin(e.needMin ?? 480)}', bar: _ratio(dur, e.needMin));
  }),
  PinDef('wecker', 'sleep', 'Wecker', (app, d) {
    final a = nextAlarm(app);
    return PinVal(a == null ? '--:--' : hhmm(a), sub: a == null ? 'kein Wecker' : wdDm(a));
  }, action: true),
  PinDef('winddown', 'sleep', 'Wind-down starten', (app, d) => const PinVal('▶', sub: 'Atmen, Routine'),
      action: true, before: openWindDown),
  PinDef('schritte', 'fitness', 'Schritte', (app, d) {
    final now = DateTime.now();
    final s = d.today.steps.value ?? d.on('steps', DateTime(now.year, now.month, now.day));
    final g = stepGoalOf(app);
    return PinVal(s == null ? '—' : fmtThousands(s), sub: 'Ziel ${fmtThousands(g)}', bar: _ratio(s, g));
  }),
  PinDef('training', 'fitness', 'Training starten', (app, d) => const PinVal('▶', sub: 'zur Fitness'),
      action: true),
  PinDef('aufgabe', 'tasks', 'Nächste Aufgabe', (app, d) {
    final n = NotionStore.instance;
    final t = n.configured ? suggest(n.tasks, Energy.of(d).total).firstOrNull : null;
    return PinVal(t?.name ?? '—', sub: t == null ? 'keine offene Aufgabe' : 'passt zu deiner Energie');
  }, action: true, wide: true),
  PinDef('routinen', 'routines', 'Heute dran', (app, d) {
    final st = [for (final r in allRoutines()) stateOf(r)];
    final due = st.where((s) => s.due).length;
    final done = st.where((s) => s.due && s.doneToday).length;
    return PinVal(due == 0 ? '—' : '$done', unit: due == 0 ? '' : 'von $due', sub: 'erledigt', bar: _ratio(done, due));
  }),
  PinDef('kcal', 'nutrition', 'Kalorien', (app, d) {
    final now = DateTime.now();
    final eaten = sumOf(mealsOn(allMeals(), DateTime(now.year, now.month, now.day)), (m) => m.kcal);
    final goal = kcalTarget(d);
    final left = goal == null ? null : goal - (eaten ?? 0);
    return PinVal(eaten == null ? '—' : fmtThousands(eaten.round()),
        unit: 'kcal',
        sub: left == null ? 'kein Ziel' : (left < 0 ? '${fmtThousands(-left.round())} drüber' : '${fmtThousands(left.round())} übrig'),
        bar: _ratio(eaten, goal));
  }),
  PinDef('fokus', 'focus', 'Fokus heute', (app, d) {
    final ms = FocusStore.instance.onDay(DateTime.now()).fold<int>(0, (a, s) => a + s.studiedMs);
    return PinVal(ms == 0 ? '—' : '${ms ~/ 60000}', unit: ms == 0 ? '' : 'min', sub: 'Session starten');
  }),
  // Paket 27
  PinDef('einfluss', 'diary', 'Einfluss eintragen', (app, d) {
    final n = NotionStore.instance.configured ? diaryOn(DateTime.now()).length : 0;
    return PinVal('+', sub: n == 0 ? 'heute noch nichts' : 'heute $n eingetragen');
  }, action: true),
  PinDef('hinweis', 'health', 'Hinweis', (app, d) {
    final f = healthFlags.value;
    if (f == null) {
      loadFlags(app); // shows on the next build
      return const PinVal('—', sub: 'von OpenStrap');
    }
    final now = DateTime.now();
    final fresh = f.where((x) => !x.$1.isBefore(DateTime(now.year, now.month, now.day - 2))).lastOrNull;
    final r = fresh == null ? null : hintRecOf(fresh.$1);
    final open = fresh != null && (r == null || r.s('Ergebnis') == 'offen');
    return open
        ? PinVal('!', sub: fresh.$2.split(' – ').first)
        : const PinVal('—', sub: 'nichts Auffälliges');
  }),
  PinDef('krank', 'health', 'Krankheit eintragen', (app, d) => const PinVal('+', sub: 'Art, seit wann, Stärke'),
      action: true, before: () => illFormOpen.value = true),
  ...kMorePins, // Paket 31 (30d)
];

/// Pinned until Jonas chooses himself (Paket 26).
const kDefaultPins = ['energie', 'schlaf', 'schritte', 'aufgabe', 'routinen', 'kcal'];
const _kPins = 'opgg_pins';

List<String> pinnedIds() {
  final raw = Prefs.getString(_kPins, '');
  if (raw.isEmpty) return List.of(kDefaultPins);
  try {
    final ids = (jsonDecode(raw) as List).map((e) => '$e');
    return [for (final id in ids) if (kPins.any((p) => p.id == id)) id];
  } catch (_) {
    return List.of(kDefaultPins);
  }
}

void savePins(List<String> ids) => Prefs.setString(_kPins, jsonEncode(ids));

class OverviewToday extends StatefulWidget {
  final OpggDay day;
  final void Function(String tab) onOpen;
  const OverviewToday({super.key, required this.day, required this.onOpen});
  @override
  State<OverviewToday> createState() => _OverviewTodayState();
}

class _OverviewTodayState extends State<OverviewToday> {
  late List<String> _ids = pinnedIds();
  bool _edit = false;

  void _set(List<String> ids) {
    setState(() => _ids = ids);
    savePins(ids);
  }

  void _open(PinDef p) {
    if (_edit) return;
    p.before?.call();
    widget.onOpen(p.tab);
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final pins = [for (final id in _ids) kPins.firstWhere((p) => p.id == id)];
    return ListenableBuilder(
      listenable: Listenable.merge([
        NotionStore.instance,
        FocusStore.instance,
        healthFlags,
        BodyStore.instance, // Paket 31
        FitStore.instance,
        SleepInsights.instance,
      ]),
      builder: (context, _) => ListView(
        padding: pagePad(context),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(children: [
              const Text('ANGEPINNT', style: O.label),
              const Spacer(),
              Text(wdDm(DateTime.now()), style: const TextStyle(fontSize: 12, color: O.ink2)),
              const SizedBox(width: 10),
              Press(
                onTap: () => setState(() => _edit = !_edit),
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                      color: _edit ? O.ink : O.pill, borderRadius: BorderRadius.circular(999)),
                  child: Text(_edit ? 'Fertig' : 'Anpassen',
                      style: TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w600, color: _edit ? O.black : O.ink)),
                ),
              ),
            ]),
          ),
          // Paket 25: Sonntags-Rückblick (Sunday until Monday noon).
          if (!_edit) const WeekReviewCard(),
          // Paket 31 (30d): on its own while a training runs.
          if (!_edit) RunningTrainingCard(onOpen: () => widget.onOpen('fitness')),
          const SizedBox(height: 12),
          if (!_edit) ...[
            if (pins.isEmpty)
              Container(
                padding: const EdgeInsets.all(16),
                decoration: tileDeco(),
                child: const Text('Nichts angepinnt. Über „Anpassen“ Karten aus allen Tabs hinzufügen.',
                    style: O.small),
              )
            else
              LayoutBuilder(builder: (context, c) {
                final half = (c.maxWidth - 8) / 2;
                return Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final p in pins)
                    SizedBox(
                      width: p.wide ? c.maxWidth : half,
                      child: Press(onTap: () => _open(p), child: _Card(p, p.val(app, widget.day), app, widget.day)),
                    ),
                ]);
              }),
            const SizedBox(height: 14),
            const Text('Karte antippen öffnet den Tab.',
                textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: O.ink3)),
          ] else ...[
            // Edit: the pinned cards as a list (hold and drag to reorder).
            Container(
              decoration: tileDeco(),
              child: ReorderableListView(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                onReorder: (a, b) {
                  final ids = List.of(_ids);
                  final id = ids.removeAt(a);
                  ids.insert(b > a ? b - 1 : b, id);
                  _set(ids);
                },
                children: [
                  for (var i = 0; i < pins.length; i++)
                    ReorderableDelayedDragStartListener(
                      key: ValueKey(pins[i].id),
                      index: i,
                      child: _EditRow(pins[i],
                          first: i == 0,
                          plus: false,
                          onTap: () => _set([for (final id in _ids) if (id != pins[i].id) id])),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 4),
              child: Text('Halten und ziehen ändert die Reihenfolge.', style: O.small),
            ),
            const SizedBox(height: 18),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 4),
              child: Text('HINZUFÜGEN · AUS ALLEN TABS', style: O.label),
            ),
            const SizedBox(height: 10),
            for (final tab in OTab.values)
              if (kPins.any((p) => p.tab == tab.name && !_ids.contains(p.id))) ...[
                Container(
                  decoration: tileDeco(),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
                      child: Row(children: [
                        Dot(O.accentOf(tab.name), size: 8, blink: false),
                        const SizedBox(width: 8),
                        Text(tab.label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: O.ink)),
                      ]),
                    ),
                    for (final p in kPins)
                      if (p.tab == tab.name && !_ids.contains(p.id))
                        _EditRow(p, first: false, plus: true, onTap: () => _set([..._ids, p.id])),
                  ]),
                ),
                const SizedBox(height: 10),
              ],
          ],
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  final PinDef p;
  final PinVal v;
  final AppState app;
  final OpggDay d;
  const _Card(this.p, this.v, this.app, this.d);
  @override
  Widget build(BuildContext context) {
    final c = O.accentOf(p.tab);
    final g = p.graphic?.call(context, app, d);
    return Container(
      // Paket 31 (30d, Jonas: "feste Größe"): every card the same height,
      // growing only with the iPhone text size (Paket 29c).
      height: textRoom(context, 156),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: tileDeco(),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Dot(c, size: 8, blink: false),
          const SizedBox(width: 6),
          Expanded(
            child: Text(OTab.values.byName(p.tab).label,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: O.ink3)),
          ),
        ]),
        const SizedBox(height: 6),
        Text(p.name, style: const TextStyle(fontSize: 13, color: O.ink2)),
        const SizedBox(height: 2),
        if (v.value.isNotEmpty)
        Text.rich(
          TextSpan(children: [
            TextSpan(
                text: v.value,
                style: TextStyle(
                    fontSize: p.wide && v.unit.isEmpty ? 20 : 28,
                    fontWeight: p.wide && v.unit.isEmpty ? FontWeight.w500 : FontWeight.w300,
                    color: O.ink,
                    fontFeatures: O.tabular)),
            if (v.unit.isNotEmpty) TextSpan(text: ' ${v.unit}', style: const TextStyle(fontSize: 13, color: O.ink3)),
          ]),
          maxLines: g == null ? 2 : 1,
          overflow: TextOverflow.ellipsis,
        ),
        if (g != null) ...[
          const SizedBox(height: 6),
          Expanded(child: g),
        ] else
          const Spacer(),
        if (v.bar != null) ...[
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
                value: v.bar, minHeight: 6, color: c, backgroundColor: O.dim),
          ),
        ],
        if (v.sub.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(v.sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: O.ink3)),
        ],
      ]),
    );
  }
}

/// One line in "Anpassen": a pinned card (red −) or one to add (green +).
class _EditRow extends StatelessWidget {
  final PinDef p;
  final bool first, plus;
  final VoidCallback onTap;
  const _EditRow(this.p, {required this.first, required this.plus, required this.onTap});
  @override
  Widget build(BuildContext context) => Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: first ? null : const BoxDecoration(border: Border(top: BorderSide(color: O.line))),
        child: Row(children: [
          if (!plus) ...[
            Dot(O.accentOf(p.tab), size: 8, blink: false),
            const SizedBox(width: 10),
          ],
          Expanded(child: Text(p.name, style: O.body)),
          Text(p.action ? 'Funktion' : 'Statistik', style: O.small),
          const SizedBox(width: 10),
          Semantics(
            button: true,
            label: plus ? '${p.name} anpinnen' : '${p.name} entfernen',
            child: Press(
              onTap: () {
                Buzz.pick();
                onTap();
              },
              child: Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: plus ? O.green : O.red, shape: BoxShape.circle),
                child: Icon(plus ? Icons.add : Icons.remove, size: 18, color: plus ? O.black : O.ink),
              ),
            ),
          ),
          if (!plus) ...[
            const SizedBox(width: 6),
            const Icon(Icons.drag_handle, size: 20, color: O.ink3),
          ],
        ]),
      );
}
