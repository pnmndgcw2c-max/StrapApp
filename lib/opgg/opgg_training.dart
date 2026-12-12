// Paket 31 (30c, Jonas 10.12.): one training in detail.
//
// "Letzte Trainings" sits on Fitness · Heute; a tap opens the Trainingsansicht:
// the heart-rate curve over the training with a tick for every set and the
// rest after it shaded, the minutes per zone as one bar, Strain, kcal, Ø and
// Max Puls, the three times and the sets per exercise (records in the
// Fitness colour, as everywhere in Fitness).
//
// The curve stays on this iPhone: Delta finds OpenStrap's session by the
// training's time and reads its 1-Hz heart rate. Notion keeps the summary
// (kcal and "Zonen (min)" are new columns, confirmed by Jonas 10.12.).

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../data/db.dart';
import '../state/prefs.dart';
import 'opgg_charts.dart' show smoothPath;
import 'opgg_engine.dart' show LoggedSet;
import 'opgg_fitness.dart' show FitSession, FitStore, exName, fmtKg;
import 'opgg_style.dart';

/// "Z1 12 · Z2 20 · Z3 8" from minutes in Z1..Z5; zones under half a minute
/// are left out, null when there is nothing (no heart rate, nothing made up).
String? zonesText(List<num>? z) {
  if (z == null) return null;
  final parts = [
    for (var i = 0; i < z.length && i < 5; i++)
      if (z[i] >= 0.5) 'Z${i + 1} ${z[i].round()}'
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// Minutes in Z1..Z5 back from [zonesText]; null when the text has none.
List<double>? zonesFromText(String? t) {
  if (t == null) return null;
  final out = List<double>.filled(5, 0);
  var any = false;
  for (final m in RegExp(r'Z([1-5])\s*(\d+(?:[.,]\d+)?)').allMatches(t)) {
    out[int.parse(m.group(1)!) - 1] = double.parse(m.group(2)!.replaceAll(',', '.'));
    any = true;
  }
  return any ? out : null;
}

/// OpenStrap's `zone_min_json` (Z1..Z5 minutes); null when empty or unreadable.
List<double>? zonesFromJson(Object? j) {
  if (j is! String || j.isEmpty) return null;
  try {
    final l = jsonDecode(j);
    if (l is! List || l.isEmpty) return null;
    final out = [for (final v in l.take(5)) v is num ? v.toDouble() : 0.0];
    return out.any((v) => v > 0) ? out : null;
  } catch (_) {
    return null;
  }
}

// The rest-timer length is only needed for the shading, so it stays local.
const _kRestLen = 'opgg.restlen.';
void saveRestLen(String id, int sec) => Prefs.setInt('$_kRestLen$id', sec);
int? restLenOf(String id) {
  final v = Prefs.getInt('$_kRestLen$id', 0);
  return v > 0 ? v : null;
}

/// What the iPhone knows about one training beyond Notion.
class TrainingTrace {
  final int fromS, toS; // window in seconds
  final List<(int, int)> hr; // (second, bpm)
  final double? kcal;
  final List<double>? zones;
  const TrainingTrace(this.fromS, this.toS, this.hr, this.kcal, this.zones);
  bool get hasHr => hr.length >= 2;
}

int _endMs(FitSession s) => s.start.millisecondsSinceEpoch + s.durMin * 60000 + s.breakMs;

/// Finds OpenStrap's session by the training's start (±3 min) and reads its
/// heart rate. Everything stays null/empty when it is not on this iPhone.
Future<TrainingTrace> loadTrace(FitSession s) async {
  final a = s.start.millisecondsSinceEpoch ~/ 1000;
  var b = _endMs(s) ~/ 1000;
  double? kcal;
  List<double>? zones;
  try {
    Map<String, dynamic>? row = await LocalDb.session(s.id);
    if (row == null) {
      final near = await LocalDb.sessionsInRange(a - 180, a + 180);
      if (near.isNotEmpty) {
        near.sort((x, y) => ((x['start_ts'] as num) - a).abs().compareTo(((y['start_ts'] as num) - a).abs()));
        row = near.first;
      }
    }
    if (row != null) {
      final e = row['end_ts'];
      if (e is num && e > a) b = e.toInt();
      final c = row['calories'];
      if (c is num && c > 0) kcal = c.toDouble();
      zones = zonesFromJson(row['zone_min_json']);
    }
  } catch (_) {/* no session: summary only */}
  var hr = <(int, int)>[];
  try {
    final rows = await LocalDb.hrSamplesInRange(a, b);
    hr = [
      for (final r in rows)
        if (r['rec_ts'] is num && r['hr'] is num && (r['hr'] as num) > 0)
          ((r['rec_ts'] as num).toInt(), (r['hr'] as num).round())
    ];
  } catch (_) {}
  return TrainingTrace(a, b, hr, kcal, zones);
}

/// Sets that beat every earlier training of the same exercise (heavier, or
/// more reps without weight). A first time is no record: nothing to beat.
Set<int> recordSets(FitSession s, List<FitSession> all) {
  final out = <int>{};
  final best = <String, double>{};
  for (final o in all) {
    if (!o.start.isBefore(s.start)) continue;
    for (final x in o.sets) {
      final v = x.loadKg ?? x.reps.toDouble();
      final k = '${x.exerciseKey}|${x.loadKg == null}';
      if (v > (best[k] ?? -1)) best[k] = v;
    }
  }
  for (var i = 0; i < s.sets.length; i++) {
    final x = s.sets[i];
    final k = '${x.exerciseKey}|${x.loadKg == null}';
    final v = x.loadKg ?? x.reps.toDouble();
    final b = best[k];
    if (b != null && v > b) {
      out.add(i);
      best[k] = v; // a second set at the same weight is no new record
    }
  }
  return out;
}

String _titleOf(FitSession s) => (s.template ?? '').trim().isEmpty ? 'Training' : s.template!.trim();

// ── Fitness · Heute: "Letzte Trainings" ────────────────────────────────────

class LastTrainings extends StatelessWidget {
  final int count;
  const LastTrainings({super.key, this.count = 5});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: FitStore.instance,
        builder: (context, _) {
          final list = FitStore.instance.recent.take(count).toList();
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SectionHead('Letzte Trainings'),
            const SizedBox(height: 10),
            Container(
              decoration: tileDeco(),
              child: list.isEmpty
                  ? Padding(
                      padding: EdgeInsets.all(14),
                      child: Text('Noch keine Trainings.', style: O.small),
                    )
                  : Column(children: [
                      for (var i = 0; i < list.length; i++) ...[
                        if (i > 0) Divider(height: 1, thickness: 1, color: O.line, indent: 14),
                        _row(context, list[i]),
                      ],
                    ]),
            ),
          ]);
        },
      );

  Widget _row(BuildContext context, FitSession s) {
    final n = s.sets.length;
    final bits = [
      hMin(s.durMin),
      '$n ${n == 1 ? 'Satz' : 'Sätze'}',
      if (s.strain != null) 'Strain ${de(s.strain!, 1)}',
      if (s.pending) 'wartet auf Sync',
    ];
    return Press(
      onTap: () => TrainingView.open(context, s),
      semanticLabel: '${_titleOf(s)}, ${wdDm(s.start)}, öffnen',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_titleOf(s), style: O.body.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text('${wdDm(s.start)} · ${hhmm(s.start)} · ${bits.join(' · ')}', style: O.small),
            ]),
          ),
          Icon(Icons.chevron_right, size: 18, color: O.ink3),
        ]),
      ),
    );
  }
}

// ── Trainingsansicht ───────────────────────────────────────────────────────

class TrainingView extends StatefulWidget {
  final FitSession s;
  const TrainingView(this.s, {super.key});

  static Future<void> open(BuildContext context, FitSession s) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => TrainingView(s)));

  @override
  State<TrainingView> createState() => _TrainingViewState();
}

class _TrainingViewState extends State<TrainingView> {
  late final Future<TrainingTrace> _trace = loadTrace(widget.s);

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final top = MediaQuery.of(context).padding.top;
    return Scaffold(
      backgroundColor: O.black,
      body: TabAccent(
        color: O.fitness,
        child: FutureBuilder<TrainingTrace>(
          future: _trace,
          builder: (context, snap) {
            final t = snap.data;
            return ListView(
              padding: EdgeInsets.fromLTRB(20, top + 8, 20, 40),
              children: [
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(_titleOf(s),
                          style: TextStyle(
                              fontSize: 34, fontWeight: FontWeight.w700, letterSpacing: -0.5, color: O.ink)),
                      const SizedBox(height: 2),
                      Text('${wdDm(s.start)} · ${hhmm(s.start)}–${hhmm(DateTime.fromMillisecondsSinceEpoch(_endMs(s)))}',
                          style: TextStyle(fontSize: 15, color: O.ink2)),
                    ]),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 104,
                    child: OButton('Schließen', primary: false, height: 34, onTap: () => Navigator.of(context).maybePop()),
                  ),
                ]),
                const SizedBox(height: 18),
                const SectionHead('Puls'),
                const SizedBox(height: 10),
                _hrTile(s, t, snap.connectionState != ConnectionState.done),
                const SizedBox(height: 24),
                const SectionHead('Zonen'),
                const SizedBox(height: 10),
                _zonesTile(zonesFromText(s.zones) ?? t?.zones),
                const SizedBox(height: 24),
                const SectionHead('Werte'),
                const SizedBox(height: 10),
                _numbers(s, t),
                const SizedBox(height: 24),
                const SectionHead('Zeiten'),
                const SizedBox(height: 10),
                _times(s),
                const SizedBox(height: 24),
                SectionHead('Sätze', hint: '${s.sets.length}'),
                const SizedBox(height: 10),
                _sets(s),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _hrTile(FitSession s, TrainingTrace? t, bool loading) {
    Widget body;
    if (t == null || !t.hasHr) {
      body = Text(
          loading
              ? 'lädt …'
              : 'Keine Pulskurve auf diesem iPhone. Sie liegt nur auf dem iPhone, mit dem trainiert wurde.',
          style: O.small);
    } else {
      final rest = restLenOf(s.id);
      final ticks = [for (final x in s.sets) x.at.millisecondsSinceEpoch ~/ 1000];
      final lo = t.hr.map((e) => e.$2).reduce(math.min), hi = t.hr.map((e) => e.$2).reduce(math.max);
      body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('$hi', style: TextStyle(fontSize: 11, color: O.ink3, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
          const Spacer(),
          Text('Max $hi · Min $lo', style: TextStyle(fontSize: 11, color: O.ink3)),
        ]),
        const SizedBox(height: 4),
        SizedBox(
          height: 150,
          child: CustomPaint(
            size: Size.infinite,
            painter: HrTracePainter(
              from: t.fromS,
              to: t.toS,
              hr: t.hr,
              ticks: ticks,
              restSec: rest,
              accent: O.fitness,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Row(children: [
          Text(hhmm(DateTime.fromMillisecondsSinceEpoch(t.fromS * 1000)), style: O.small),
          const Spacer(),
          Text(hhmm(DateTime.fromMillisecondsSinceEpoch(t.toS * 1000)), style: O.small),
        ]),
        const SizedBox(height: 8),
        Text(
            ticks.isEmpty
                ? 'Puls während des Trainings.'
                : rest == null
                    ? 'Striche = Sätze.'
                    : 'Striche = Sätze · grau = Satzpause (${rest}s).',
            style: O.small),
      ]);
    }
    return Container(padding: const EdgeInsets.all(14), decoration: tileDeco(), child: body);
  }

  static final _zoneColors = [O.gray2, O.blue, O.green, O.orange, O.red];

  Widget _zonesTile(List<double>? z) {
    if (z == null) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: tileDeco(),
        child: Text('—', style: O.body),
      );
    }
    final total = z.fold<double>(0, (a, b) => a + b);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: tileDeco(),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: SizedBox(
            height: 12,
            child: Row(children: [
              for (var i = 0; i < 5; i++)
                if (z[i] > 0)
                  Expanded(
                    flex: math.max(1, (z[i] / total * 1000).round()),
                    child: Container(color: _zoneColors[i]),
                  ),
            ]),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(spacing: 14, runSpacing: 6, children: [
          for (var i = 0; i < 5; i++)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: _zoneColors[i], shape: BoxShape.circle)),
              const SizedBox(width: 5),
              Text('Z${i + 1} ${z[i].round()} min',
                  style: TextStyle(fontSize: 12, color: O.ink2, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
            ]),
        ]),
      ]),
    );
  }

  Widget _numbers(FitSession s, TrainingTrace? t) {
    final kcal = s.kcal ?? t?.kcal;
    final items = [
      ('Strain', s.strain == null ? '—' : de(s.strain!, 1)),
      ('kcal', kcal == null ? '—' : '${kcal.round()}'),
      ('Ø Puls', s.avgHr == null ? '—' : '${s.avgHr}'),
      ('Max Puls', s.maxHr == null ? '—' : '${s.maxHr}'),
    ];
    return _grid(items);
  }

  Widget _times(FitSession s) {
    final pause = s.hasPause ? s.breakMs / 60000 : null;
    final total = s.durMin + (pause ?? 0);
    return _grid([
      ('Gesamt', hMin(total)),
      ('Satzpausen', s.restMin == null ? '—' : hMin(s.restMin!)),
      ('Pausen', pause == null ? '—' : hMin(pause)),
    ]);
  }

  Widget _grid(List<(String, String)> items) => Row(children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: tileDeco(),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(items[i].$1, style: O.small, maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 4),
                Text(items[i].$2,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 20, letterSpacing: -0.3, fontWeight: FontWeight.w400, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
              ]),
            ),
          ),
        ],
      ]);

  Widget _sets(FitSession s) {
    if (s.sets.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: tileDeco(),
        child: Text('Keine Sätze eingetragen.', style: O.small),
      );
    }
    final rec = recordSets(s, FitStore.instance.recent);
    final order = <String>[];
    final by = <String, List<int>>{};
    for (var i = 0; i < s.sets.length; i++) {
      final k = s.sets[i].exerciseKey;
      if (!by.containsKey(k)) order.add(k);
      (by[k] ??= []).add(i);
    }
    return Container(
      decoration: tileDeco(),
      child: Column(children: [
        for (var j = 0; j < order.length; j++) ...[
          if (j > 0) Divider(height: 1, thickness: 1, color: O.line, indent: 14),
          _exercise(s, order[j], by[order[j]]!, rec),
        ],
        if (rec.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(14, 0, 14, 12),
            child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Orange = neuer Rekord', style: TextStyle(fontSize: 11, color: O.fitness))),
          ),
      ]),
    );
  }

  Widget _exercise(FitSession s, String key, List<int> idx, Set<int> rec) {
    var vol = 0.0;
    var anyKg = false;
    for (final i in idx) {
      final x = s.sets[i];
      if (x.loadKg != null) {
        vol += x.loadKg! * x.reps;
        anyKg = true;
      }
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(exName(key), style: O.body.copyWith(fontWeight: FontWeight.w600))),
          Text(anyKg ? '${de(vol, 0)} kg' : '${idx.length} ${idx.length == 1 ? 'Satz' : 'Sätze'}',
              style: TextStyle(fontSize: 12, color: O.ink2, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
        ]),
        const SizedBox(height: 4),
        Wrap(spacing: 10, runSpacing: 2, children: [
          for (final i in idx)
            Text(_setTxt(s.sets[i]),
                style: TextStyle(
                    fontSize: 13, color: rec.contains(i) ? O.fitness : O.ink2, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
        ]),
      ]),
    );
  }

  String _setTxt(LoggedSet x) => x.loadKg == null ? '${x.reps} Wdh.' : '${fmtKg(x.loadKg)}×${x.reps}';
}

/// Heart rate over a time window: a soft line in the accent colour, a tick at
/// every set and the rest after it shaded grey (only when the rest length is
/// known). Samples are averaged into at most [maxPts] points.
class HrTracePainter extends CustomPainter {
  final int from, to; // seconds
  final List<(int, int)> hr;
  final List<int> ticks; // seconds
  final int? restSec;
  final Color accent;
  final int maxPts;
  final double? nowS; // optional "jetzt" point
  HrTracePainter({
    required this.from,
    required this.to,
    required this.hr,
    required this.accent,
    this.ticks = const [],
    this.restSec,
    this.maxPts = 160,
    this.nowS,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (hr.length < 2 || to <= from) return;
    final w = size.width, h = size.height;
    final span = (to - from).toDouble();
    double x(num s) => ((s - from) / span).clamp(0.0, 1.0) * w;
    // buckets
    final n = math.min(maxPts, hr.length);
    final sum = List<double>.filled(n, 0), cnt = List<int>.filled(n, 0);
    for (final e in hr) {
      final b = (((e.$1 - from) / span) * n).floor().clamp(0, n - 1);
      sum[b] += e.$2;
      cnt[b]++;
    }
    final vals = [for (var i = 0; i < n; i++) if (cnt[i] > 0) (i, sum[i] / cnt[i])];
    if (vals.length < 2) return;
    final lo = vals.map((e) => e.$2).reduce(math.min) - 5, hi = vals.map((e) => e.$2).reduce(math.max) + 5;
    double y(double v) => 4 + (h - 8) * (1 - (v - lo) / (hi - lo == 0 ? 1 : hi - lo));
    // rest shading
    if (restSec != null && ticks.isNotEmpty) {
      final p = Paint()..color = O.ink.withValues(alpha: .07);
      final sorted = [...ticks]..sort();
      for (var i = 0; i < sorted.length; i++) {
        final a = sorted[i];
        var b = a + restSec!;
        if (i + 1 < sorted.length) b = math.min(b, sorted[i + 1]);
        canvas.drawRect(Rect.fromLTRB(x(a), 0, x(b), h), p);
      }
    }
    final pts = [for (final v in vals) Offset((v.$1 + .5) / n * w, y(v.$2))];
    final line = smoothPath(pts);
    final tone = O.tone(accent);
    final fill = Path.from(line)
      ..lineTo(pts.last.dx, h)
      ..lineTo(pts.first.dx, h)
      ..close();
    canvas.drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [tone.withValues(alpha: .22), tone.withValues(alpha: 0)],
          ).createShader(Rect.fromLTWH(0, 0, w, h)));
    canvas.drawPath(
        line,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = tone);
    // set ticks along the floor
    final tp = Paint()
      ..color = O.ink.withValues(alpha: .7)
      ..strokeWidth = 1.5;
    for (final t in ticks) {
      if (t < from || t > to) continue;
      canvas.drawLine(Offset(x(t), h - 8), Offset(x(t), h), tp);
    }
    if (nowS != null && nowS! >= from && nowS! <= to) {
      // the point on the curve nearest to "now"
      final nx = x(nowS!);
      var best = pts.first;
      for (final p in pts) {
        if ((p.dx - nx).abs() < (best.dx - nx).abs()) best = p;
      }
      canvas.drawCircle(best, 6, Paint()..color = O.gray6);
      canvas.drawCircle(best, 4.5, Paint()..color = tone);
    }
  }

  @override
  bool shouldRepaint(HrTracePainter o) => o.hr != hr || o.ticks != ticks || o.from != from || o.to != to;
}
