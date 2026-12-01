// OPGG Diktat (Paket 7c): the fixed rules that turn a sentence into one of
// three actions. Nothing may be made up: a sentence without the needed
// numbers gives null ("Nicht verstanden").

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/opgg/opgg_dictate.dart';
import 'package:openstrap_edge/opgg/opgg_fitness.dart';

void main() {
  const ex = [
    FitEx('bench', 'Bankdrücken'),
    FitEx('pullup', 'Klimmzüge'),
    FitEx('curl', 'Bizeps-Curls (Kurzhantel)'),
  ];
  final mon = DateTime(2026, 11, 30, 10); // a Monday

  group('Gewicht', () {
    test('mit Einheit und Stichwort', () {
      final i = parseDictation('Gewicht 78,4 Kilo', ex, now: mon);
      expect(i, isA<WeightIntent>());
      expect((i as WeightIntent).kg, 78.4);
    });
    test('nur Zahl und kg', () {
      expect((parseDictation('78,4 kg', ex, now: mon) as WeightIntent).kg, 78.4);
    });
    test('ich wiege …', () {
      expect((parseDictation('Ich wiege heute 80 Kilo', ex, now: mon) as WeightIntent).kg, 80);
    });
    test('gesprochenes Komma', () {
      expect((parseDictation('Gewicht 78 Komma 4', ex, now: mon) as WeightIntent).kg, 78.4);
    });
    test('außerhalb des Bereichs → nichts', () {
      expect(parseDictation('Gewicht 5 kg', ex, now: mon), isNull);
    });
    test('Zahl ohne Stichwort → nichts', () {
      expect(parseDictation('78', ex, now: mon), isNull);
    });
  });

  group('Satz', () {
    test('Übung, kg, Wiederholungen', () {
      final i = parseDictation('Bankdrücken 60 Kilo 8 Wiederholungen', ex, now: mon) as SetIntent;
      expect(i.ex.key, 'bench');
      expect(i.kg, 60);
      expect(i.reps, 8);
    });
    test('8 mal 60', () {
      final i = parseDictation('Bankdrücken 8 mal 60', ex, now: mon) as SetIntent;
      expect(i.kg, 60);
      expect(i.reps, 8);
    });
    test('Körpergewicht', () {
      final i = parseDictation('Klimmzüge Körpergewicht zehn Wiederholungen', ex, now: mon) as SetIntent;
      expect(i.ex.key, 'pullup');
      expect(i.kg, isNull);
      expect(i.reps, 10);
    });
    test('Name mit Klammer', () {
      final i = parseDictation('Bizeps-Curls 12 kg 12 Wiederholungen', ex, now: mon) as SetIntent;
      expect(i.ex.key, 'curl');
      expect(i.kg, 12);
      expect(i.reps, 12);
    });
    test('ohne Wiederholungen → nichts', () {
      expect(parseDictation('Bankdrücken 60 Kilo', ex, now: mon), isNull);
    });
    test('Übung nicht in der Einheit → nichts', () {
      expect(parseDictation('Kniebeugen 100 Kilo 5 Wiederholungen', ex, now: mon), isNull);
    });
  });

  group('Aufgabe', () {
    test('Titel und morgen', () {
      final i = parseDictation('Aufgabe Bericht schreiben morgen', ex, now: mon) as TaskIntent;
      expect(i.name, 'Bericht schreiben');
      expect(i.due, DateTime(2026, 12, 1));
    });
    test('übermorgen, Energie, Aufwand, Bereich', () {
      final i = parseDictation(
          'Neue Aufgabe Folien für Entwerfen machen übermorgen Energie hoch Aufwand lang Bereich Uni', ex,
          now: mon) as TaskIntent;
      expect(i.name, 'Folien für Entwerfen machen');
      expect(i.due, DateTime(2026, 12, 2));
      expect(i.energy, 'hoch');
      expect(i.effort, 'lang');
      expect(i.area, 'Uni');
    });
    test('Wochentag', () {
      final i = parseDictation('Erinnere mich daran am Freitag Müll rausbringen', ex, now: mon) as TaskIntent;
      expect(i.name, 'Müll rausbringen');
      expect(i.due, DateTime(2026, 12, 4));
    });
    test('ohne Angaben bleibt alles leer', () {
      final i = parseDictation('Aufgabe Zenjob Arbeit finden', ex, now: mon) as TaskIntent;
      expect(i.name, 'Zenjob Arbeit finden');
      expect(i.due, isNull);
      expect(i.energy, isNull);
      expect(i.effort, isNull);
      expect(i.area, isNull);
    });
    test('nur das Stichwort → nichts', () {
      expect(parseDictation('Aufgabe', ex, now: mon), isNull);
    });
  });

  test('Unsinn → nichts', () {
    expect(parseDictation('Wie spät ist es', ex, now: mon), isNull);
    expect(parseDictation('', ex, now: mon), isNull);
  });
}
