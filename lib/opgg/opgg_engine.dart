// OPGG Paket 30b: the small helpers Delta used to borrow from OpenStrap's old
// screens (lib/ui2), copied here so Delta no longer reaches into that UI.
// Each one is a verbatim copy of OpenStrap's code at edge main 8a648205
// (10.12.2026); results stay exactly the same. If OpenStrap changes the
// original, compare and copy again (see 04_Entwicklung/Zusatzaenderungen.md).
//
// The exercise catalogue is the one exception: it is a generated list of
// several hundred exercises that OpenStrap keeps current, so it is passed
// through from here instead of copied. Delta's screens import it only via
// this file.

import 'package:flutter/rendering.dart' show RenderBox;
import 'package:flutter/widgets.dart';
import 'package:openstrap_analytics/onehz.dart' as ana;

import '../l10n/app_localizations.dart';
import '../state/app_state.dart';

export '../ui2/activity/catalogue.dart' show ExerciseDef, exerciseByKey, exerciseLibrary;

// ── Satz-Tabelle (Fitness, KI-Bericht) ─ from ui2/activity/summary.dart ──

/// One logged set. `loadKg` is nullable and that is load-bearing: a bodyweight
/// pull-up stored as 0 kg makes session volume report zero for a real session.
class LoggedSet {
  final String exerciseKey;
  final int reps;
  final double? loadKg;
  final int? rpe;
  final int? restSec;
  final int? holdSec;
  final String note;
  final DateTime at;

  const LoggedSet(this.exerciseKey, this.reps,
      {this.loadKg,
      this.rpe,
      this.restSec,
      this.holdSec,
      this.note = '',
      required this.at});

  LoggedSet copyWith({
    String? exerciseKey,
    int? reps,
    double? loadKg,
    bool clearLoadKg = false,
    int? rpe,
    bool clearRpe = false,
    int? restSec,
    int? holdSec,
    String? note,
    DateTime? at,
  }) =>
      LoggedSet(
        exerciseKey ?? this.exerciseKey,
        reps ?? this.reps,
        loadKg: clearLoadKg ? null : (loadKg ?? this.loadKg),
        rpe: clearRpe ? null : (rpe ?? this.rpe),
        restSec: restSec ?? this.restSec,
        holdSec: holdSec ?? this.holdSec,
        note: note ?? this.note,
        at: at ?? this.at,
      );

  /// Volume for this set, or null when the load was never recorded.
  double? get volume => loadKg == null ? null : loadKg! * reps;
}

/// Convert logged strength sets to database rows for storage (the shape
/// OpenStrap's `strength_sets` table expects).
List<Map<String, Object?>> strengthSetsToRows(List<LoggedSet> sets) {
  final perExercise = <String, int>{};
  return [
    for (final s in sets)
      {
        'exercise_key': s.exerciseKey,
        'set_index':
            perExercise[s.exerciseKey] = (perExercise[s.exerciseKey] ?? 0) + 1,
        'reps': s.reps,
        'load_kg': s.loadKg,
        'rpe': s.rpe,
        'rest_sec': s.restSec,
        'hold_sec': s.holdSec,
        'note': s.note,
        'at_ts': s.at.millisecondsSinceEpoch ~/ 1000,
      },
  ];
}

// ── Umweltwerte (Schlaf-Einblicke) ─ from ui2/screens/home_screen.dart ──

/// The `value` map inside one of the engine's envelope objects, or null.
Map<String, dynamic>? envValue(Object? raw) {
  if (raw is! Map) return null;
  final v = raw['value'];
  return v is Map ? v.cast<String, dynamic>() : null;
}

// ── „Schlechte Nacht“-Regel (Schlaf-Einblicke) ─ from ui2/screens/rough_night.dart ──

const int kRoughNightMinNights = 7;
const int kRoughNightWindow = 28;

/// A session ending at or after this local hour counts as late.
const int kLateTrainingHour = 19;

const _kRhr = 'rhr', _kRmssd = 'rmssd';
const _kDip = 'dip_pct', _kTempZ = 'skin_temp_z';

/// Count the MDC-gated signs for [day] against the nights before it. Pure.
/// [series] is keyed by `metric_series` key then by date. Null when the
/// personal window is too short for the core pair to be gated at all.
({int signs, List<String> moved, bool tempMoved})? roughNightSignCount(
  String day,
  Map<String, Map<String, double>> series, {
  int minNights = kRoughNightMinNights,
  int window = kRoughNightWindow,
  AppLocalizations? l,
}) {
  List<double> history(String key) {
    final m = series[key];
    if (m == null) return const [];
    final days = m.keys.where((d) => d.compareTo(day) < 0).toList()..sort();
    final from = days.length > window ? days.length - window : 0;
    return [for (final d in days.sublist(from)) m[d]!];
  }

  double? tonight(String key) => series[key]?[day];

  final moved = <String>[];

  bool fired(double? v, List<double> hist, int dir) {
    if (v == null || hist.length < minNights) return false;
    final b = ana.robustBaseline(hist, minValid: minNights);
    final m = ana.mdc(b);
    if (m == null || b.center == null) return false;
    return (v - b.center!) * dir > m;
  }

  final rhr = tonight(_kRhr), rmssd = tonight(_kRmssd);
  final rhrHist = history(_kRhr), rmssdHist = history(_kRmssd);
  if (rhr == null ||
      rmssd == null ||
      rhrHist.length < minNights ||
      rmssdHist.length < minNights) {
    return null;
  }

  var signs = 0;
  if (fired(rhr, rhrHist, 1)) {
    signs++;
    moved.add(l?.roughNightSignRhr ?? 'your resting heart rate ran higher');
  }
  if (fired(rmssd, rmssdHist, -1)) {
    signs++;
    moved.add(l?.roughNightSignHrv ?? 'your HRV ran lower');
  }
  if (fired(tonight(_kDip), history(_kDip), -1)) {
    signs++;
    moved.add(
      l?.roughNightSignDip ??
          'your heart rate dropped less overnight than it usually does',
    );
  }
  final tempMoved = fired(tonight(_kTempZ), history(_kTempZ), 1);
  if (tempMoved) {
    signs++;
    moved.add(l?.roughNightSignTemp ?? 'your skin ran warmer');
  }
  return (signs: signs, moved: moved, tempMoved: tempMoved);
}

/// When the last session that ran late into the evening BEFORE [day]'s night
/// ended, or null.
DateTime? lateTrainingEnd(String day, List<Map<String, Object?>> sessions) {
  final d = DateTime.parse(day);
  final dayBefore = DateTime(d.year, d.month, d.day - 1);
  final lateFrom = DateTime(d.year, d.month, d.day - 1, kLateTrainingHour);
  DateTime? latest;
  for (final s in sessions) {
    final start = s['start_ts'], end = s['end_ts'];
    if (start is! num || end is! num) continue;
    final began = DateTime.fromMillisecondsSinceEpoch(start.toInt() * 1000);
    if (began.isBefore(dayBefore) || !began.isBefore(d)) continue;
    final t = DateTime.fromMillisecondsSinceEpoch(end.toInt() * 1000);
    if (!t.isBefore(lateFrom) && (latest == null || t.isAfter(latest))) {
      latest = t;
    }
  }
  return latest;
}

// ── Wecker-Zustand (Schlaf) ─ from ui2/profile/alarm.dart ──

/// What we actually know about the armed alarm.
enum AlarmArmState { none, pending, confirmed, unknown }

/// The armed instant and what we know about it. Reading it arms nothing.
(DateTime?, AlarmArmState) alarmArmOf(AppState app) {
  final epoch = app.alarmEpoch;
  if (epoch == null) return (null, AlarmArmState.none);
  return (
    DateTime.fromMillisecondsSinceEpoch(epoch * 1000),
    app.alarmConfirmed
        ? AlarmArmState.confirmed
        : app.alarmPending
            ? AlarmArmState.pending
            : AlarmArmState.unknown,
  );
}

// ── Teilen-Hilfe (Einstellungen) ─ from ui2/activity/share.dart ──

/// The rect an iPad share popover points at (share_plus needs an anchor).
Rect shareOrigin(BuildContext c) {
  final box = c.findRenderObject();
  if (box is! RenderBox || !box.hasSize) {
    return const Rect.fromLTWH(0, 0, 1, 1);
  }
  return box.localToGlobal(Offset.zero) & box.size;
}
