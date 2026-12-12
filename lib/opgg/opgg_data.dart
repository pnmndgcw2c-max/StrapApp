// Everything the OPGG screens read, loaded once per sync from the existing
// repository. No computation of metrics here: values come from OpenStrap's
// derivation as-is, and an absent value stays null (rendered "—" / "--").

import '../data/db.dart' show LocalDb;
import '../data/local_repository.dart';
import '../models/payloads.dart';

class OpggDay {
  final TodayData today;

  /// Daily series by metric key (getChart): t = epoch sec of the local day.
  final Map<String, List<TrendPoint>> series;

  /// Today's heart rate in 5-minute buckets: (minute of day, bpm).
  final List<(int, double)> hr;

  /// Most recent night's window (epoch seconds), null when unknown.
  final ({int onset, int wake})? night;

  /// Workouts that touch today (OpenStrap sessions table).
  final List<Map<String, dynamic>> workouts;

  // Paket 28 (F29): OpenStrap's sleep coach, read as-is from the cross-day
  // insights. [baseNeedMin] is the learned personal need (OSD, clamped to
  // 7–9.5 h exactly as OpenStrap uses it as baseline); [tonightNeedMin] is
  // tonight's recommendation = baseline + debt + strain − naps (6–11 h);
  // [debtMin] is OpenStrap's own sleep debt. All null when not known.
  final double? baseNeedMin, tonightNeedMin, debtMin;
  final int? strainBonusMin, napCreditMin;

  const OpggDay(this.today, this.series,
      {this.hr = const [],
      this.night,
      this.workouts = const [],
      this.baseNeedMin,
      this.tonightNeedMin,
      this.debtMin,
      this.strainBonusMin,
      this.napCreditMin});

  /// Average of today's HR buckets between two minutes of the day.
  double? hrAvg(int fromMin, int toMin) {
    var n = 0, sum = 0.0;
    for (final (m, v) in hr) {
      if (m >= fromMin && m <= toMin) {
        n++;
        sum += v;
      }
    }
    return n == 0 ? null : sum / n;
  }

  /// Value of [key] on the local day [day] (midnight), or null.
  double? on(String key, DateTime day) {
    final pts = series[key];
    if (pts == null) return null;
    for (final p in pts) {
      final d = DateTime.fromMillisecondsSinceEpoch(p.t * 1000);
      if (d.year == day.year && d.month == day.month && d.day == day.day) {
        return p.v;
      }
    }
    return null;
  }

  /// Newest value of [key] if it belongs to today or the last [maxAgeDays]
  /// days, with its local day. Used where the Today bundle still withholds a
  /// night that the derive already stored (it waits ~1 h past wake): the value
  /// is the real stored one, shown with its date — never a substitute.
  ({double v, DateTime day})? recent(String key, {int maxAgeDays = 1}) {
    final p = latest(key);
    if (p == null) return null;
    final d = DateTime.fromMillisecondsSinceEpoch(p.t * 1000);
    final now = DateTime.now();
    final age = DateTime(now.year, now.month, now.day)
        .difference(DateTime(d.year, d.month, d.day))
        .inDays;
    if (age < 0 || age > maxAgeDays) return null;
    return (v: p.v, day: DateTime(d.year, d.month, d.day));
  }

  /// Newest point of [key], or null.
  TrendPoint? latest(String key) {
    final pts = series[key];
    if (pts == null || pts.isEmpty) return null;
    return pts.reduce((a, b) => a.t >= b.t ? a : b);
  }
}

/// F23 (b36): OpenStrap's sleep window can start hours before sleep (lying
/// awake in bed: 22:27–11:38 for 8 h 24 min of sleep). The span shown and
/// written to Notion is from the first to the last real sleep instead, read
/// from OpenStrap's own stages ([{t, stage}] points as `getDaySleepV2`
/// gives them, epoch seconds; the last point closes the last segment).
/// Sleep stretches are joined across stage changes; stretches shorter than
/// [minSec] at either end (a short doze) are skipped while a longer one
/// exists. No stages or no sleep → null (the caller keeps the window).
({int onset, int wake})? sleepSpan(Object? hypnogram, {int minSec = 20 * 60}) {
  if (hypnogram is! List) return null;
  final pts = <(int, String)>[
    for (final p in hypnogram)
      if (p is Map && p['t'] is num && p['stage'] != null) ((p['t'] as num).round(), '${p['stage']}'),
  ];
  if (pts.length < 2) return null;
  bool asleep(String s) => s == 'light' || s == 'deep' || s == 'rem' || s == 'nrem';
  final blocks = <(int, int)>[];
  int? from;
  for (var i = 0; i < pts.length - 1; i++) {
    final (t, s) = pts[i];
    final end = pts[i + 1].$1;
    if (asleep(s)) {
      from ??= t;
      if (i == pts.length - 2 || !asleep(pts[i + 1].$2)) {
        blocks.add((from, end));
        from = null;
      }
    } else {
      from = null;
    }
  }
  if (blocks.isEmpty) return null;
  final long = [for (final b in blocks) if (b.$2 - b.$1 >= minSec) b];
  final use = long.isEmpty ? blocks : long;
  final onset = use.first.$1, wake = use.last.$2;
  return wake > onset ? (onset: onset, wake: wake) : null;
}

/// Metric keys understood by `getChart` (see `_trendKey`).
const kSeriesKeys = [
  'recovery', // readiness 0–100
  'hrv', // rmssd ms
  'resting_hr', // bpm
  'sleep', // time asleep, minutes
  'deep', // deep sleep, minutes
  'light',
  'rem',
  'efficiency', // sleep efficiency %
  'stress', // 0–100 (Baevsky SI over the scored night)
  'resp_rate', // breaths/min
  'skin_temp_z', // skin temperature vs. personal norm (z)
  'calories_total', // Paket 16: kcal burned (Grundumsatz + Puls, OpenStrap's estimate)
  'steps', // Paket 22: the band's steps per day
];

/// Today's HR averaged into [bucketSec] buckets, straight from the band's
/// 1 Hz table (worn seconds only) — the database does the averaging.
Future<List<(int, double)>> loadHrBuckets(DateTime day, {int bucketSec = 300}) async {
  final start = DateTime(day.year, day.month, day.day);
  final from = start.millisecondsSinceEpoch ~/ 1000;
  final to = DateTime(day.year, day.month, day.day + 1).millisecondsSinceEpoch ~/ 1000;
  final db = await LocalDb.instance;
  final rows = await db.rawQuery(
      'SELECT (rec_ts - ?) / ? AS b, AVG(hr) AS v FROM decoded_onehz '
      'WHERE rec_ts >= ? AND rec_ts < ? AND hr > 0 GROUP BY b ORDER BY b',
      [from, bucketSec, from, to]);
  return [
    for (final r in rows)
      if (r['v'] != null)
        (((r['b'] as num).toInt() * bucketSec) ~/ 60, (r['v'] as num).toDouble()),
  ];
}

Future<OpggDay> loadOpggDay(LocalRepository? repo) async {
  if (repo == null) return OpggDay(TodayData.fromJson(const {}), const {});
  TodayData today;
  try {
    today = TodayData.fromJson(await repo.getToday());
  } catch (_) {
    today = TodayData.fromJson(const {});
  }
  final series = <String, List<TrendPoint>>{};
  for (final k in kSeriesKeys) {
    try {
      series[k] = ChartSeries.fromJson(await repo.getChart(k)).points;
    } catch (_) {
      series[k] = const [];
    }
  }
  final now = DateTime.now();
  List<(int, double)> hr = const [];
  try {
    hr = await loadHrBuckets(now);
  } catch (_) {}
  ({int onset, int wake})? night;
  try {
    final w = await repo.sleepWindows(days: 2);
    // The newest night (latest wake) wins.
    String? date;
    for (final e in w) {
      final on = (e['onset_ts'] as num?)?.toInt(), wk = (e['wake_ts'] as num?)?.toInt();
      if (on != null && wk != null && (night == null || wk > night.wake)) {
        night = (onset: on, wake: wk);
        date = '${e['date']}';
      }
    }
    // F23: show first to last real sleep, not the whole window in bed.
    if (date != null) {
      final span = sleepSpan((await repo.getDaySleepV2(date))['hypnogram']);
      if (span != null) night = span;
    }
  } catch (_) {}
  // F30/F33: when the newest stored window is an older night (this
  // morning's is not stored yet), take this morning's night from today's
  // stages, so "Puls heute" and the night card show it.
  final mid = DateTime(now.year, now.month, now.day).millisecondsSinceEpoch ~/ 1000;
  if (night == null || night.wake < mid) {
    try {
      final ymd = '${now.year}-${'${now.month}'.padLeft(2, '0')}-${'${now.day}'.padLeft(2, '0')}';
      final span = sleepSpan((await repo.getDaySleepV2(ymd))['hypnogram']);
      if (span != null && span.wake >= mid) night = span;
    } catch (_) {}
  }
  List<Map<String, dynamic>> workouts = const [];
  try {
    final from = DateTime(now.year, now.month, now.day).millisecondsSinceEpoch ~/ 1000;
    workouts = await repo.getSessions(from: from, includeDetected: false);
  } catch (_) {}
  // Paket 28 (F29): the sleep coach from OpenStrap's cross-day insights.
  double? baseNeed, tonight, debt;
  int? strainBonus, napCredit;
  try {
    final ins = await repo.getInsights();
    Map<String, dynamic>? val(Object? e) =>
        e is Map && e['value'] is Map ? (e['value'] as Map).cast<String, dynamic>() : null;
    final sd = val(ins['sleep_debt']);
    final osd = (sd?['osd_hours'] as num?)?.toDouble();
    if (osd != null) baseNeed = osd.clamp(7.0, 9.5).toDouble() * 60;
    final dh = (sd?['debt_hours'] as num?)?.toDouble();
    if (dh != null) debt = dh < 0 ? 0.0 : dh * 60;
    final coach = ins['sleep_coach'];
    if (coach is Map) {
      final ns = (val(coach['need'])?['need_sec'] as num?)?.toDouble();
      if (ns != null) tonight = ns / 60;
      strainBonus = (coach['strain_bonus_min'] as num?)?.round();
      napCredit = (coach['nap_credit_min'] as num?)?.round();
    }
  } catch (_) {}
  return OpggDay(today, series,
      hr: hr,
      night: night,
      workouts: workouts,
      baseNeedMin: baseNeed,
      tonightNeedMin: tonight,
      debtMin: debt,
      strainBonusMin: strainBonus,
      napCreditMin: napCredit);
}
