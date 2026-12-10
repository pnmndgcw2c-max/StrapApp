// Paket 23 (Jonas, 06.12.): Schlaf "Heute" gets what OpenStrap already knows
// about the night, without KI:
//
// - "Was war anders?": OpenStrap's rough-night check (resting pulse, HRV,
//   pulse dip, skin temperature against Jonas' own last 28 nights, from 7
//   nights on) and its nightly sweep "Was sich verändert hat" (from 14 days
//   on). Both name WHICH values moved, never a cause; no colours for good/bad.
// - "Wachheit heute": OpenStrap's forecast (MIND-11) from last night as a
//   shape over the day, with its low and high. No numbers: the curve has none.
//
// Nothing is recomputed here: the functions are OpenStrap's own
// (`roughNightSignCount`, `collectSweepSeries`/`sweepFindings`,
// `alertnessForecast`); Delta only picks German texts and draws.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:openstrap_analytics/onehz.dart' as ana;
import 'package:provider/provider.dart';

import '../ai/briefing_engine.dart' show collectSweepSeries;
import '../ai/nightly_sweep.dart' show kSweepMinHistory, sweepFindings;
import '../data/day_label.dart';
import '../data/db.dart';
import '../l10n/app_localizations.dart' show AppLocalizations, lookupAppLocalizations;
import '../l10n/sweep_text.dart' show sweepText;
import '../state/app_state.dart';
import 'opgg_engine.dart' show envValue, kRoughNightMinNights, lateTrainingEnd, roughNightSignCount;
import 'opgg_ai.dart' show RKind, ReportPanel, ReportPen;
import 'opgg_charts.dart' show smoothPath;
import 'opgg_data.dart';
import 'opgg_style.dart';

/// German texts whatever the phone's language is (Delta is German only).
final AppLocalizations _de = lookupAppLocalizations(const Locale('de'));

class SleepFinding {
  final String text;
  final bool high;
  const SleepFinding(this.text, this.high);
}

class SleepInsights extends ChangeNotifier {
  SleepInsights._();
  static final SleepInsights instance = SleepInsights._();

  bool loaded = false;
  String? day; // 'YYYY-MM-DD' of the morning the night ended

  /// Rough night: null = too few nights yet (fewer than 7).
  int? signs;
  List<String> moved = const [];
  List<String> knows = const [];
  int nights = 0; // nights behind the check

  /// What changed (sweep): findings, and how much history there was.
  List<SleepFinding> changed = const [];
  int history = 0;
  bool hadDay = false;

  /// Today's alertness forecast, null when last night is missing.
  ana.AlertnessForecast? alert;
  bool alertAssumedPhase = false;

  DateTime? _at;
  bool _busy = false;

  bool get rough => (signs ?? 0) >= 2;

  /// Loads at most every 10 minutes unless [force].
  Future<void> load(AppState app, {bool force = false}) async {
    final repo = app.repo;
    if (repo == null || _busy) return;
    if (!force && _at != null && DateTime.now().difference(_at!) < const Duration(minutes: 10)) return;
    _busy = true;
    _at = DateTime.now();
    try {
      final now = DateTime.now();
      final today = dayLabelOf(now);
      final from = dayLabelOf(now.subtract(const Duration(days: 70)));

      // ── rough night (measured nights only, like OpenStrap's own card) ──
      final imported = await LocalDb.importedDates();
      final series = <String, Map<String, double>>{};
      for (final key in const ['rhr', 'rmssd', 'dip_pct', 'skin_temp_z']) {
        series[key] = {
          for (final r in await LocalDb.metricSeries(key, from: from))
            if (r['date'] is String && r['value'] is num && !imported.contains(r['date']))
              r['date'] as String: (r['value'] as num).toDouble(),
        };
      }
      final rhrDays = series['rhr']!.keys.where((d) => d.compareTo(today) <= 0).toList()..sort();
      final d = rhrDays.isEmpty ? null : rhrDays.last;
      day = d;
      nights = d == null ? 0 : rhrDays.where((x) => x.compareTo(d) < 0).length;
      final counted = d == null ? null : roughNightSignCount(d, series, l: _de);
      signs = counted?.signs;
      moved = counted?.moved ?? const [];
      final k = <String>[];
      Map<String, dynamic> insights = const {};
      try {
        insights = await repo.getInsights();
      } catch (_) {}
      if (d != null && counted != null && counted.signs > 0) {
        try {
          final dd = DateTime.parse(d);
          final late = lateTrainingEnd(
              d,
              await LocalDb.sessionsInRange(DateTime(dd.year, dd.month, dd.day - 1).millisecondsSinceEpoch ~/ 1000,
                  dd.millisecondsSinceEpoch ~/ 1000));
          if (late != null) k.add(_de.roughNightLateTraining(hhmm(late)));
        } catch (_) {}
        final recent = insights['recent'];
        if (recent is List && recent.any((r) => r is Map && r['date'] == d && r['illness'] == true)) {
          k.add(_de.roughNightIllness);
        }
        if (counted.tempMoved) k.add(_de.roughNightWarmRoom);
      }
      knows = k;

      // ── what changed (OpenStrap's nightly sweep, for that day) ──
      if (d != null) {
        final sw = await collectSweepSeries(repo, DateTime.parse(d));
        history = sw.fold(0, (a, s) => math.max(a, s.history.length));
        hadDay = sw.isNotEmpty;
        changed = [for (final f in sweepFindings(sw)) SleepFinding(sweepText(_de, f.text), f.high)];
      } else {
        history = 0;
        hadDay = false;
        changed = const [];
      }

      // ── alertness today (last night only; abstains without it) ──
      Map<String, dynamic> night = const {};
      try {
        night = await repo.getDaySleepV2(today);
      } catch (_) {}
      final wake = (night['wake_ts'] as num?)?.round();
      final wakeAt = wake == null ? null : DateTime.fromMillisecondsSinceEpoch(wake * 1000);
      final wakeLocal = wakeAt != null && dayLabelOf(wakeAt) == today ? wakeAt : null;
      final tst = wakeLocal == null ? null : (night['duration_min'] as num?)?.toDouble();
      final phase = (envValue(insights['circadian_cosinor'])?['acrophase_hours'] as num?)?.toDouble();
      alertAssumedPhase = phase == null;
      alert = ana
          .alertnessForecast(
            wakeLocalHour: wakeLocal == null ? null : wakeLocal.hour + wakeLocal.minute / 60.0,
            sleepDurationHours: tst == null ? null : tst / 60.0,
            circadianAcrophaseHours: phase,
          )
          .value;
    } catch (_) {
      // A failed read shows "—", never a guess.
    } finally {
      loaded = true;
      _busy = false;
      notifyListeners();
    }
  }

  /// The hour of the highest point of the forecast, null without one.
  double? get peakHour {
    final a = alert;
    if (a == null || a.shape.isEmpty) return null;
    var best = 0;
    for (var i = 1; i < a.shape.length; i++) {
      if (a.shape[i] > a.shape[best]) best = i;
    }
    return a.startHour + best * a.stepHours;
  }

  /// One-line summary for the closed card.
  String get summary {
    if (!loaded) return 'wird geladen …';
    if (signs == null) return 'Noch zu wenige Nächte (ab $kRoughNightMinNights)';
    if (rough) return 'Die Nacht war schwerer als deine üblichen';
    if (changed.isNotEmpty) return '${changed.length} ${changed.length == 1 ? 'Wert weicht' : 'Werte weichen'} ab';
    return 'Nichts auffällig';
  }

  /// Lines for the KI sleep report (Paket 23); "—" where nothing is known.
  List<(String, String)> aiLines() => [
        (
          'Prüfung „schwere Nacht“ (gegen die eigenen letzten 28 Nächte)',
          signs == null
              ? '—'
              : rough
                  ? 'schwerer als üblich: ${moved.join('; ')}'
                  : moved.isEmpty
                      ? 'im üblichen Rahmen'
                      : 'im üblichen Rahmen, nur ${moved.join('; ')}'
        ),
        ('Was OpenStrap dazu weiß', knows.isEmpty ? '—' : knows.join(' ')),
        (
          'Was sich verändert hat (gegen die eigenen Tage)',
          !hadDay || history < kSweepMinHistory
              ? '—'
              : changed.isEmpty
                  ? 'nichts auffällig'
                  : [for (final f in changed) f.text].join(' | ')
        ),
      ];

  List<(String, String)> aiTodayLines() => [
        (
          'Wachheit heute (Vorhersage aus der letzten Nacht)',
          alert == null
              ? '—'
              : 'Tief etwa ${_clock(alert!.troughStartHour)}–${_clock(alert!.troughEndHour)}'
                  '${peakHour == null ? '' : ', Hoch etwa ${_clock(peakHour!)}'}'
        ),
      ];
}

String _clock(double h) {
  final m = ((h % 24) * 60).round() % (24 * 60);
  return '${m ~/ 60}:${pad2(m % 60)}';
}

// ── "Was war anders?" ────────────────────────────────────────────────────────

class WhatDifferentCard extends StatefulWidget {
  final OpggDay day;
  const WhatDifferentCard({super.key, required this.day});
  @override
  State<WhatDifferentCard> createState() => _WhatDifferentCardState();
}

class _WhatDifferentCardState extends State<WhatDifferentCard> {
  bool _open = false;

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(SleepInsights.instance.load(app)));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: SleepInsights.instance,
        builder: (context, _) {
          final s = SleepInsights.instance;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Container(
              decoration: wellDeco(),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Press(
                  onTap: () => setState(() => _open = !_open),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          const Text('Was war anders?', style: O.body),
                          const SizedBox(height: 2),
                          Text(s.summary, style: O.small),
                        ]),
                      ),
                      Icon(_open ? Icons.expand_less : Icons.expand_more, size: 20, color: O.ink3),
                    ]),
                  ),
                ),
                AnimatedSize(
                  duration: reducedMotion(context) ? Duration.zero : const Duration(milliseconds: 280),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: !_open
                      ? const SizedBox(width: double.infinity)
                      : Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                          child: _body(s),
                        ),
                ),
              ]),
            ),
          ]);
        },
      );

  Widget _body(SleepInsights s) {
    final night = s.day == null ? null : DateTime.tryParse(s.day!);
    final txt = TextStyle(fontSize: 15, color: O.ink, height: 1.45);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Divider(height: 1, thickness: 1, color: O.line),
      const SizedBox(height: 12),
      Text(night == null ? 'NACHT' : 'NACHT AUF ${wdDm(night).toUpperCase()}', style: O.label),
      const SizedBox(height: 6),
      if (s.signs == null)
        Text(
            'Dafür braucht es mindestens $kRoughNightMinNights Nächte mit Ruhepuls und HRV. '
            'Bisher: ${s.nights}.',
            style: txt)
      else if (s.rough) ...[
        Text('Die Nacht war schwerer als deine üblichen. Abgewichen:', style: txt),
        for (final m in s.moved) _bullet(m),
      ] else if (s.moved.isNotEmpty) ...[
        Text('Im Rahmen deiner üblichen Nächte. Nur ein Wert wich ab:', style: txt),
        for (final m in s.moved) _bullet(m),
      ] else
        Text('Im Rahmen deiner üblichen Nächte. Ruhepuls, HRV, Puls-Abfall und Hauttemperatur lagen wie sonst.',
            style: txt),
      for (final k in s.knows) ...[const SizedBox(height: 8), Text(k, style: O.small)],
      const SizedBox(height: 16),
      const Text('WAS SICH VERÄNDERT HAT', style: O.label),
      const SizedBox(height: 6),
      if (!s.hadDay)
        Text('Für diesen Tag gibt es noch keine Werte.', style: txt)
      else if (s.changed.isEmpty && s.history < kSweepMinHistory)
        Text('Dafür braucht es mindestens $kSweepMinHistory Tage. Bisher: ${s.history}.', style: txt)
      else if (s.changed.isEmpty)
        Text('Nichts auffällig. Alle Werte lagen in deinem üblichen Bereich.', style: txt)
      else
        for (final f in s.changed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(f.high ? Icons.arrow_upward : Icons.arrow_downward, size: 16, color: O.ink3),
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(f.text, style: txt)),
            ]),
          ),
      const SizedBox(height: 12),
      const Text(
          'Verglichen mit deinen eigenen letzten Nächten und Tagen. OpenStrap nennt, was abwich, keine Ursache und keine Diagnose.',
          style: TextStyle(fontSize: 11, color: O.ink3, height: 1.4)),
    ]);
  }

  Widget _bullet(String t) => Padding(
        padding: const EdgeInsets.only(top: 4, left: 2),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('·  ', style: TextStyle(fontSize: 15, color: O.ink3)),
          Expanded(
              child: Text(t.isEmpty ? t : t[0].toUpperCase() + t.substring(1),
                  style: const TextStyle(fontSize: 15, color: O.ink, height: 1.45))),
        ]),
      );
}

/// Head of the report block on Schlaf "Heute": pen + panel (KI sleep report).
class SleepReportHead extends StatelessWidget {
  final OpggDay day;
  const SleepReportHead({super.key, required this.day});
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SectionHead('BERICHT', trailing: ReportPen(RKind.sleep, day: day)),
        const ReportPanel(RKind.sleep),
      ]);
}

// ── "Wachheit heute" ─────────────────────────────────────────────────────────

class AlertnessCard extends StatelessWidget {
  const AlertnessCard({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: SleepInsights.instance,
        builder: (context, _) {
          final s = SleepInsights.instance;
          final a = s.alert;
          final accent = TabAccent.of(context);
          return Container(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            decoration: wellDeco(),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('Wachheit heute', style: O.body),
              const SizedBox(height: 2),
              Text(
                  a == null
                      ? (s.loaded ? 'Braucht die letzte Nacht vom Band.' : 'wird geladen …')
                      : 'Tief etwa ${_clock(a.troughStartHour)}–${_clock(a.troughEndHour)}'
                          '${s.peakHour == null ? '' : ' · Hoch etwa ${_clock(s.peakHour!)}'}',
                  style: O.small),
              if (a != null) ...[
                const SizedBox(height: 12),
                SizedBox(
                  height: 90,
                  child: CustomPaint(
                    size: Size.infinite,
                    painter: _AlertPainter(a, O.tone(accent), s.peakHour),
                  ),
                ),
                const SizedBox(height: 4),
                Row(children: [
                  Text(_clock(a.startHour), style: O.small),
                  const Spacer(),
                  Text(_clock(a.startHour + (a.shape.length - 1) * a.stepHours / 2), style: O.small),
                  const Spacer(),
                  Text(_clock(a.startHour + (a.shape.length - 1) * a.stepHours), style: O.small),
                ]),
                const SizedBox(height: 10),
                Text(
                    'Eine Vorhersage aus der letzten Nacht, keine Messung. Nickerchen und Kaffee fließen nicht ein.'
                    '${s.alertAssumedPhase ? ' Deine innere Uhr kennt OpenStrap noch nicht, daher gilt ein Durchschnitt.' : ''}',
                    style: const TextStyle(fontSize: 11, color: O.ink3, height: 1.4)),
              ],
            ]),
          );
        },
      );
}

class _AlertPainter extends CustomPainter {
  final ana.AlertnessForecast a;
  final Color color;
  final double? peak;
  _AlertPainter(this.a, this.color, this.peak);

  @override
  void paint(Canvas c, Size size) {
    final n = a.shape.length;
    if (n < 2) return;
    final span = (n - 1) * a.stepHours;
    double x(double h) => ((h - a.startHour) / span).clamp(0.0, 1.0) * size.width;
    final lo = a.shape.reduce(math.min), hi = a.shape.reduce(math.max);
    double y(double v) => hi == lo ? size.height / 2 : 6 + (1 - (v - lo) / (hi - lo)) * (size.height - 12);

    // The low window, as a soft band.
    c.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTRB(x(a.troughStartHour), 0, x(a.troughEndHour), size.height), const Radius.circular(6)),
      Paint()..color = O.line,
    );
    final pts = [for (var i = 0; i < n; i++) Offset(i / (n - 1) * size.width, y(a.shape[i]))];
    c.drawPath(
      smoothPath(pts),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round,
    );
    // Now.
    final now = DateTime.now();
    var h = now.hour + now.minute / 60.0;
    if (h < a.startHour) h += 24;
    if (h <= a.startHour + span) {
      final i = ((h - a.startHour) / a.stepHours).round().clamp(0, n - 1);
      c.drawCircle(Offset(x(h), y(a.shape[i])), 4.5, Paint()..color = O.ink);
    }
  }

  @override
  bool shouldRepaint(covariant _AlertPainter o) => o.a != a || o.color != color;
}

/// Paket 25: the hint above the task suggestions, from today's alertness
/// forecast. Null when there is nothing useful left to say for [nowHour]
/// (hours since midnight, e.g. 14.5 = 14:30).
String? alertTip(double troughStart, double troughEnd, double? peak, double nowHour) {
  if (nowHour >= troughStart && nowHour < troughEnd) {
    return 'Tief bis ca. ${_clock(troughEnd)} – eher leichte Aufgaben';
  }
  if (peak != null && nowHour < peak && peak - nowHour <= 3) {
    return 'Hoch um ca. ${_clock(peak)} – gut für Schweres';
  }
  if (nowHour < troughStart && troughStart - nowHour <= 3) {
    return 'Tief ab ca. ${_clock(troughStart)} – Schweres lieber vorher';
  }
  if (peak != null && nowHour < peak) {
    return 'Hoch um ca. ${_clock(peak)} – gut für Schweres';
  }
  return null;
}

/// Paket 25: one line on the Aufgaben tab under "Passt zu Energie".
class AlertHint extends StatefulWidget {
  const AlertHint({super.key});
  @override
  State<AlertHint> createState() => _AlertHintState();
}

class _AlertHintState extends State<AlertHint> {
  @override
  void initState() {
    super.initState();
    // Loads at most every 10 minutes; the Schlaf tab may already have.
    SleepInsights.instance.load(context.read<AppState>());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: SleepInsights.instance,
        builder: (context, _) {
          final s = SleepInsights.instance;
          final a = s.alert;
          if (a == null) return const SizedBox.shrink();
          final now = DateTime.now();
          final tip = alertTip(a.troughStartHour, a.troughEndHour, s.peakHour, now.hour + now.minute / 60);
          if (tip == null) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
            child: Text('Wachheit: $tip', style: const TextStyle(fontSize: 12, color: O.ink2)),
          );
        },
      );
}

/// Paket 31 (30d): the same curve for the "Wachheit heute" card on the Übersicht.
CustomPainter alertCurvePainter(ana.AlertnessForecast a, Color color, double? peak) => _AlertPainter(a, color, peak);
