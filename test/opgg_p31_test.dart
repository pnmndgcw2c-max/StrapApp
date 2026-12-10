// Paket 31: zones text for Notion, records in the Trainingsansicht, pins.
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/opgg/opgg_engine.dart' show LoggedSet;
import 'package:openstrap_edge/opgg/opgg_fitness.dart' show FitSession;
import 'package:openstrap_edge/opgg/opgg_pins.dart' show kPins;
import 'package:openstrap_edge/opgg/opgg_training.dart';

void main() {
  test('zones text: rounded minutes, tiny zones left out, nothing → null', () {
    expect(zonesText([12.4, 20.0, 8.2, 0.3, 0]), 'Z1 12 · Z2 20 · Z3 8');
    expect(zonesText([0, 0, 0, 0, 0]), isNull);
    expect(zonesText(null), isNull);
  });

  test('zones text reads back', () {
    expect(zonesFromText('Z1 12 · Z2 20 · Z3 8'), [12, 20, 8, 0, 0]);
    expect(zonesFromText(''), isNull);
    expect(zonesFromJson('[1.5, 2, 0, 0, 0]'), [1.5, 2, 0, 0, 0]);
    expect(zonesFromJson('[]'), isNull);
    expect(zonesFromJson(null), isNull);
  });

  test('records: only sets that beat an earlier training, once per weight', () {
    final t0 = DateTime(2026, 12, 1, 18);
    final old = FitSession('a', t0, 40, null, null, [
      LoggedSet('bench', 8, loadKg: 60, at: t0),
      LoggedSet('pullup', 6, at: t0),
    ], null, 0);
    final t1 = DateTime(2026, 12, 8, 18);
    final now = FitSession('b', t1, 40, null, null, [
      LoggedSet('bench', 8, loadKg: 60, at: t1), // same: no record
      LoggedSet('bench', 6, loadKg: 62.5, at: t1), // record
      LoggedSet('bench', 5, loadKg: 62.5, at: t1), // same again: no
      LoggedSet('pullup', 8, at: t1), // more reps: record
      LoggedSet('squat', 5, loadKg: 80, at: t1), // first time: no
    ], null, 0);
    expect(recordSets(now, [now, old]), {1, 3});
  });

  test('every pin has its own id', () {
    final ids = kPins.map((p) => p.id).toList();
    expect(ids.toSet().length, ids.length);
    expect(ids, containsAll(['puls_heute', 'gewicht', 'biomarker', 'schlaf_woche', 'wachheit', 'letztes_training',
        'trainings_woche', 'strain_heute', 'faellig', 'serie', 'fokus_woche', 'makros', 'stimmung']));
  });
}
