// Trend cards for the Woche/Monat pages (Paket 12): a soft curve through the
// daily values, the average as a dashed line, the newest (today) as a white
// point, tap a day to read its value. Days without a value are skipped —
// never an imputed value.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'opgg_data.dart';
import 'opgg_glyph.dart';
import 'opgg_style.dart';

class TrendSpec {
  final String key; // getChart key
  final String label;
  final String unit;
  final int dec;
  final double Function(double v) map; // e.g. minutes → hours
  final double? min;
  final double? goal;
  final String? goalLabel;
  final String? tab; // Paket 14: tab the value belongs to (colour + symbol); null = this page's tab
  const TrendSpec(this.key, this.label, this.unit,
      {this.dec = 0, this.map = _id, this.min, this.goal, this.goalLabel, this.tab});
  static double _id(double v) => v;
}

List<DateTime> lastDays(int n) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  return [for (var i = n - 1; i >= 0; i--) today.subtract(Duration(days: i))];
}

List<double?> valuesFor(OpggDay d, TrendSpec s, List<DateTime> days) => [
      for (final day in days)
        if (d.on(s.key, day) case final v?) s.map(v) else null,
    ];

double? avgOf(List<double?> vs) {
  final p = vs.whereType<double>().toList();
  return p.isEmpty ? null : p.reduce((a, b) => a + b) / p.length;
}

class TrendCard extends StatefulWidget {
  final TrendSpec spec;
  final List<DateTime> days;
  final List<double?> values;
  final String? emptyNote; // why there is nothing yet (e.g. baseline learning)
  const TrendCard(
      {super.key,
      required this.spec,
      required this.days,
      required this.values,
      this.emptyNote});
  @override
  State<TrendCard> createState() => _TrendCardState();
}

class _TrendCardState extends State<TrendCard> {
  int? _sel;

  /// Paket 18a, "T": today's value, the Ø of the 6 days before and small
  /// bars of the last 7 days with today in the tab colour (Health "Heute").
  Widget _todayCard(BuildContext context) {
    final s = widget.spec;
    final vals = widget.values;
    final today = vals.isEmpty ? null : vals.last;
    final before = avgOf(vals.length > 1 ? vals.sublist(0, vals.length - 1) : const []);
    final c = s.tab == null ? TabAccent.of(context) : O.accentOf(s.tab!);
    final present = vals.whereType<double>();
    final hi = present.isEmpty ? 1.0 : present.reduce(math.max);
    final lo = math.min(s.min ?? 0, present.isEmpty ? 0.0 : present.reduce(math.min));
    String sub;
    if (today == null) {
      sub = before == null ? (widget.emptyNote ?? 'noch keine Daten') : 'heute noch kein Wert';
    } else if (before == null) {
      sub = 'heute';
    } else {
      final d = today - before;
      sub = 'heute · ${d >= 0 ? '+' : '−'}${de(d.abs(), s.dec)} zum Ø der 6 Tage davor';
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      decoration: tileDeco(),
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ChartTitle(s.label, tab: s.tab),
            const SizedBox(height: 18),
            Text.rich(
              TextSpan(children: [
                TextSpan(
                    text: today == null ? '—' : de(today, s.dec),
                    style: TextStyle(fontSize: 28, letterSpacing: -0.5, fontWeight: FontWeight.w500, color: O.ink)),
                if (today != null)
                  TextSpan(text: ' ${s.unit}', style: TextStyle(fontSize: 13, color: O.ink3)),
              ]),
              style: const TextStyle(fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback),
            ),
            Text(sub, style: O.small),
          ]),
        ),
        SizedBox(
          height: 52,
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (var i = 0; i < vals.length; i++) ...[
              if (i > 0) const SizedBox(width: 4),
              Container(
                width: 7,
                height: vals[i] == null
                    ? 2
                    : (4 + 48 * ((vals[i]! - lo) / (hi - lo == 0 ? 1 : hi - lo)).clamp(0.0, 1.0)),
                decoration: BoxDecoration(
                  color: i == vals.length - 1 ? O.tone(c) : O.gray3,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ]),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.spec;
    // Paket 18a: "T" shows today like Health's "Heute" cards; 6 M. and J
    // one point per week / month (Ø of the days with a value).
    if (kPeriodDays.value == 1) return _todayCard(context);
    var vals = widget.values;
    final List<String> labels, names;
    if (vals.length > 31) {
      final b = bucketize(widget.days, vals, months: widget.days.length > 200);
      vals = b.values;
      labels = b.labels;
      names = b.names;
    } else {
      final n0 = vals.length;
      labels = [
        for (var i = 0; i < n0; i++)
          n0 <= 7
              ? kWd[widget.days[i].weekday - 1]
              : ((n0 - 1 - i) % 7 == 0 ? '${widget.days[i].day}.${widget.days[i].month}.' : ''),
      ];
      names = [for (final d in widget.days) wdDm(d)];
    }
    if (_sel != null && _sel! >= vals.length) _sel = null;
    final present = vals.whereType<double>().toList();
    final avg = avgOf(widget.values);
    final hi = present.isEmpty
        ? 1.0
        : math.max(present.reduce(math.max), s.goal ?? 0) * 1.08;
    final lo = s.min ?? 0;
    final n = vals.length;
    final gap = n <= 7 ? 8.0 : 3.0;
    final sel = _sel;
    final headValue = sel != null
        ? (vals[sel] == null ? '—' : de(vals[sel]!, s.dec))
        : (avg == null ? '—' : de(avg, s.dec));
    final headSub = sel != null
        ? names[sel]
        : (avg == null ? (widget.emptyNote ?? 'noch keine Daten') : 'Ø pro Tag');

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
      decoration: tileDeco(),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              ChartTitle(s.label, tab: s.tab),
              const SizedBox(height: 2),
              Text(headSub, style: O.small),
            ]),
          ),
          Text.rich(
            TextSpan(children: [
              TextSpan(
                  text: headValue,
                  style: TextStyle(fontSize: 22, letterSpacing: -0.4, fontWeight: FontWeight.w500, color: O.ink)),
              if (headValue != '--' && headValue != '—')
                TextSpan(text: ' ${s.unit}', style: TextStyle(fontSize: 13, color: O.ink3)),
            ]),
            style: const TextStyle(fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback),
          ),
        ]),
        const SizedBox(height: 14),
        SizedBox(
          height: 84,
          child: LayoutBuilder(builder: (c, box) {
            final w = box.maxWidth;
            final col = (w - gap * (n - 1)) / n;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (e) {
                final i = (e.localPosition.dx / (col + gap)).floor().clamp(0, n - 1);
                setState(() => _sel = _sel == i ? null : i);
              },
              child: Stack(children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: CurvePainter(
                      values: vals,
                      lo: lo,
                      hi: hi,
                      sel: sel,
                      accent: s.tab == null ? TabAccent.of(context) : O.accentOf(s.tab!), // Paket 11/14
                      avg: avg,
                      goal: s.goal,
                      gap: gap,
                    ),
                  ),
                ),
                if (s.goal != null && (s.goalLabel ?? '').isNotEmpty)
                  Positioned(
                    right: 0,
                    top: (6 + (84 - 9) * (1 - ((s.goal! - lo) / (hi - lo)).clamp(0.0, 1.0)) - 14)
                        .clamp(0.0, 70.0),
                    child: Text(s.goalLabel!, style: TextStyle(fontSize: 11, color: O.ink3)),
                  ),
              ]),
            );
          }),
        ),
        const SizedBox(height: 8),
        Row(children: [
          for (var i = 0; i < n; i++) ...[
            if (i > 0) SizedBox(width: gap),
            Expanded(
              child: Text(
                labels[i],
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.visible,
                softWrap: false,
                style: TextStyle(fontSize: 11, color: O.ink3),
              ),
            ),
          ],
        ]),
      ]),
    );
  }
}

/// Two summary tiles on top of a period page.
class SumTile extends StatelessWidget {
  final String label;
  final String value;
  final String sub;
  final double? bar; // 0..1, optional progress bar
  final double? height;
  const SumTile(this.label, this.value, this.sub, {super.key, this.bar, this.height});
  @override
  Widget build(BuildContext context) => Container(
        // Paket 29c: a fixed height grows with the iPhone text size.
        height: height == null ? null : textRoom(context, height!),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: tileDeco(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: O.small),
            Text(value,
                style: TextStyle(
                    fontSize: 28, letterSpacing: -0.5, fontWeight: FontWeight.w300, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
            if (bar != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: bar!.clamp(0.0, 1.0),
                  minHeight: 6,
                  backgroundColor: O.raised,
                  valueColor: AlwaysStoppedAnimation(O.tone(TabAccent.of(context))), // Paket 14
                ),
              ),
            Text(sub, style: O.small),
          ],
        ),
      );
}

// ── Paket 12: soft curves instead of bars ────────────────────────────────

/// A smooth line through [pts] (x increasing) that never overshoots between
/// two values (monotone cubic, Fritsch–Carlson): a dip stays a dip, a flat
/// stretch stays flat. One point gives an empty path.
Path smoothPath(List<Offset> pts) {
  final path = Path();
  if (pts.isEmpty) return path;
  path.moveTo(pts.first.dx, pts.first.dy);
  final n = pts.length;
  if (n == 1) return path;
  final m = [
    for (var i = 0; i < n - 1; i++)
      (pts[i + 1].dy - pts[i].dy) / math.max(1e-6, pts[i + 1].dx - pts[i].dx)
  ];
  final t = List<double>.filled(n, 0);
  t[0] = m.first;
  t[n - 1] = m.last;
  for (var i = 1; i < n - 1; i++) {
    t[i] = m[i - 1] * m[i] <= 0 ? 0 : (m[i - 1] + m[i]) / 2;
  }
  for (var i = 0; i < n - 1; i++) {
    if (m[i] == 0) {
      t[i] = 0;
      t[i + 1] = 0;
      continue;
    }
    final a = t[i] / m[i], b = t[i + 1] / m[i];
    final s = a * a + b * b;
    if (s > 9) {
      final k = 3 / math.sqrt(s);
      t[i] = k * a * m[i];
      t[i + 1] = k * b * m[i];
    }
  }
  for (var i = 0; i < n - 1; i++) {
    final dx = (pts[i + 1].dx - pts[i].dx) / 3;
    path.cubicTo(pts[i].dx + dx, pts[i].dy + t[i] * dx, pts[i + 1].dx - dx,
        pts[i + 1].dy - t[i + 1] * dx, pts[i + 1].dx, pts[i + 1].dy);
  }
  return path;
}

/// Draws a horizontal dashed line at [y].
void dashedLine(Canvas c, double y, double w, Paint p, {double dash = 4, double gap = 4}) {
  for (var x = 0.0; x < w; x += dash + gap) {
    c.drawLine(Offset(x, y), Offset(math.min(w, x + dash), y), p);
  }
}

/// Soft curve through the values of one slot each (null = no value: skipped,
/// the curve runs from the value before to the value after — nothing made
/// up, every real value gets its point on short ranges). A light fill below,
/// the average as a dashed line, the goal as a second dashed line, the tapped
/// value as a ring in the tab colour, the newest value as a full point (Paket 14:
/// line, fill and points in the tab colour, grey on neutral tabs).
class CurvePainter extends CustomPainter {
  final List<double?> values;
  final double lo, hi;
  final int? sel;
  final Color accent;
  final double? avg, goal;
  final double gap; // space between slots (same as the label row)
  final List<Color?>? dotColors; // e.g. records in the tab colour
  final double top; // room above the highest value (labels, dot)
  CurvePainter({
    required this.values,
    required this.lo,
    required this.hi,
    required this.accent,
    this.sel,
    this.avg,
    this.goal,
    this.gap = 0,
    this.dotColors,
    this.top = 6,
  });

  double _x(int i, double w) {
    final n = values.length;
    final col = (w - gap * (n - 1)) / n;
    return i * (col + gap) + col / 2;
  }

  double _y(double v, double h) =>
      top + (h - top - 3) * (1 - ((v - lo) / (hi - lo == 0 ? 1 : hi - lo)).clamp(0.0, 1.0));

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final tone = O.tone(accent); // Paket 14: curve in the tab colour, not white
    final pts = <Offset>[];
    final idx = <int>[];
    for (var i = 0; i < values.length; i++) {
      final v = values[i];
      if (v == null) continue;
      pts.add(Offset(_x(i, w), _y(v, h)));
      idx.add(i);
    }
    if (goal != null) {
      dashedLine(canvas, _y(goal!, h), w,
          Paint()
            ..color = O.ink3.withValues(alpha: .7)
            ..strokeWidth = 1);
    }
    if (pts.isNotEmpty) {
      final line = smoothPath(pts);
      if (pts.length > 1) {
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
              ..color = sel == null ? tone : tone.withValues(alpha: .55));
      }
      if (avg != null) {
        dashedLine(canvas, _y(avg!, h), w,
            Paint()
              ..color = O.ink.withValues(alpha: .4)
              ..strokeWidth = 1);
      }
      final few = values.length <= 12;
      for (var k = 0; k < pts.length; k++) {
        final i = idx[k];
        final own = dotColors?[i];
        final last = i == values.length - 1;
        if (i == sel) continue;
        if (own != null) {
          // Paket 14: the curve has the tab colour too, so a marked point
          // (record) is bigger and set off by a dark ring.
          canvas.drawCircle(pts[k], 6, Paint()..color = O.gray6);
          canvas.drawCircle(pts[k], 4.5, Paint()..color = own);
        } else if (last || few || pts.length == 1) {
          canvas.drawCircle(pts[k], last ? 3.5 : 2.5,
              Paint()..color = last ? tone : tone.withValues(alpha: .7));
        }
      }
      if (sel != null && values[sel!] != null) {
        final p = Offset(_x(sel!, w), _y(values[sel!]!, h));
        canvas.drawCircle(p, 6, Paint()..color = O.gray6);
        canvas.drawCircle(
            p,
            5,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2.5
              ..color = accent);
      }
    } else if (avg != null) {
      dashedLine(canvas, _y(avg!, h), w,
          Paint()
            ..color = O.ink.withValues(alpha: .4)
            ..strokeWidth = 1);
    }
    // the selected day without a value: a faint marker on the floor
    if (sel != null && values[sel!] == null) {
      canvas.drawCircle(Offset(_x(sel!, w), h - 3), 3, Paint()..color = accent);
    }
  }

  @override
  bool shouldRepaint(CurvePainter o) =>
      o.values != values || o.sel != sel || o.lo != lo || o.hi != hi || o.accent != accent;
}

// ── Paket 14: one "Verlauf" page instead of Woche and Monat ─────────────────

/// Range of the Verlauf pages: 7 or 30 days back from today. Shared by all
/// tabs, so a tab switch keeps what was picked.
final kPeriodDays = ValueNotifier<int>(7);

/// Top of a Verlauf page: the switch "Letzte 7 Tage | Letzte 30 Tage", then
/// the dates of the range and (optionally) the report pen.
class PeriodHead extends StatelessWidget {
  final int n;
  final String? hint;
  final Widget? trailing;
  const PeriodHead(this.n, {super.key, this.hint, this.trailing});
  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Seg(
            labels: [for (final p in kPeriods) p.$1],
            index: math.max(0, kPeriods.indexWhere((p) => p.$2 == n)),
            height: 32,
            onPick: (i) => kPeriodDays.value = kPeriods[i].$2,
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 30,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Row(children: [
                if (n == 1)
                  Text('heute · verglichen mit den 6 Tagen davor', style: TextStyle(fontSize: 12, color: O.ink2))
                else if (hint != null)
                  Text(hint!, style: TextStyle(fontSize: 12, color: O.ink2)),
                const Spacer(),
                ?trailing,
              ]),
            ),
          ),
        ],
      );
}

/// Title of a chart card like Apple Health (Paket 14): the small symbol of the
/// tab the value belongs to, then the name, both in that tab's colour.
/// [tab] null = the tab of the page; values of the Übersicht stay white.
class ChartTitle extends StatelessWidget {
  final String label;
  final String? tab;
  const ChartTitle(this.label, {super.key, this.tab});
  @override
  Widget build(BuildContext context) {
    final id = tab ?? TabAccent.tabOf(context);
    final c = tab == null ? TabAccent.of(context) : O.accentOf(tab!);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Glyph(id, size: 14, color: c),
      const SizedBox(width: 6),
      Flexible(
        child: Text(label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c)),
      ),
    ]);
  }
}

// ── Paket 18a: T · W · M · 6 M. · J ──────────────────────────────────────────

/// The choices of the period bar: label → days (T = 1, shown with the last
/// 7 days for comparison).
const kPeriods = [('T', 1), ('W', 7), ('M', 30), ('6 M.', 182), ('J', 365)];

/// Days a Verlauf page reads for period [n] (T needs the 6 days before).
int periodDataDays(int n) => n == 1 ? 7 : n;

const _kMonths = ['Jan', 'Feb', 'Mär', 'Apr', 'Mai', 'Jun', 'Jul', 'Aug', 'Sep', 'Okt', 'Nov', 'Dez'];
const _kMonthNames = [
  'Januar', 'Februar', 'März', 'April', 'Mai', 'Juni',
  'Juli', 'August', 'September', 'Oktober', 'November', 'Dezember',
];

/// One point per week (ending today) or per calendar month: the Ø of the
/// days with a value; a bucket without any stays empty.
({List<double?> values, List<String> labels, List<String> names}) bucketize(
    List<DateTime> days, List<double?> vals,
    {required bool months}) {
  final groups = <List<int>>[];
  if (months) {
    String? key;
    for (var i = 0; i < days.length; i++) {
      final k = '${days[i].year}-${days[i].month}';
      if (k != key) {
        groups.add([]);
        key = k;
      }
      groups.last.add(i);
    }
  } else {
    // From the end, so the last week ends today.
    for (var end = days.length; end > 0; end -= 7) {
      groups.insert(0, [for (var i = math.max(0, end - 7); i < end; i++) i]);
    }
  }
  final out = <double?>[], labels = <String>[], names = <String>[];
  for (var g = 0; g < groups.length; g++) {
    final idx = groups[g];
    out.add(avgOf([for (final i in idx) vals[i]]));
    final first = days[idx.first], last = days[idx.last];
    if (months) {
      labels.add(_kMonths[first.month - 1].substring(0, 1));
      names.add('${_kMonthNames[first.month - 1]} ${first.year} · Ø pro Tag');
    } else {
      labels.add((groups.length - 1 - g) % 4 == 0 ? '${first.day}.${first.month}.' : '');
      names.add('${first.day}.${first.month}. – ${last.day}.${last.month}. · Ø pro Tag');
    }
  }
  return (values: out, labels: labels, names: names);
}
