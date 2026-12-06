import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/opgg/opgg_diary.dart';
import 'package:openstrap_edge/opgg/opgg_health.dart';
import 'package:openstrap_edge/opgg/opgg_sync.dart';
import 'package:openstrap_edge/state/prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.reload();
  });

  test('Ziel: höchstens, mindestens, Bereich', () {
    const rhr = HMetric('Ruhepuls', 'bpm', 'resting_hr');
    const hi = HGoal('höchstens', null, 55);
    expect(hi.contains(54), isTrue);
    expect(hi.contains(56), isFalse);
    expect(hi.text(rhr), 'höchstens 55 bpm');
    const lo = HGoal('mindestens', 7, null);
    expect(lo.contains(7), isTrue);
    expect(lo.contains(6.9), isFalse);
    const band = HGoal('Bereich', 12, 16);
    expect(band.contains(14), isTrue);
    expect(band.contains(17), isFalse);
    expect(band.text(rhr), '12–16 bpm');
    // Ohne Zahl ist nichts im Ziel.
    expect(const HGoal('Bereich', 12, null).contains(14), isFalse);
  });

  test('krank: von bis, ohne Bis läuft es bis heute', () {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final ill = [
      Rec(v: {'Von': DateTime(2026, 11, 3), 'Bis': DateTime(2026, 11, 5)}),
      Rec(v: {'Von': today.subtract(const Duration(days: 2)), 'Bis': null}),
    ];
    expect(sickOn(DateTime(2026, 11, 2), ill), isFalse);
    expect(sickOn(DateTime(2026, 11, 3, 18), ill), isTrue);
    expect(sickOn(DateTime(2026, 11, 5), ill), isTrue);
    expect(sickOn(DateTime(2026, 11, 6), ill), isFalse);
    expect(sickOn(today, ill), isTrue);
    expect(sickOn(today.subtract(const Duration(days: 1)), ill), isTrue);
  });

  test('Hinweis-Satz nur bei Befund', () {
    expect(flagText({'illness': false, 'temp': false, 'anomaly': false}), isNull);
    expect(flagText({'illness': true}), startsWith('Ruhepuls erhöht'));
    expect(flagText({'temp': true, 'anomaly': true}), startsWith('Haut wärmer als üblich, ungewöhnliche Werte'));
  });

  test('Einflüsse: ohne Notion die sechs zum Start', () {
    final f = influences();
    expect(f.map((x) => x.name), ['Koffein', 'Alkohol', 'Spätes Essen', 'Bildschirm spät', 'Stress', 'Sport spät']);
    expect(f.first.unit, 'Tassen');
    expect(f[2].yes, isTrue);
    expect(fmtInfl(f[2], 1), 'ja');
    expect(fmtInfl(f[2], 0), 'nein');
    expect(fmtInfl(f[0], 2), '2');
  });

  test('Stimmung als Zahl', () {
    expect(moodOf(const Rec(v: {'Stimmung': 'gut'})), 3);
    expect(moodOf(const Rec(v: {'Stimmung': 'unbekannt'})), isNull);
    expect(moodOf(null), isNull);
  });
}
