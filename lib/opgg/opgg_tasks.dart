// Aufgaben: open tasks from Notion with energy and effort, started ones marked
// orange. Tap a task to start it in Fokus, finish it, or open it in Notion.
// New tasks are written straight to Notion (the store).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../state/prefs.dart';

import 'opgg_ai.dart' show RKind, ReportPanel, ReportPen;
import 'opgg_charts.dart';
import 'opgg_focus.dart' show FPhase, FocusStore, finishFocus;
import 'opgg_sleepinsight.dart' show AlertHint;
import 'opgg_style.dart';
import 'opgg_sync.dart';
import 'opgg_toast.dart';

/// Energy level wanted for today's energy score (0–100), or null.
String? wantedLevel(double? energy) => energy == null
    ? null
    : energy >= 70
        ? 'hoch'
        : energy >= 45
            ? 'mittel'
            : 'niedrig';

/// Open tasks ordered for today: overdue/due first, then closest to today's
/// energy, short tasks first when energy is low.
List<OTask> suggest(List<OTask> all, double? energy) {
  final want = wantedLevel(energy);
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  int lvl(String? e) => e == null ? 1 : kEnergies.indexOf(e).clamp(0, 2);
  int eff(String? e) => e == null ? 1 : kEfforts.indexOf(e).clamp(0, 2);
  double score(OTask t) {
    var s = 0.0;
    if (t.due != null) {
      final d = DateTime(t.due!.year, t.due!.month, t.due!.day).difference(today).inDays;
      if (d <= 0) {
        s -= 10; // overdue or today
      } else if (d <= 2) {
        s -= 4;
      }
    }
    if (want != null) s += (lvl(t.energy) - kEnergies.indexOf(want)).abs() * 3;
    if (want == 'niedrig') s += eff(t.effort);
    if (t.started) s -= 1; // finish what was started
    return s;
  }

  final list = [...all]..sort((a, b) => score(a).compareTo(score(b)));
  return list;
}

String dueLabel(DateTime d) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final diff = DateTime(d.year, d.month, d.day).difference(today).inDays;
  if (diff < 0) return 'überfällig';
  if (diff == 0) return 'heute';
  if (diff == 1) return 'morgen';
  return wdDm(d);
}

/// Effort points and rough minutes (shared with the stats below).
int effortPoints(String? e) => switch (e) { 'kurz' => 1, 'lang' => 3, _ => 2 };
int effortMinutes(String? e) => switch (e) { 'kurz' => 20, 'lang' => 150, _ => 60 };

/// Highest task energy that fits today's energy (null = unknown → all fit).
int? energyCap(double? energy) => energy == null ? null : kEnergies.indexOf(wantedLevel(energy)!);

bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

class TasksPage extends StatefulWidget {
  final double? energy;
  final void Function(OTask) onStart;
  final VoidCallback onSettings, onFocus;
  const TasksPage(
      {super.key,
      this.energy,
      required this.onStart,
      required this.onSettings,
      required this.onFocus});
  @override
  State<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends State<TasksPage> {
  Timer? _tick;

  // ── Paket 28: views (Woche · Bereich · Status · Alle) ──
  static const _kView = 'opgg_tasks_view';
  int _view = Prefs.getInt(_kView, 0).clamp(0, 3);
  String? _filter; // Alle: one area, null = all
  final Set<String> _openAreas = {'Uni'};

  static const _noArea = 'Ohne Bereich';
  static String _areaOf(OTask t) => t.area ?? _noArea;

  /// One colour (Jonas, 08.12.): the areas are three shades of the tab colour.
  Color _shade(BuildContext context, String area) {
    final ac = O.tone(TabAccent.of(context));
    return switch (area) {
      'Uni' => ac,
      'Arbeit' => ac.withValues(alpha: .6),
      'Privat' => ac.withValues(alpha: .32),
      _ => O.ink3,
    };
  }

  List<String> _areaNames(List<OTask> ts) {
    final out = <String>['Uni', 'Arbeit', 'Privat'];
    for (final t in ts) {
      final a = _areaOf(t);
      if (!out.contains(a)) out.add(a);
    }
    return out;
  }

  int _mins(List<OTask> ts) => ts.fold<int>(0, (a, t) => a + effortMinutes(t.effort));

  Widget _chip(BuildContext context, OTask t) => GestureDetector(
        onTap: () => _actions(context, t),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 200, minHeight: 30),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(color: O.raised, borderRadius: BorderRadius.circular(999)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(color: _shade(context, _areaOf(t)), shape: BoxShape.circle)),
            const SizedBox(width: 6),
            Flexible(
                child: Text(t.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: O.ink2))),
          ]),
        ),
      );

  /// Woche: overdue, today and the next six days, each with the effort due
  /// that day as a bar (line at 3 h, above it in the tab colour) and the
  /// tasks as chips; tasks without a date at the end.
  Widget _week(BuildContext context, List<OTask> open) {
    final ac = O.tone(TabAccent.of(context));
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    DateTime? day(OTask t) => t.due == null ? null : DateTime(t.due!.year, t.due!.month, t.due!.day);
    final rows = <(String, List<OTask>, bool)>[
      ('Überfällig', [for (final t in open) if (day(t) != null && day(t)!.isBefore(today)) t], true),
      for (var i = 0; i < 7; i++)
        (
          i == 0 ? 'Heute' : (i == 1 ? 'Morgen' : wdDm(today.add(Duration(days: i)))),
          [for (final t in open) if (day(t) == today.add(Duration(days: i))) t],
          false,
        ),
      ('Ohne Datum', [for (final t in open) if (t.due == null) t], false),
    ];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      decoration: tileDeco(),
      child: Column(children: [
        for (var i = 0; i < rows.length; i++)
          if (!(rows[i].$2.isEmpty && (i == 0 || i == rows.length - 1)))
            Container(
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                  border: i == 0 || (i == 1 && rows[0].$2.isEmpty)
                      ? null
                      : Border(top: BorderSide(color: O.line))),
              child: Builder(builder: (context) {
                final (label, ts, hot) = rows[i];
                final m = _mins(ts);
                final strong = hot || m > 180;
                return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    SizedBox(
                        width: 84,
                        child: Text(label,
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight: i <= 1 ? FontWeight.w600 : FontWeight.w400,
                                color: hot ? ac : O.ink))),
                    Expanded(
                      child: LayoutBuilder(builder: (c, box) {
                        final w = box.maxWidth;
                        return SizedBox(
                          height: 14,
                          child: Stack(alignment: Alignment.centerLeft, children: [
                            Container(
                                height: 8,
                                decoration:
                                    BoxDecoration(color: O.raised, borderRadius: BorderRadius.circular(4))),
                            Container(
                                width: w * (m / 240).clamp(0.0, 1.0),
                                height: 8,
                                decoration: BoxDecoration(
                                    color: strong ? ac : O.ink3, borderRadius: BorderRadius.circular(4))),
                            Positioned(left: w * .75, child: Container(width: 1, height: 14, color: O.ink3)),
                          ]),
                        );
                      }),
                    ),
                    SizedBox(
                        width: 70,
                        child: Text(ts.isEmpty ? '—' : '${ts.length} · ${hMin(m)}',
                            textAlign: TextAlign.right,
                            style: TextStyle(fontSize: 12, color: O.ink2, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback))),
                  ]),
                  if (ts.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsets.only(left: 84),
                      child: Wrap(spacing: 6, runSpacing: 6, children: [for (final t in ts) _chip(context, t)]),
                    ),
                  ],
                ]);
              }),
            ),
      ]),
    );
  }

  /// Bereich: one card per area with what is open, the effort and how much
  /// of this week's tasks are done; tapping it opens its tasks.
  Widget _areas(BuildContext context, List<OTask> open,
      Widget Function(List<OTask>, String, {bool dimOthers}) list) {
    final n = NotionStore.instance;
    final now = DateTime.now();
    final monday = DateTime(now.year, now.month, now.day).subtract(Duration(days: now.weekday - 1));
    final names = _areaNames(open);
    return Column(children: [
      for (final a in names)
        Builder(builder: (context) {
          final ts = [for (final t in open) if (_areaOf(t) == a) t];
          final doneWeek = [
            for (final t in n.done)
              if (_areaOf(t) == a && t.doneAt != null && !t.doneAt!.isBefore(monday)) t
          ];
          if (ts.isEmpty && doneWeek.isEmpty && !const ['Uni', 'Arbeit', 'Privat'].contains(a)) {
            return const SizedBox.shrink();
          }
          final total = ts.length + doneWeek.length;
          final isOpen = _openAreas.contains(a);
          final c = _shade(context, a);
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Press(
                onTap: () => setState(() => isOpen ? _openAreas.remove(a) : _openAreas.add(a)),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: tileDeco(),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Container(width: 10, height: 10, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
                      const SizedBox(width: 10),
                      Expanded(
                          child: Text(a,
                              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: O.ink))),
                      Text(ts.isEmpty ? 'nichts offen' : '${ts.length} offen · ~${hMin(_mins(ts))}',
                          style: TextStyle(fontSize: 13, color: O.ink2)),
                      const SizedBox(width: 6),
                      Icon(isOpen ? Icons.expand_less : Icons.expand_more, size: 18, color: O.ink3),
                    ]),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: total == 0 ? 0 : doneWeek.length / total,
                        minHeight: 6,
                        backgroundColor: O.raised,
                        valueColor: AlwaysStoppedAnimation(c),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(total == 0 ? 'diese Woche noch nichts' : '${doneWeek.length} von $total diese Woche erledigt',
                        style: O.small),
                  ]),
                ),
              ),
              if (isOpen && ts.isNotEmpty) ...[
                const SizedBox(height: 6),
                list(ts, ''),
              ],
            ]),
          );
        }),
    ]);
  }

  /// Status: Offen · Angefangen · Erledigt (heute) as columns to swipe.
  Widget _status(BuildContext context, List<OTask> open, List<OTask> doneToday) {
    final ac = O.tone(TabAccent.of(context));
    final cols = <(String, Color, List<OTask>)>[
      ('Offen', O.ink3, [for (final t in open) if (!t.started) t]),
      ('Angefangen', ac, [for (final t in open) if (t.started) t]),
      ('Erledigt heute', O.ink2, doneToday),
    ];
    String meta(OTask t) => [
          _areaOf(t),
          if (t.due != null) dueLabel(t.due!),
          if (t.focusMin > 0) '${hMin(t.focusMin)} getrackt',
        ].join(' · ');
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final (name, c, ts) in cols)
            Container(
              width: 250,
              margin: const EdgeInsets.only(right: 10),
              padding: const EdgeInsets.all(12),
              decoration: tileDeco(),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Container(width: 8, height: 8, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text(name,
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: O.ink))),
                  Text('${ts.length}', style: O.small),
                ]),
                const SizedBox(height: 8),
                if (ts.isEmpty) Text('—', style: O.small),
                for (final t in ts.take(12))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Press(
                      onTap: () => _actions(context, t),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                        decoration: BoxDecoration(color: O.raised, borderRadius: BorderRadius.circular(12)),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(t.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 15, color: O.ink)),
                          const SizedBox(height: 4),
                          Text(meta(t), style: O.small),
                          if (t.started && t.progress > 0) ...[
                            const SizedBox(height: 6),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(2),
                              child: LinearProgressIndicator(
                                value: t.progress / 100,
                                minHeight: 4,
                                backgroundColor: O.tile,
                                valueColor: AlwaysStoppedAnimation(ac),
                              ),
                            ),
                          ],
                        ]),
                      ),
                    ),
                  ),
                if (ts.length > 12) Text('+ ${ts.length - 12} weitere', style: O.small),
              ]),
            ),
        ]),
      ),
      const SizedBox(height: 6),
      Text('Wischen für weitere Spalten · Antippen öffnet die Aufgabe', style: O.small),
    ]);
  }

  /// Alle: filter by area.
  Widget _filterChips(List<OTask> open) {
    final names = [null, ..._areaNames(open)];
    return Wrap(spacing: 6, runSpacing: 6, children: [
      for (final a in names)
        GestureDetector(
          onTap: () => setState(() => _filter = a),
          child: Container(
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            decoration: BoxDecoration(
                color: _filter == a ? O.sel : O.raised, borderRadius: BorderRadius.circular(999)),
            child: Text(a ?? 'Alle',
                style: TextStyle(fontSize: 13, color: _filter == a ? O.ink : O.ink2)),
          ),
        ),
    ]);
  }

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && FocusStore.instance.phase != FPhase.idle) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = NotionStore.instance;
    final f = FocusStore.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([n, f]),
      builder: (context, _) {
        if (!n.configured) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.check_box_outlined, size: 40, color: O.ink3),
                const SizedBox(height: 14),
                Text('Notion verbinden',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: O.ink)),
                const SizedBox(height: 6),
                Text('Deine Aufgaben kommen aus Notion. Einmal verbinden, '
                    'dann legt Phylax die Tabellen selbst an.',
                    textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: O.ink3)),
                const SizedBox(height: 18),
                SizedBox(width: 240, child: OButton('Einrichten', onTap: widget.onSettings, height: 46)),
              ]),
            ),
          );
        }
        final now = DateTime.now();
        final cap = energyCap(widget.energy);
        final open = suggest(n.tasks, widget.energy);
        final doneToday = [for (final t in n.done) if (t.doneAt != null && _sameDay(t.doneAt!, now)) t];
        bool fits(OTask t) => cap == null || (t.energy == null ? 1 : kEnergies.indexOf(t.energy!)) <= cap;
        // Paket 18b (Jonas, 05.12.): no switch any more — "Passt jetzt" on
        // top, every open task below (done today at the end).
        final fitting = [for (final t in open) if (fits(t)) t];
        final all = [...open, ...doneToday];
        final openMin = open.fold<int>(0, (a, t) => a + effortMinutes(t.effort));
        final points = doneToday.fold<int>(0, (a, t) => a + effortPoints(t.effort));
        final running = f.phase != FPhase.idle && f.taskId != null
            ? (open.where((t) => t.id == f.taskId).firstOrNull)
            : null;

        Widget list(List<OTask> shown, String empty, {bool dimOthers = false}) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
              decoration: tileDeco(),
              child: shown.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Text(empty, style: O.small),
                    )
                  : Column(children: [
                      for (var i = 0; i < shown.length; i++)
                        TaskRow(
                          shown[i],
                          first: i == 0,
                          done: doneToday.contains(shown[i]),
                          dim: dimOthers && !fits(shown[i]),
                          running: running?.id == shown[i].id,
                          onToggle: () => _toggle(shown[i], doneToday.contains(shown[i])),
                          onTap: () => _actions(context, shown[i]),
                        ),
                    ]),
            );

        return ListView(
          padding: pagePad(context),
          children: [
            Row(children: [
              Expanded(child: _Tile('Offen', '${open.length}', '~${hMin(openMin)} Aufwand')),
              const SizedBox(width: 12),
              Expanded(child: _Tile('Heute erledigt', '${doneToday.length}', '$points Aufwandspunkte')),
            ]),
            if (running != null) ...[
              const SizedBox(height: 16),
              _RunCard(task: running, onFocus: widget.onFocus),
            ],
            const SizedBox(height: 16),
            Row(children: [
              Text(
                  widget.energy == null
                      ? 'PASST JETZT · ENERGIE NOCH UNBEKANNT'
                      : 'PASST ZU ENERGIE ${widget.energy!.round()}',
                  style: O.label),
              const Spacer(),
              Text('aus Notion', style: O.small),
            ]),
            // Paket 25: when today is low or high, from the alertness forecast.
            const AlertHint(),
            const SizedBox(height: 8),
            // Paket 28: at most three on top, the rest lives in the views.
            list(fitting.take(3).toList(), 'Gerade passt keine offene Aufgabe zur Energie.'),
            const SizedBox(height: 16),
            Row(children: [
              Text('ANSICHT', style: O.label),
              const Spacer(),
              Text('${open.length} offen', style: O.small),
            ]),
            const SizedBox(height: 8),
            // Paket 28: views instead of the one long list.
            Seg(
                labels: const ['Woche', 'Bereich', 'Status', 'Alle'],
                index: _view,
                onPick: (i) {
                  Buzz.pick();
                  Prefs.setInt(_kView, i);
                  setState(() => _view = i);
                }),
            const SizedBox(height: 10),
            switch (_view) {
              0 => _week(context, open),
              1 => _areas(context, open, list),
              2 => _status(context, open, doneToday),
              _ => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  _filterChips(open),
                  const SizedBox(height: 8),
                  list([for (final t in all) if (_filter == null || _areaOf(t) == _filter) t],
                      'Keine offenen Aufgaben. Mit + neue anlegen.',
                      dimOthers: true),
                ]),
            },
            const SizedBox(height: 16),
            OButton('+ Neue Aufgabe', height: 48, onTap: () => _add(context)),
          ],
        );
      },
    );
  }

  void _toggle(OTask t, bool isDone) {
    Buzz.done(); // Paket 29d: abhaken
    final n = NotionStore.instance;
    if (isDone) {
      // Paket 10: un-ticking is a write too – 10 s Rückgängig.
      final lists = n.snapshot();
      final uid = n.reopenTask(t);
      OToast.instance.show('Wieder offen · an Notion', undo: () => n.undo(uid, lists));
      return;
    }
    final lists = n.snapshot();
    final uid = n.completeTask(t);
    OToast.instance.show('In Notion abgehakt', undo: () => n.undo(uid, lists));
  }

  Future<void> _actions(BuildContext context, OTask t) async {
    final r = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: O.tile,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(t.name, style: O.body, textAlign: TextAlign.center),
            const SizedBox(height: 4),
            Text(
                [
                  if (t.energy != null) 'Energie ${t.energy}',
                  if (t.effort != null) t.effort!,
                  if (t.progress > 0) '${t.progress} %',
                  if (t.focusMin > 0) '${hMin(t.focusMin)} fokussiert',
                ].join(' · '),
                textAlign: TextAlign.center,
                style: O.small),
            const SizedBox(height: 16),
            OButton('In Fokus starten',
                height: 48, accent: TabAccent.of(context), onTap: () => Navigator.of(c).pop('start')),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                  child: OButton('Erledigt',
                      primary: false, height: 46, onTap: () => Navigator.of(c).pop('done'))),
              const SizedBox(width: 8),
              Expanded(
                  child: OButton('In Notion',
                      primary: false, height: 46, onTap: () => Navigator.of(c).pop('open'))),
            ]),
          ]),
        ),
      ),
    );
    switch (r) {
      case 'start':
        widget.onStart(t);
      case 'done':
        final n = NotionStore.instance;
        final lists = n.snapshot();
        final uid = n.completeTask(t);
        OToast.instance.show('In Notion abgehakt', undo: () => n.undo(uid, lists));
      case 'open':
        if (t.url != null) {
          await launchUrl(Uri.parse(t.url!), mode: LaunchMode.externalApplication);
        }
    }
  }

  Future<void> _add(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: O.tile,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      // Paket 14: the sheet keeps the tab colour (buttons).
      builder: (c) => TabAccent(
          color: TabAccent.of(context), tab: TabAccent.tabOf(context), child: const _AddTask()),
    );
  }
}

/// Task row (mockup): checkbox, title, meta, effort dots + level + tracked
/// time, progress bar. Tapping the row opens the actions.
class TaskRow extends StatelessWidget {
  final OTask t;
  final bool first, done, dim, running;
  final VoidCallback onToggle, onTap;
  const TaskRow(this.t,
      {super.key,
      required this.first,
      required this.done,
      required this.dim,
      required this.running,
      required this.onToggle,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    final pts = effortPoints(t.effort);
    final prog = done ? 100 : t.progress;
    // Paket 11: due today or overdue → marked in the tasks colour (was red).
    final overdue = !done && t.due != null && const ['überfällig', 'heute'].contains(dueLabel(t.due!));
    final meta = [
      t.area ?? 'Aufgabe',
      if (t.due != null) 'fällig ${dueLabel(t.due!)}',
      '~${hMin(effortMinutes(t.effort))}',
    ].join(' · ');
    final tracked = [
      if (prog > 0 && !done) '$prog %',
      if (t.focusMin > 0) '${hMin(t.focusMin)} getrackt',
    ].join(' · ');
    return Press(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: first ? null : BoxDecoration(border: Border(top: BorderSide(color: O.line))),
        child: Row(children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onToggle,
            child: SizedBox(
              width: 32,
              height: 44,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    color: done ? O.tone(TabAccent.of(context)) : null, // Paket 14
                    border: done ? null : Border.all(color: O.ink3, width: 1.5),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: done ? Icon(Icons.check, size: 14, color: O.ink) : null,
                ),
              ),
            ),
          ),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: Text(t.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: done ? O.muted : (dim ? O.ink3 : O.ink),
                          decoration: done ? TextDecoration.lineThrough : null)),
                ),
                if (running) ...[const SizedBox(width: 8), Dot(O.green)],
                if (!running && t.started && !done) ...[const SizedBox(width: 8), Dot(O.orange)],
              ]),
              const SizedBox(height: 4),
              Text(meta, style: TextStyle(fontSize: 12, color: overdue ? O.brown : O.ink3)),
              const SizedBox(height: 4),
              Row(children: [
                for (var k = 1; k <= 3; k++)
                  Container(
                    width: 6,
                    height: 6,
                    margin: const EdgeInsets.only(right: 3),
                    decoration: BoxDecoration(
                        color: k <= pts ? O.tone(TabAccent.of(context)) : O.dim, shape: BoxShape.circle),
                  ),
                const SizedBox(width: 5),
                if (t.energy != null)
                  Text(t.energy!.toUpperCase(),
                      style: TextStyle(
                          fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: .5, color: O.ink2)),
                if (tracked.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(tracked,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: O.ink3, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
                  ),
                ],
              ]),
              if (prog > 0 && !done) ...[
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: prog / 100,
                    minHeight: 4,
                    backgroundColor: O.raised,
                    valueColor: AlwaysStoppedAnimation(O.tone(TabAccent.of(context))), // Paket 14
                  ),
                ),
              ],
            ]),
          ),
        ]),
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  final String label, value, sub;
  const _Tile(this.label, this.value, this.sub);
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: tileDeco(),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: O.small),
          const SizedBox(height: 4),
          Text(value,
              style: TextStyle(
                  fontSize: 22, letterSpacing: -0.4, fontWeight: FontWeight.w500, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
          const SizedBox(height: 4),
          Text(sub, style: O.small),
        ]),
      );
}

/// The task currently in focus (mockup): state, total tracked time,
/// "Zum Fokus" and "Beenden" (asks for the progress).
class _RunCard extends StatelessWidget {
  final OTask task;
  final VoidCallback onFocus;
  const _RunCard({required this.task, required this.onFocus});
  @override
  Widget build(BuildContext context) {
    final f = FocusStore.instance;
    final paused = f.phase == FPhase.paused;
    final totalS = task.focusMin * 60 + f.studied ~/ 1000;
    final clock = '${pad2(totalS ~/ 3600)}:${pad2(totalS % 3600 ~/ 60)}:${pad2(totalS % 60)}';
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
      decoration: wellDeco(),
      child: Column(children: [
        Row(children: [
          Container(
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 11),
            decoration: BoxDecoration(color: O.pill, borderRadius: BorderRadius.circular(999)),
            child: Row(children: [
              Dot(paused ? O.orange : O.green),
              const SizedBox(width: 7),
              Text(paused ? 'Pause' : 'Im Fokus',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: O.ink2)),
            ]),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(task.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: O.ink2)),
          ),
        ]),
        const SizedBox(height: 8),
        Text(clock,
            style: TextStyle(
                fontSize: 48, letterSpacing: -1.0, fontWeight: FontWeight.w300, height: 1, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
        const SizedBox(height: 8),
        Text(
            '${paused ? 'Pause' : 'Im Fokus'} · '
            '${task.progress > 0 ? '${task.progress} % · ' : ''}geschätzt ~${hMin(effortMinutes(task.effort))}',
            style: O.small),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: OButton('Zum Fokus', primary: false, height: 48, onTap: onFocus)),
          const SizedBox(width: 10),
          Expanded(child: OButton('Beenden', height: 48, onTap: () => finishFocus(context))),
        ]),
      ]),
    );
  }
}

class _AddTask extends StatefulWidget {
  const _AddTask();
  @override
  State<_AddTask> createState() => _AddTaskState();
}

class _AddTaskState extends State<_AddTask> {
  final _name = TextEditingController();
  int _energy = 1, _effort = 0, _area = -1, _due = 0; // due: 0 none, 1 today, 2 tomorrow, 3 picked
  DateTime? _picked;
  bool _busy = false;
  String? _err;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Widget _row(String label, Widget child) => Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: O.label),
          const SizedBox(height: 6),
          child,
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 18, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Neue Aufgabe', style: O.body, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          TextField(
            controller: _name,
            autofocus: true,
            style: TextStyle(color: O.ink, fontSize: 17),
            cursorColor: O.ink,
            decoration: InputDecoration(
              hintText: 'Was ist zu tun?',
              hintStyle: TextStyle(color: O.ink3),
              filled: true,
              fillColor: O.well,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
            ),
          ),
          _row('ENERGIE',
              Seg(labels: kEnergies, index: _energy, onPick: (i) => setState(() => _energy = i), height: 34)),
          _row('AUFWAND',
              Seg(labels: kEfforts, index: _effort, onPick: (i) => setState(() => _effort = i), height: 34)),
          _row(
              'BEREICH',
              Seg(
                  labels: const ['–', ...kAreas],
                  index: _area + 1,
                  onPick: (i) => setState(() => _area = i - 1),
                  height: 34)),
          _row(
              'FÄLLIG',
              Seg(
                  labels: ['–', 'heute', 'morgen', _picked == null ? 'Datum' : wdDm(_picked!)],
                  index: _due,
                  onPick: (i) async {
                    if (i == 3) {
                      final d = await showDatePicker(
                        context: context,
                        firstDate: now,
                        lastDate: now.add(const Duration(days: 365)),
                        initialDate: _picked ?? now.add(const Duration(days: 2)),
                      );
                      if (d == null) return;
                      _picked = d;
                    }
                    setState(() => _due = i);
                  },
                  height: 34)),
          if (_err != null) ...[
            const SizedBox(height: 12),
            Text(_err!, style: TextStyle(fontSize: 12, color: O.red), textAlign: TextAlign.center),
          ],
          const SizedBox(height: 16),
          OButton(_busy ? 'Speichere …' : 'Anlegen', height: 50, onTap: _busy ? null : _save),
        ]),
      ),
    );
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _err = 'Bitte einen Namen eingeben');
      return;
    }
    final now = DateTime.now();
    final due = switch (_due) {
      1 => now,
      2 => now.add(const Duration(days: 1)),
      3 => _picked,
      _ => null,
    };
    setState(() {
      _busy = true;
      _err = null;
    });
    final r = await NotionStore.instance.createTask(
      name: name,
      energy: kEnergies[_energy],
      effort: kEfforts[_effort],
      area: _area < 0 ? null : kAreas[_area],
      due: due,
    );
    if (!mounted) return;
    final id = r.id;
    if (id != null) {
      Navigator.of(context).pop();
      OToast.instance.show('Aufgabe angelegt · in Notion',
          undo: () => NotionStore.instance.trashTask(id));
    } else {
      setState(() {
        _busy = false;
        _err = r.err;
      });
    }
  }
}

// ── Woche / Monat ─────────────────────────────────────────────────────────────


class TasksPeriod extends StatelessWidget {
  final int n;
  const TasksPeriod({super.key, required this.n});

  static bool _same(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  @override
  Widget build(BuildContext context) {
    final store = NotionStore.instance;
    final focus = FocusStore.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([store, focus]),
      builder: (context, _) {
        final days = lastDays(periodDataDays(n));
        final first = days.first;
        final done = [
          for (final t in store.done)
            if (t.doneAt != null && !t.doneAt!.isBefore(first)) t
        ];
        List<double?> perDay(double Function(List<OTask>) f) => [
              for (final d in days)
                () {
                  final v = f([for (final t in done) if (_same(t.doneAt!, d)) t]);
                  return v == 0 ? null : v;
                }(),
            ];
        final count = perDay((l) => l.length.toDouble());
        final points = perDay((l) => l.fold<double>(0, (a, t) => a + effortPoints(t.effort)));
        final hours = [
          for (final d in days)
            () {
              final ms = focus
                  .onDay(d)
                  .where((s) => s.taskId != null)
                  .fold<int>(0, (a, s) => a + s.studiedMs);
              return ms == 0 ? null : ms / 3600000;
            }(),
        ];
        final total = done.length;
        final pts = points.whereType<double>().fold<double>(0, (a, b) => a + b);
        // Estimate vs real: only finished tasks with an effort and tracked time.
        final rated = [for (final t in done) if (t.effort != null && t.focusMin > 0) t];
        final est = rated.fold<int>(0, (a, t) => a + effortMinutes(t.effort));
        final real = rated.fold<int>(0, (a, t) => a + t.focusMin);
        final dev = est == 0 ? null : ((real - est) / est * 100).round();

        return ListView(
          padding: pagePad(context),
          children: [
            PeriodHead(n,
                hint: '${wdDm(days.first)} – ${wdDm(days.last)}',
                trailing: n == 7 ? const ReportPen(RKind.tasksWeek) : n == 30 ? const ReportPen(RKind.tasksMonth) : null),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                  child: SumTile('Erledigt', total == 0 ? '—' : '$total',
                      total == 0 ? 'noch keine' : '${pts.round()} Aufwandspunkte',
                      height: 118)),
              const SizedBox(width: 8),
              Expanded(
                  child: SumTile(
                      'Schätzung vs. echt',
                      dev == null ? '—' : '${dev >= 0 ? '+' : '−'}${dev.abs()} %',
                      dev == null
                          ? 'braucht erledigte Aufgaben mit Fokuszeit'
                          : dev >= 0
                              ? 'länger als geschätzt'
                              : 'schneller als geschätzt',
                      height: 118)),
            ]),
            if (n == 7 || n == 30) ReportPanel(n == 7 ? RKind.tasksWeek : RKind.tasksMonth),
            // Paket 28: by area, punctuality and focus per area (mockup).
            const SizedBox(height: 12),
            _AreaDays(days: days, done: done),
            const SizedBox(height: 12),
            _Punctual(done: done),
            const SizedBox(height: 12),
            _FocusByArea(days: days),
            const SizedBox(height: 12),
            TrendCard(
                spec: const TrendSpec('done', 'Erledigte Aufgaben', ''),
                days: days,
                values: count,
                emptyNote: 'noch nichts erledigt'),
            const SizedBox(height: 12),
            TrendCard(
                spec: const TrendSpec('points', 'Aufwandspunkte', 'P'),
                days: days,
                values: points,
                emptyNote: 'kurz 1 · mittel 2 · lang 3'),
            const SizedBox(height: 12),
            TrendCard(
                spec: const TrendSpec('taskh', 'Zeit an Aufgaben', 'h', dec: 1),
                days: days,
                values: hours,
                emptyNote: 'noch keine Fokuszeit an Aufgaben'),
          ],
        );
      },
    );
  }
}

// ── Paket 28: Verlauf by area (one colour: three shades of the tab colour) ──

const _kAreas = ['Uni', 'Arbeit', 'Privat'];

Color _areaShade(BuildContext context, String? area) {
  final ac = O.tone(TabAccent.of(context));
  return switch (area) {
    'Uni' => ac,
    'Arbeit' => ac.withValues(alpha: .6),
    'Privat' => ac.withValues(alpha: .32),
    _ => O.ink3,
  };
}

Widget _legend(BuildContext context, List<String?> areas) => Wrap(spacing: 14, runSpacing: 6, children: [
      for (final a in areas)
        Row(mainAxisSize: MainAxisSize.min, children: [
          Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: _areaShade(context, a), borderRadius: BorderRadius.circular(2))),
          const SizedBox(width: 6),
          Text(a ?? 'Ohne Bereich', style: TextStyle(fontSize: 12, color: O.ink2)),
        ]),
    ]);

/// Erledigt je Tag, stacked by area; tapping a day lists its tasks. Over a
/// month the days become totals per area (columns would be too thin).
class _AreaDays extends StatefulWidget {
  final List<DateTime> days;
  final List<OTask> done;
  const _AreaDays({required this.days, required this.done});
  @override
  State<_AreaDays> createState() => _AreaDaysState();
}

class _AreaDaysState extends State<_AreaDays> {
  int? _sel;
  static bool _same(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

  @override
  Widget build(BuildContext context) {
    final days = widget.days, done = widget.done;
    final areas = <String?>[..._kAreas, if (done.any((t) => !_kAreas.contains(t.area))) null];
    String? key(OTask t) => _kAreas.contains(t.area) ? t.area : null;
    final perDay = [for (final d in days) [for (final t in done) if (_same(t.doneAt!, d)) t]];
    final maxN = perDay.fold<int>(0, (a, l) => l.length > a ? l.length : a);
    final daily = days.length <= 31;
    final sel = (_sel != null && _sel! < perDay.length) ? _sel : (perDay.isEmpty ? null : perDay.length - 1);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: tileDeco(),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Erledigt je Bereich', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: O.ink)),
        const SizedBox(height: 2),
        Text(daily ? 'je Tag, gestapelt · Antippen zeigt die Aufgaben' : 'im Zeitraum', style: O.small),
        const SizedBox(height: 10),
        _legend(context, areas),
        const SizedBox(height: 12),
        if (done.isEmpty)
          Text('noch nichts erledigt', style: O.small)
        else if (daily) ...[
          SizedBox(
            height: 130,
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              for (var i = 0; i < days.length; i++)
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _sel = i),
                    child: Opacity(
                      opacity: sel == i ? 1 : .55,
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: days.length > 14 ? 1 : 4),
                        child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                          if (days.length <= 14 && perDay[i].isNotEmpty)
                            Text('${perDay[i].length}', style: TextStyle(fontSize: 11, color: O.ink2)),
                          for (final a in areas.reversed)
                            if (perDay[i].where((t) => key(t) == a).isNotEmpty)
                              Container(
                                height: 96 * perDay[i].where((t) => key(t) == a).length / maxN,
                                margin: const EdgeInsets.only(top: 2),
                                decoration: BoxDecoration(
                                    color: _areaShade(context, a), borderRadius: BorderRadius.circular(3)),
                              ),
                        ]),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
          if (days.length <= 14) ...[
            const SizedBox(height: 6),
            Row(children: [
              for (final d in days)
                Expanded(
                    child: Text(kWd[d.weekday - 1],
                        textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: O.ink3))),
            ]),
          ],
          if (sel != null) ...[
            const SizedBox(height: 10),
            Container(height: 1, color: O.line),
            const SizedBox(height: 8),
            Text(
                perDay[sel].isEmpty
                    ? '${wdDm(days[sel])}: nichts erledigt'
                    : '${wdDm(days[sel])}: ${perDay[sel].map((t) => t.name).join(', ')}',
                style: TextStyle(fontSize: 13, color: O.ink2)),
          ],
        ] else
          for (final a in areas)
            _bar(context, a ?? 'Ohne Bereich', done.where((t) => key(t) == a).length,
                done.length, '${done.where((t) => key(t) == a).length}', _areaShade(context, a)),
      ]),
    );
  }
}

Widget _bar(BuildContext context, String label, num v, num max, String text, Color c) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text(label, style: TextStyle(fontSize: 15, color: O.ink))),
          Text(text, style: TextStyle(fontSize: 15, color: O.ink2, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
        ]),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(5),
          child: LinearProgressIndicator(
            value: max == 0 ? 0 : (v / max).clamp(0.0, 1.0).toDouble(),
            minHeight: 10,
            backgroundColor: O.raised,
            valueColor: AlwaysStoppedAnimation(c),
          ),
        ),
      ]),
    );

/// When tasks with a due date were finished: earlier, on the day, too late.
class _Punctual extends StatelessWidget {
  final List<OTask> done;
  const _Punctual({required this.done});
  @override
  Widget build(BuildContext context) {
    final ac = O.tone(TabAccent.of(context));
    int early = 0, onDay = 0, late = 0;
    for (final t in done) {
      if (t.due == null || t.doneAt == null) continue;
      final due = DateTime(t.due!.year, t.due!.month, t.due!.day);
      final at = DateTime(t.doneAt!.year, t.doneAt!.month, t.doneAt!.day);
      if (at.isBefore(due)) {
        early++;
      } else if (at == due) {
        onDay++;
      } else {
        late++;
      }
    }
    final n = early + onDay + late;
    final parts = [(early, ac, 'früher'), (onDay, ac.withValues(alpha: .6), 'am Tag'), (late, O.raised, 'zu spät')];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: tileDeco(),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
              child: Text('Pünktlichkeit',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: O.ink))),
          Text(n == 0 ? '—' : '${((early + onDay) / n * 100).round()} % pünktlich',
              style: TextStyle(fontSize: 13, color: O.ink2)),
        ]),
        const SizedBox(height: 2),
        Text('erledigte Aufgaben mit Fälligkeit', style: O.small),
        const SizedBox(height: 10),
        if (n == 0)
          Text('noch keine erledigte Aufgabe mit Datum', style: O.small)
        else ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              height: 26,
              child: Row(children: [
                for (final (v, c, _) in parts)
                  if (v > 0) Expanded(flex: v, child: Container(color: c)),
              ]),
            ),
          ),
          const SizedBox(height: 8),
          Row(children: [
            for (final (v, _, label) in parts)
              Expanded(
                  child: Text('$v $label', style: TextStyle(fontSize: 12, color: O.ink2))),
          ]),
        ],
      ]),
    );
  }
}

/// Focus time on tasks, per area of the task.
class _FocusByArea extends StatelessWidget {
  final List<DateTime> days;
  const _FocusByArea({required this.days});
  @override
  Widget build(BuildContext context) {
    final store = NotionStore.instance;
    final areaById = {for (final t in [...store.tasks, ...store.done]) t.id: t.area};
    final ms = <String?, int>{};
    for (final d in days) {
      for (final s in FocusStore.instance.onDay(d)) {
        if (s.taskId == null) continue;
        final a = areaById[s.taskId];
        final k = _kAreas.contains(a) ? a : null;
        ms[k] = (ms[k] ?? 0) + s.studiedMs;
      }
    }
    final total = ms.values.fold<int>(0, (a, b) => a + b);
    final maxV = ms.values.fold<int>(0, (a, b) => b > a ? b : a);
    final areas = <String?>[..._kAreas, if (ms.containsKey(null)) null];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: tileDeco(),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Fokuszeit je Bereich', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: O.ink)),
        const SizedBox(height: 2),
        Text(total == 0 ? 'noch keine Fokuszeit an Aufgaben' : 'gesamt ${hMin(total / 60000)}', style: O.small),
        if (total > 0) ...[
          const SizedBox(height: 12),
          for (final a in areas)
            _bar(context, a ?? 'Ohne Bereich', ms[a] ?? 0, maxV,
                (ms[a] ?? 0) == 0 ? '—' : hMin((ms[a] ?? 0) / 60000), _areaShade(context, a)),
        ],
      ]),
    );
  }
}
