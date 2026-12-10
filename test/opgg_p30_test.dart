// Paket 30: Delta's copies of OpenStrap's small helpers give exactly the
// same results as the originals, and pairing errors sort the same way.

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/ble/ble_state.dart';
import 'package:openstrap_edge/opgg/opgg_engine.dart' as d;
import 'package:openstrap_edge/opgg/opgg_pair.dart';
import 'package:openstrap_edge/ui2/activity/summary.dart' as os;
import 'package:openstrap_edge/ui2/onboarding/pairing.dart' as osp;
import 'package:openstrap_edge/ui2/screens/home_screen.dart' as osh;
import 'package:openstrap_edge/ui2/screens/rough_night.dart' as osr;

void main() {
  test('Satz-Tabelle wie OpenStrap', () {
    final at = DateTime(2026, 12, 10, 18, 30);
    final mine = [
      d.LoggedSet('bench_press', 8, loadKg: 60, at: at),
      d.LoggedSet('bench_press', 6, loadKg: 65, rpe: 8, restSec: 120, at: at.add(const Duration(minutes: 3))),
      d.LoggedSet('pull_up', 10, at: at.add(const Duration(minutes: 6)), note: 'x'),
    ];
    final theirs = [
      for (final s in mine)
        os.LoggedSet(s.exerciseKey, s.reps,
            loadKg: s.loadKg, rpe: s.rpe, restSec: s.restSec, holdSec: s.holdSec, note: s.note, at: s.at),
    ];
    expect(d.strengthSetsToRows(mine), os.strengthSetsToRows(theirs));
    expect(mine[2].volume, isNull);
    expect(mine[0].volume, 480);
  });

  test('Umweltwerte wie OpenStrap', () {
    for (final raw in <Object?>[
      null,
      3,
      {'value': 4},
      {'value': {'a': 1}},
    ]) {
      expect(d.envValue(raw), osh.envValue(raw));
    }
  });

  test('„Schlechte Nacht“ wie OpenStrap', () {
    final series = <String, Map<String, double>>{};
    void put(String k, double Function(int) f) =>
        series[k] = {for (var i = 1; i <= 20; i++) '2026-11-${i.toString().padLeft(2, '0')}': f(i)};
    put('rhr', (i) => i == 20 ? 62 : 52 + (i % 3).toDouble());
    put('rmssd', (i) => i == 20 ? 30 : 60 + (i % 4).toDouble());
    put('dip_pct', (i) => i == 20 ? 5 : 15 + (i % 2).toDouble());
    put('skin_temp_z', (i) => i == 20 ? 2.5 : (i % 3) * 0.1);
    for (final day in ['2026-11-20', '2026-11-05', '2026-11-12']) {
      final a = d.roughNightSignCount(day, series);
      final b = osr.roughNightSignCount(day, series);
      expect(a?.signs, b?.signs, reason: day);
      expect(a?.moved, b?.moved, reason: day);
      expect(a?.tempMoved, b?.tempMoved, reason: day);
    }
    expect(d.roughNightSignCount('2026-11-20', series)?.signs, greaterThan(0));
    expect(d.kRoughNightMinNights, osr.kRoughNightMinNights);
    final sessions = [
      {'start_ts': DateTime(2026, 11, 19, 18).millisecondsSinceEpoch ~/ 1000,
        'end_ts': DateTime(2026, 11, 19, 20, 15).millisecondsSinceEpoch ~/ 1000},
      {'start_ts': DateTime(2026, 11, 19, 7).millisecondsSinceEpoch ~/ 1000,
        'end_ts': DateTime(2026, 11, 19, 8).millisecondsSinceEpoch ~/ 1000},
    ];
    expect(d.lateTrainingEnd('2026-11-20', sessions), osr.lateTrainingEnd('2026-11-20', sessions));
    expect(d.lateTrainingEnd('2026-11-20', sessions), isNotNull);
  });

  test('Koppel-Fehler werden wie bei OpenStrap einsortiert', () {
    final cases = <(Object, int)>[
      (const BleUnavailableException(BleBlocker.adapterOff), 0),
      (Exception('user cancelled the picker'), 0),
      (Exception('bonding failed'), 0),
      (Exception('timeout'), 2),
      (Exception('something else'), 0),
    ];
    for (final (e, n) in cases) {
      expect(pairStepOf(e, bondRefusals: n).name, osp.classifyPairError(e, bondRefusals: n).name
          .replaceAll('bluetoothBlocked', 'blocked'));
    }
    expect(pairBlockerOf(const BleUnavailableException(BleBlocker.permissionDenied)), BleBlocker.permissionDenied);
    for (final s in PairStep.values) {
      expect(pairText(s).$1, isNotEmpty);
    }
  });
}
