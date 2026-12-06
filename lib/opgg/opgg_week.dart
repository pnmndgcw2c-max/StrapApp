// Paket 25: Sonntags-Rückblick. On Sunday (until Monday noon) a card on the
// Übersicht with what OpenStrap's nightly analysis flagged this week — the
// same rows and the same rules as OpenStrap's weekly lookback notification,
// in German and without AI. A quiet week says so.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/day_label.dart';
import '../state/app_state.dart';
import 'opgg_style.dart';

/// Whether the card shows at [now]: Sunday all day, Monday until 12:00.
bool weekCardDue(DateTime now) =>
    now.weekday == DateTime.sunday || (now.weekday == DateTime.monday && now.hour < 12);

/// The day the week ends on: Sunday (on Monday morning: yesterday).
String weekEnd(DateTime now) =>
    dayLabelOf(now.weekday == DateTime.monday ? DateTime(now.year, now.month, now.day - 1) : now);

/// What stood out this week, from the crossday `recent[]` rows
/// ({date, rhr, unsettled, illness, anomaly, temp}). [nights] is how many
/// settled nights of the 7 days were there; [lines] is empty for a quiet week.
/// Mirrors `NotificationCenter.weeklyLookbackFinding`: medical flags first,
/// then a resting-HR drift of 3 bpm or more (needs 5 nights), nothing else.
({int nights, List<String> lines}) weekLookback(List<Map<String, dynamic>> recent, String end) {
  final start = dayLabelBefore(end, 7);
  if (start == null) return (nights: 0, lines: const []);
  final days = [
    for (final d in recent)
      if (d['date'] is String &&
          (d['date'] as String).compareTo(start) > 0 &&
          (d['date'] as String).compareTo(end) <= 0 &&
          d['unsettled'] != true)
        d,
  ];
  String times(int n) => n == 1 ? 'in 1 Nacht' : 'in $n Nächten';
  final lines = <String>[];
  final illness = days.where((d) => d['illness'] == true).length;
  final anomaly = days.where((d) => d['anomaly'] == true).length;
  final temp = days.where((d) => d['temp'] == true).length;
  if (illness > 0) lines.add('Ruhepuls erhöht ${times(illness)}');
  if (anomaly > 0) lines.add('Ungewöhnliche Werte ${times(anomaly)}');
  if (temp > 0) lines.add('Haut wärmer als üblich ${times(temp)}');
  if (lines.isEmpty) {
    final rhrs = [for (final d in days) if (d['rhr'] is num) (d['rhr'] as num).toDouble()];
    if (rhrs.length >= 5) {
      double mean(List<double> xs) => xs.reduce((a, b) => a + b) / xs.length;
      final delta = mean(rhrs.sublist(rhrs.length - 3)) - mean(rhrs.sublist(0, 3));
      if (delta >= 3) {
        lines.add('Ruhepuls am Ende der Woche etwa ${delta.round()} bpm höher als am Anfang');
      } else if (delta <= -3) {
        lines.add('Ruhepuls am Ende der Woche etwa ${(-delta).round()} bpm niedriger als am Anfang');
      }
    }
  }
  return (nights: days.length, lines: lines);
}

/// The card itself; renders nothing outside Sunday/Monday morning.
class WeekReviewCard extends StatefulWidget {
  const WeekReviewCard({super.key});
  @override
  State<WeekReviewCard> createState() => _WeekReviewCardState();
}

class _WeekReviewCardState extends State<WeekReviewCard> {
  ({int nights, List<String> lines})? _r;
  String? _for;

  Future<void> _load(AppState app, String end) async {
    _for = end;
    try {
      final repo = app.repo;
      if (repo == null) {
        _for = null; // try again on the next build
        return;
      }
      final ins = await repo.getInsights();
      final raw = ins['recent'];
      final rows = <Map<String, dynamic>>[
        if (raw is List)
          for (final r in raw)
            if (r is Map) r.cast<String, dynamic>(),
      ];
      final r = weekLookback(rows, end);
      if (mounted) setState(() => _r = r);
    } catch (_) {
      if (mounted) setState(() => _r = (nights: 0, lines: const []));
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    if (!weekCardDue(now)) return const SizedBox.shrink();
    final end = weekEnd(now);
    if (_for != end) _load(context.read<AppState>(), end);
    final r = _r;
    final String head;
    if (r == null) {
      head = 'wird geladen …';
    } else if (r.nights == 0) {
      head = 'Diese Woche keine Nächte vom Band.';
    } else if (r.lines.isEmpty) {
      head = 'Nichts auffällig diese Woche.';
    } else {
      head = 'Das ist OpenStrap aufgefallen:';
    }
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: tileDeco(),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Text('Deine Woche', style: O.body),
            const Spacer(),
            if (r != null && r.nights > 0) Text('${r.nights} von 7 Nächten', style: O.small),
          ]),
          const SizedBox(height: 4),
          Text(head, style: const TextStyle(fontSize: 14, color: O.ink2, height: 1.4)),
          if (r != null)
            for (final l in r.lines)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('· $l', style: const TextStyle(fontSize: 14, color: O.ink, height: 1.4)),
              ),
          const SizedBox(height: 8),
          const Text('Aus OpenStraps nächtlicher Auswertung, gegen deine eigenen Werte. Keine Diagnose.',
              style: TextStyle(fontSize: 11, color: O.ink3, height: 1.4)),
        ]),
      ),
    );
  }
}
