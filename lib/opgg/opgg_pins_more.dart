// Paket 31 (30d, Jonas 10.12.): more cards for the Übersicht, each in the
// form that fits its data (a curve, bars, a ring, boxes), all of one fixed
// size (Jonas: "feste Größe"). Plus the "Training läuft" card that shows on
// its own at the top while a training runs.
//
// Nothing is computed new: values come from the same places as on the tabs.
// A value without data shows "—".

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'opgg_body.dart' show BodyStore;
import 'opgg_charts.dart' show CurvePainter, dashedLine;
import 'opgg_data.dart';
import 'opgg_diary.dart' show dayRecOf, moodOf;
import 'opgg_fitness.dart' show FitSession, FitStore, WPhase;
import 'opgg_focus.dart' show FocusStore;
import 'opgg_food.dart' show allMeals, mealsOn, proteinGoal, sumOf;
import 'opgg_overview.dart' show Energy;
import 'opgg_pins.dart' show PinDef, PinVal;
import 'opgg_routines.dart' show allRoutines, stateOf;
import 'opgg_sleepinsight.dart' show SleepInsights, alertCurvePainter;
import 'opgg_style.dart';
import 'opgg_sync.dart';
import 'opgg_toast.dart';
import 'opgg_training.dart' show HrTracePainter, TrainingTrace, loadTrace;

DateTime _today() {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day);
}

String _key(DateTime d) => '${d.year}-${pad2(d.month)}-${pad2(d.day)}';

/// The last [n] days, oldest first, today last.
List<DateTime> _days(int n) {
  final t = _today();
  return [for (var i = n - 1; i >= 0; i--) DateTime(t.year, t.month, t.day - i)];
}

/// Average of [key] over the 28 days before [day] (Jonas' "usual").
double? _usual(OpggDay d, String key, DateTime day) {
  final pts = d.series[key];
  if (pts == null) return null;
  final from = DateTime(day.year, day.month, day.day - 28).millisecondsSinceEpoch ~/ 1000;
  final to = day.millisecondsSinceEpoch ~/ 1000;
  final vs = [for (final p in pts) if (p.t >= from && p.t < to) p.v];
  return vs.length < 3 ? null : vs.reduce((a, b) => a + b) / vs.length;
}

/// All cards of Paket 31, in tab order.
final List<PinDef> kMorePins = [
  // ── Körper
  PinDef('puls_heute', 'body', 'Puls heute', (app, d) {
    final last = d.hr.lastOrNull?.$2;
    final avg = d.hrAvg(0, 24 * 60);
    return PinVal(last == null ? '—' : '${last.round()}',
        unit: last == null ? '' : 'bpm', sub: avg == null ? 'noch keine Werte' : 'Ø heute ${avg.round()}');
  }, wide: true, graphic: (c, app, d) => _HrToday(d)),
  PinDef('gewicht', 'body', 'Gewicht', (app, d) {
    final l = BodyStore.instance.entries['w'] ?? const [];
    final last = l.lastOrNull;
    final from = _today().subtract(const Duration(days: 30));
    final old = l.where((e) => !e.at.isBefore(from)).firstOrNull;
    final diff = last == null || old == null || old == last ? null : last.v - old.v;
    return PinVal(last == null ? '—' : de(last.v, 1),
        unit: last == null ? '' : 'kg',
        sub: diff == null ? (last == null ? 'noch kein Wert' : wdDm(last.at)) : '${diff >= 0 ? '+' : '−'}${de(diff.abs(), 1)} in 30 Tagen');
  }, graphic: (c, app, d) => const _Weight()),
  PinDef('biomarker', 'body', 'Biomarker', (app, d) => const PinVal(''), graphic: (c, app, d) => _Bio(d)),
  // ── Schlaf
  PinDef('schlaf_woche', 'sleep', 'Schlaf-Woche', (app, d) {
    final vs = [for (final x in _days(7)) d.on('sleep', x)].whereType<double>().toList();
    final e = Energy.of(d);
    return PinVal(vs.isEmpty ? '—' : hMin(vs.reduce((a, b) => a + b) / vs.length),
        unit: vs.isEmpty ? '' : 'Ø', sub: '${e.needIsGoal ? 'Ziel' : 'Bedarf'} ${hMin(e.needMin ?? 480)} · Linie');
  }, wide: true, graphic: (c, app, d) => _SleepWeek(d)),
  PinDef('wachheit', 'sleep', 'Wachheit heute', (app, d) {
    final s = SleepInsights.instance;
    if (!s.loaded) unawaited(s.load(app));
    final a = s.alert;
    return PinVal('',
        sub: a == null
            ? (s.loaded ? 'braucht die letzte Nacht' : 'wird geladen …')
            : 'Tief ${_h(a.troughStartHour)}–${_h(a.troughEndHour)}');
  }, graphic: (c, app, d) => const _Alert()),
  // ── Fitness
  PinDef('letztes_training', 'fitness', 'Letztes Training', (app, d) {
    final s = FitStore.instance.recent.firstOrNull;
    return PinVal(s?.strain == null ? '—' : de(s!.strain!, 1),
        unit: s?.strain == null ? '' : 'Strain',
        sub: s == null ? 'noch keins' : '${wdDm(s.start)} · ${hMin(s.durMin)}');
  }, graphic: (c, app, d) => const _LastTraining()),
  PinDef('trainings_woche', 'fitness', 'Trainings diese Woche', (app, d) {
    final goal = NotionStore.instance.trainingsPerWeek;
    return PinVal('', sub: goal == null ? 'kein Wochenziel in Notion' : 'Ziel ${goal.round()} pro Woche');
  }, graphic: (c, app, d) => const _WeekRing()),
  PinDef('strain_heute', 'fitness', 'Strain heute', (app, d) {
    final v = d.today.strain.value?.toDouble();
    return PinVal(v == null ? '—' : de(v, 1), unit: v == null ? '' : 'von 21', bar: v == null ? null : v / 21,
        sub: 'Belastung über den Tag');
  }),
  // ── Aufgaben, Routinen, Fokus
  PinDef('faellig', 'tasks', 'Heute fällig', (app, d) => const PinVal(''),
      wide: true, graphic: (c, app, d) => const _DueToday()),
  PinDef('serie', 'routines', 'Routinen-Serie', (app, d) {
    final s = _streak();
    return PinVal(s == null ? '—' : '$s', unit: s == null ? '' : (s == 1 ? 'Tag' : 'Tage'), sub: 'letzte 14 Tage');
  }, graphic: (c, app, d) => const _Streak()),
  PinDef('fokus_woche', 'focus', 'Fokus Woche', (app, d) {
    final ms = [for (final x in _days(7)) FocusStore.instance.onDay(x).fold<int>(0, (a, s) => a + s.studiedMs)];
    final sum = ms.fold<int>(0, (a, b) => a + b);
    return PinVal(sum == 0 ? '—' : hMin(sum / 60000), sub: '7 Tage');
  }, graphic: (c, app, d) => const _FocusWeek()),
  // ── Ernährung, Tagebuch
  PinDef('makros', 'nutrition', 'Makros', (app, d) => const PinVal(''), graphic: (c, app, d) => const _Macros()),
  PinDef('stimmung', 'diary', 'Stimmung Woche', (app, d) {
    final m = moodOf(dayRecOf(_today()));
    return PinVal(m == null ? '—' : kMoods[m], sub: 'heute');
  }, graphic: (c, app, d) => const _MoodWeek()),
];

String _h(double h) {
  final m = ((h % 24) * 60).round();
  return '${pad2(m ~/ 60 % 24)}:${pad2(m % 60)}';
}

/// Days in a row (back from today, or from yesterday when today is still
/// open) with at least one routine done; null when nothing was done.
int? _streak() {
  final st = [for (final r in allRoutines()) stateOf(r)];
  if (st.isEmpty) return null;
  bool hit(DateTime x) => st.any((s) => s.doneDays.contains(_key(x)));
  var day = _today();
  if (!hit(day)) day = day.subtract(const Duration(days: 1));
  var n = 0;
  while (hit(day) && n < 366) {
    n++;
    day = DateTime(day.year, day.month, day.day - 1);
  }
  return n == 0 ? null : n;
}

// ── graphics ───────────────────────────────────────────────────────────────

class _HrToday extends StatelessWidget {
  final OpggDay d;
  const _HrToday(this.d);
  @override
  Widget build(BuildContext context) {
    if (d.hr.length < 2) return const SizedBox.shrink();
    final now = DateTime.now();
    final slots = (now.hour * 60 + now.minute) ~/ 5 + 1;
    final vs = List<double?>.filled(slots, null);
    for (final (m, v) in d.hr) {
      final i = m ~/ 5;
      if (i >= 0 && i < slots) vs[i] = v;
    }
    final real = vs.whereType<double>();
    final lo = real.reduce(math.min) - 3, hi = real.reduce(math.max) + 3;
    return CustomPaint(
      size: Size.infinite,
      painter: CurvePainter(values: vs, lo: lo, hi: hi, accent: O.accentOf('body')),
    );
  }
}

class _Weight extends StatelessWidget {
  const _Weight();
  @override
  Widget build(BuildContext context) {
    final from = _today().subtract(const Duration(days: 30));
    final l = <double>[for (final e in BodyStore.instance.entries['w'] ?? const []) if (!e.at.isBefore(from)) e.v];
    if (l.length < 2) return const SizedBox.shrink();
    final lo = l.reduce(math.min), hi = l.reduce(math.max);
    return CustomPaint(
      size: Size.infinite,
      painter: CurvePainter(values: l, lo: lo - .3, hi: hi + .3, accent: O.accentOf('body')),
    );
  }
}

class _Bio extends StatelessWidget {
  final OpggDay d;
  const _Bio(this.d);
  Widget _row(String label, String key, String unit) {
    final r = d.recent(key);
    final u = r == null ? null : _usual(d, key, r.day);
    String arrow = '';
    if (r != null && u != null) {
      arrow = r.v > u * 1.03 ? '↑' : r.v < u * .97 ? '↓' : '→';
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
      SizedBox(width: 74, child: Text(label, style: TextStyle(fontSize: 12, color: O.ink3))),
      Text(r == null ? '—' : '${r.v.round()}',
          style: TextStyle(fontSize: 22, letterSpacing: -0.4, fontWeight: FontWeight.w300, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
      Text(' $unit $arrow', style: TextStyle(fontSize: 12, color: O.ink2)),
      const Spacer(),
      if (u != null)
        Flexible(
          child: Text('üblich ${u.round()}',
              maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: O.ink3)),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) => Column(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [_row('HRV', 'hrv', 'ms'), _row('Ruhepuls', 'resting_hr', 'bpm')],
      );
}

/// Bars per day with an optional dashed goal line; today's bar full colour.
class _BarsPainter extends CustomPainter {
  final List<double?> vs;
  final double? goal;
  final Color color;
  _BarsPainter(this.vs, this.color, {this.goal});
  @override
  void paint(Canvas c, Size size) {
    final hi = math.max(vs.whereType<double>().fold<double>(0, math.max), goal ?? 0) * 1.1;
    if (hi <= 0) return;
    final n = vs.length;
    final gap = 6.0;
    final w = (size.width - gap * (n - 1)) / n;
    for (var i = 0; i < n; i++) {
      final v = vs[i];
      final x = i * (w + gap);
      if (v == null || v <= 0) {
        c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, size.height - 3, w, 3), const Radius.circular(2)),
            Paint()..color = O.dim);
        continue;
      }
      final h = math.max(3.0, v / hi * size.height);
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, size.height - h, w, h), const Radius.circular(3)),
          Paint()..color = i == n - 1 ? color : color.withValues(alpha: .55));
    }
    if (goal != null) {
      dashedLine(c, size.height - goal! / hi * size.height, size.width,
          Paint()
            ..color = O.ink.withValues(alpha: .5)
            ..strokeWidth = 1);
    }
  }

  @override
  bool shouldRepaint(_BarsPainter o) => true;
}

Widget _bars(List<double?> vs, Color color, {double? goal}) => Column(children: [
      Expanded(child: CustomPaint(size: Size.infinite, painter: _BarsPainter(vs, color, goal: goal))),
      const SizedBox(height: 3),
      Row(children: [
        for (final d in _days(vs.length))
          Expanded(
              child: Text(kWd[d.weekday - 1].substring(0, 1),
                  textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: O.ink3))),
      ]),
    ]);

class _SleepWeek extends StatelessWidget {
  final OpggDay d;
  const _SleepWeek(this.d);
  @override
  Widget build(BuildContext context) =>
      _bars([for (final x in _days(7)) d.on('sleep', x)], O.accentOf('sleep'), goal: Energy.of(d).needMin ?? 480);
}

class _FocusWeek extends StatelessWidget {
  const _FocusWeek();
  @override
  Widget build(BuildContext context) => _bars([
        for (final x in _days(7)) FocusStore.instance.onDay(x).fold<int>(0, (a, s) => a + s.studiedMs) / 60000
      ], O.accentOf('focus'));
}

class _Alert extends StatelessWidget {
  const _Alert();
  @override
  Widget build(BuildContext context) {
    final s = SleepInsights.instance;
    final a = s.alert;
    if (a == null) return const SizedBox.shrink();
    return CustomPaint(size: Size.infinite, painter: alertCurvePainter(a, O.tone(O.accentOf('sleep')), s.peakHour));
  }
}

class _LastTraining extends StatefulWidget {
  const _LastTraining();
  @override
  State<_LastTraining> createState() => _LastTrainingState();
}

class _LastTrainingState extends State<_LastTraining> {
  String? _id;
  Future<TrainingTrace>? _f;
  @override
  Widget build(BuildContext context) {
    final FitSession? s = FitStore.instance.recent.firstOrNull;
    if (s == null) return const SizedBox.shrink();
    if (_id != s.id) {
      _id = s.id;
      _f = loadTrace(s);
    }
    return FutureBuilder<TrainingTrace>(
      future: _f,
      builder: (context, snap) {
        final t = snap.data;
        if (t == null || !t.hasHr) return const SizedBox.shrink();
        return CustomPaint(
          size: Size.infinite,
          painter: HrTracePainter(
            from: t.fromS,
            to: t.toS,
            hr: t.hr,
            accent: O.accentOf('fitness'),
            ticks: [for (final x in s.sets) x.at.millisecondsSinceEpoch ~/ 1000],
            maxPts: 60,
          ),
        );
      },
    );
  }
}

/// A ring: [part] of [whole] in [color], the text in the middle.
class _RingPainter extends CustomPainter {
  final double part;
  final Color color;
  _RingPainter(this.part, this.color);
  @override
  void paint(Canvas c, Size size) {
    final r = math.min(size.width, size.height) / 2 - 4;
    final o = size.center(Offset.zero);
    c.drawCircle(o, r, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..color = O.dim);
    if (part > 0) {
      c.drawArc(Rect.fromCircle(center: o, radius: r), -math.pi / 2, 2 * math.pi * part.clamp(0.0, 1.0), false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 6
            ..strokeCap = StrokeCap.round
            ..color = color);
    }
  }

  @override
  bool shouldRepaint(_RingPainter o) => o.part != part || o.color != color;
}

Widget _ring(double? part, Color color, String inner, String label) => Column(children: [
      Expanded(
        child: AspectRatio(
          aspectRatio: 1,
          child: CustomPaint(
            painter: _RingPainter(part ?? 0, color),
            child: Center(
              child: Text(inner,
                  maxLines: 1,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
            ),
          ),
        ),
      ),
      if (label.isNotEmpty) ...[
        const SizedBox(height: 2),
        Text(label, style: TextStyle(fontSize: 11, color: O.ink3)),
      ],
    ]);

class _WeekRing extends StatelessWidget {
  const _WeekRing();
  @override
  Widget build(BuildContext context) {
    final t = _today();
    final monday = t.subtract(Duration(days: t.weekday - 1));
    final n = FitStore.instance.recent.where((s) => !s.start.isBefore(monday)).length;
    final goal = NotionStore.instance.trainingsPerWeek;
    return Row(children: [
      _ring(goal == null || goal <= 0 ? null : n / goal, O.accentOf('fitness'), '$n', ''),
      const SizedBox(width: 12),
      Expanded(
        child: Text(goal == null ? '$n diese Woche' : '$n von ${goal.round()}',
            style: TextStyle(fontSize: 22, letterSpacing: -0.4, fontWeight: FontWeight.w300, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
      ),
    ]);
  }
}

class _Macros extends StatelessWidget {
  const _Macros();
  @override
  Widget build(BuildContext context) {
    final n = NotionStore.instance;
    final ms = mealsOn(allMeals(), _today());
    final c = O.accentOf('nutrition');
    Widget one(String l, double? v, num? g) => Expanded(
        child: _ring(g == null || g <= 0 || v == null ? null : v / g, c, v == null ? '—' : '${v.round()}', l));
    return Row(children: [
      one('Eiweiß', sumOf(ms, (m) => m.protein), proteinGoal()),
      const SizedBox(width: 6),
      one('Kohlenh.', sumOf(ms, (m) => m.carbs), n.carbsGoal),
      const SizedBox(width: 6),
      one('Fett', sumOf(ms, (m) => m.fat), n.fatGoal),
    ]);
  }
}

class _MoodWeek extends StatelessWidget {
  const _MoodWeek();
  @override
  Widget build(BuildContext context) {
    final ms = [for (final x in _days(7)) moodOf(dayRecOf(x))];
    final c = O.accentOf('diary');
    return Column(children: [
      Expanded(
        child: LayoutBuilder(builder: (context, b) {
          return Row(children: [
            for (var i = 0; i < 7; i++)
              Expanded(
                child: Align(
                  alignment: Alignment(0, ms[i] == null ? 1 : 1 - ms[i]! / 2),
                  child: Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                        color: ms[i] == null ? O.dim : (i == 6 ? c : c.withValues(alpha: .6)), shape: BoxShape.circle),
                  ),
                ),
              ),
          ]);
        }),
      ),
      const SizedBox(height: 3),
      Row(children: [
        for (final d in _days(7))
          Expanded(
              child: Text(kWd[d.weekday - 1].substring(0, 1),
                  textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: O.ink3))),
      ]),
    ]);
  }
}

class _Streak extends StatelessWidget {
  const _Streak();
  @override
  Widget build(BuildContext context) {
    final st = [for (final r in allRoutines()) stateOf(r)];
    final c = O.accentOf('routines');
    final days = _days(14);
    double share(DateTime x) =>
        st.isEmpty ? 0 : st.where((s) => s.doneDays.contains(_key(x))).length / st.length;
    Widget row(List<DateTime> ds) => Row(children: [
          for (var i = 0; i < ds.length; i++) ...[
            if (i > 0) const SizedBox(width: 4),
            Expanded(
              child: AspectRatio(
                aspectRatio: 1,
                child: Container(
                  decoration: BoxDecoration(
                    color: share(ds[i]) == 0 ? O.dim : c.withValues(alpha: .35 + .65 * share(ds[i])),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            ),
          ],
        ]);
    return Column(mainAxisAlignment: MainAxisAlignment.end, children: [
      row(days.sublist(0, 7)),
      const SizedBox(height: 4),
      row(days.sublist(7)),
    ]);
  }
}

class _DueToday extends StatelessWidget {
  const _DueToday();
  @override
  Widget build(BuildContext context) {
    final n = NotionStore.instance;
    final end = _today().add(const Duration(days: 1));
    final due = [for (final t in n.tasks) if (t.due != null && t.due!.isBefore(end)) t]
      ..sort((a, b) => a.due!.compareTo(b.due!));
    if (!n.configured || due.isEmpty) {
      return Align(
          alignment: Alignment.topLeft,
          child: Text('Heute ist nichts fällig.', style: TextStyle(fontSize: 13, color: O.ink2)));
    }
    final c = O.accentOf('tasks');
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final t in due.take(3))
        Expanded(
          child: Row(children: [
            Semantics(
              button: true,
              label: '${t.name} abhaken',
              child: Press(
                onTap: () {
                  Buzz.pick();
                  final lists = n.snapshot();
                  final uid = n.completeTask(t);
                  OToast.instance.show('In Notion abgehakt', undo: () => n.undo(uid, lists));
                },
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: c, width: 2)),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
                child: Text(t.name,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15, color: O.ink))),
            if (t.due!.isBefore(_today()))
              Text('überfällig', style: TextStyle(fontSize: 11, color: O.ink3)),
          ]),
        ),
      if (due.length > 3)
        Text('+${due.length - 3} weitere', style: TextStyle(fontSize: 11, color: O.ink3)),
    ]);
  }
}

// ── "Training läuft" ───────────────────────────────────────────────────────

/// Shows on its own at the top of the Übersicht while a training runs:
/// time, sets and the rest countdown. A tap opens Fitness.
class RunningTrainingCard extends StatefulWidget {
  final VoidCallback onOpen;
  const RunningTrainingCard({super.key, required this.onOpen});
  @override
  State<RunningTrainingCard> createState() => _RunningTrainingCardState();
}

class _RunningTrainingCardState extends State<RunningTrainingCard> {
  Timer? _t;
  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && FitStore.instance.workoutId != null) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  String _mmss(int ms) {
    final s = math.max(0, (ms / 1000).ceil());
    return '${s ~/ 60}:${pad2(s % 60)}';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: FitStore.instance,
        builder: (context, _) {
          final f = FitStore.instance;
          if (f.workoutId == null || f.phase == WPhase.idle) return const SizedBox.shrink();
          final c = O.accentOf('fitness');
          final left = f.restLeft;
          final n = f.sets.length;
          final String big;
          final String small;
          if (f.phase == WPhase.paused) {
            big = 'Pause';
            small = 'seit ${_mmss(f.curBreak)}';
          } else if (left != null && left > 0) {
            big = _mmss(left);
            small = 'Satzpause';
          } else if (left != null) {
            big = 'Nächster Satz';
            small = 'Satzpause vorbei';
          } else {
            big = _mmss(f.now - f.startMs);
            small = 'seit dem Start';
          }
          return Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Press(
              onTap: widget.onOpen,
              semanticLabel: 'Training läuft, $big, öffnen',
              child: Container(
                height: textRoom(context, 84),
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                decoration: tileDeco(),
                child: Row(children: [
                  Dot(c, size: 10),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Training läuft · $n ${n == 1 ? 'Satz' : 'Sätze'}',
                              style: TextStyle(fontSize: 13, color: O.ink2)),
                          const SizedBox(height: 2),
                          Text(big,
                              style: TextStyle(
                                  fontSize: 28, letterSpacing: -0.5,
                                  fontWeight: FontWeight.w300,
                                  color: left != null && left <= 0 ? c : O.ink,
                                  fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
                        ]),
                  ),
                  Text(small, style: O.small),
                  const SizedBox(width: 6),
                  Icon(Icons.chevron_right, size: 18, color: O.ink3),
                ]),
              ),
            ),
          );
        },
      );
}
