// OPGG Diktat (Paket 7c): the fixed rules that turn a sentence into one of
// three actions. Nothing may be made up: a sentence without the needed
// numbers gives null ("Nicht verstanden").

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/opgg/opgg_data.dart' show sleepSpan;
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

  // Paket 10: the AI answers with a list of commands; the app checks each.
  group('KI-Befehle', () {
    final ctx = DictCtx(
      now: mon,
      tasks: const [('t1', 'Bericht schreiben'), ('t2', 'Müll rausbringen')],
      units: const [('u1', 'Push'), ('u2', 'Pull')],
      curEx: ex,
      metrics: const [('w', 'Gewicht (kg)'), ('k1', 'Taille (cm)')],
      alarm: (h: 7, m: 0, win: 30, days: {0, 1, 2, 3, 4}),
    );
    List<DictCmd> ai(Map j, String said) => commandsFromAi(j, said, ctx);

    test('mehrere Befehle in einem Satz', () {
      final c = ai({
        'befehle': [
          {'befehl': 'satz', 'uebung': 'Bankdrücken', 'kg': 60, 'wiederholungen': 8},
          {'befehl': 'training_ende'},
        ]
      }, 'Bankdrücken 8 mal 60 und dann Training beenden');
      expect(c.map((x) => x.kind), ['satz', 'training_ende']);
      expect(c.first.v, {'uebung': 'bench', 'wdh': 8, 'kg': 60.0});
      expect(c.every((x) => x.missing(ctx).isEmpty), isTrue);
    });

    test('nicht gesagte Zahl bleibt leer und wird gefragt', () {
      final c = ai({
        'befehle': [
          {'befehl': 'satz', 'uebung': 'Bankdrücken', 'kg': 60, 'wiederholungen': 10},
        ]
      }, 'Bankdrücken 60 Kilo').single;
      expect(c.v['wdh'], isNull);
      expect(c.v['kg'], 60.0);
      expect(c.missing(ctx).map((f) => f.key), ['wdh']);
      expect(c.label(ctx), contains('—'));
    });

    test('unbekannte Befehle und Löschen fallen weg', () {
      final c = ai({
        'befehle': [
          {'befehl': 'loeschen', 'aufgabe': 'Bericht schreiben'},
          {'befehl': 'einstellungen'},
        ]
      }, 'Lösche Bericht schreiben');
      expect(c, isEmpty);
    });

    test('Ziel muss existieren', () {
      final c = ai({
        'befehle': [
          {'befehl': 'erledigt', 'aufgabe': 'Steuer machen'},
          {'befehl': 'erledigt', 'aufgabe': 'bericht schreiben'},
          {'befehl': 'training_start', 'einheit': 'Beine'},
        ]
      }, 'Steuer machen und Bericht schreiben erledigt, Training Beine starten');
      expect(c[0].v['aufgabe'], isNull);
      expect(c[1].v['aufgabe'], 't1');
      expect(c[2].missing(ctx).map((f) => f.key), ['einheit']);
    });

    test('neue Aufgabe fragt Energie, Aufwand, Fällig, Bereich', () {
      final c = ai({
        'befehle': [
          {'befehl': 'aufgabe', 'titel': 'Folien machen', 'faellig': '2026-12-01', 'energie': null},
        ]
      }, 'Neue Aufgabe Folien machen morgen').single;
      expect(c.v['titel'], 'Folien machen');
      expect(c.v['faellig'], '2026-12-01');
      expect(c.missing(ctx).map((f) => f.key), ['energie', 'aufwand']);
      expect(c.ask(ctx).map((f) => f.key), ['energie', 'aufwand', 'bereich']);
    });

    test('Fälligkeit weit weg nur mit gesagtem Tag', () {
      Object? due(String said) => ai({
            'befehle': [
              {'befehl': 'aufgabe', 'titel': 'Abgabe', 'faellig': '2027-01-20'}
            ]
          }, said).single.v['faellig'];
      expect(due('Aufgabe Abgabe im Januar'), isNull);
      expect(due('Aufgabe Abgabe am 20. Januar'), '2027-01-20');
    });

    test('Körperwert und neuer Messwert', () {
      final c = ai({
        'befehle': [
          {'befehl': 'koerperwert', 'messwert': 'Taille', 'wert': 82.5},
          {'befehl': 'messwert_neu', 'name': 'Bizeps', 'einheit': 'cm'},
        ]
      }, 'Taille 82,5 und neuer Messwert Bizeps in cm');
      expect(c[0].v, {'messwert': 'k1', 'wert': 82.5});
      expect(c[1].v, {'name': 'Bizeps', 'einheit': 'cm'});
    });

    test('Profil nur mit Gesagtem, sonst nichts', () {
      final p = ai({
        'befehle': [
          {'befehl': 'profil', 'trainings_pro_woche': 4, 'alter': 31},
        ]
      }, 'Ich trainiere 4 mal pro Woche');
      expect(p.single.v, {'tpw': 4});
      expect(
          ai({
            'befehle': [
              {'befehl': 'profil', 'alter': 31}
            ]
          }, 'Ändere mein Alter'),
          isEmpty);
    });

    test('Wecker: halb sieben, Rest wie bisher', () {
      final c = ai({
        'befehle': [
          {'befehl': 'wecker', 'uhrzeit': '06:30'},
        ]
      }, 'Stell den Wecker auf halb 7').single;
      expect(c.v['uhrzeit'], '06:30');
      expect(c.v['art'], 'smart');
      expect(c.v['fenster'], '30');
      expect(c.v['tage'], [0, 1, 2, 3, 4]);
      expect(c.missing(ctx), isEmpty);
    });

    test('Wecker: erfundene Uhrzeit fällt weg', () {
      final c = ai({
        'befehle': [
          {'befehl': 'wecker', 'uhrzeit': '05:45', 'art': 'fest', 'tage': ['Sa', 'So']},
        ]
      }, 'Wecker am Wochenende fest', ).single;
      expect(c.v['uhrzeit'], '07:00'); // the current time stays
      expect(c.v['art'], 'fest');
      expect(c.v['tage'], [5, 6]);
    });

    test('Wecker ohne bestehenden fragt Uhrzeit und Art', () {
      final none = DictCtx(now: mon);
      final c = commandsFromAi({
        'befehle': [
          {'befehl': 'wecker'}
        ]
      }, 'Stell einen Wecker', none).single;
      expect(c.missing(none).map((f) => f.key), ['uhrzeit', 'art']);
      c.v['art'] = 'smart';
      expect(c.missing(none).map((f) => f.key), ['uhrzeit', 'fenster']);
    });

    test('ohne KI: Regeln als Befehle', () {
      final c = ruleCommands('Aufgabe Bericht schreiben morgen', ctx).single;
      expect(c.kind, 'aufgabe');
      expect(c.v, {'titel': 'Bericht schreiben', 'faellig': '2026-12-01'});
      expect(c.missing(ctx).map((f) => f.key), ['energie', 'aufwand']);
      expect(ruleCommands('Gewicht 78,4 Kilo', ctx).single.v, {'messwert': 'w', 'wert': 78.4});
      expect(ruleCommands('Bankdrücken 8 mal 60', ctx).single.v, {'uebung': 'bench', 'kg': 60.0, 'wdh': 8});
      expect(ruleCommands('Wie spät ist es', ctx), isEmpty);
    });
  });

  // F23: the night is the span of the sleep stages, not OpenStrap's window.
  group('Schlafspanne', () {
    Map p(int min, String s) => {'t': 1000000 + min * 60, 'stage': s};
    test('kurzes Stück am Rand zählt nicht', () {
      final s = sleepSpan([p(0, 'light'), p(10, 'wake'), p(60, 'light'), p(300, 'deep'), p(480, 'wake'), p(490, 'wake')]);
      expect(s, (onset: 1000000 + 60 * 60, wake: 1000000 + 480 * 60));
    });
    test('kurze Wachphase in der Nacht bleibt drin', () {
      final s = sleepSpan([p(0, 'light'), p(200, 'wake'), p(205, 'rem'), p(420, 'wake'), p(421, 'wake')]);
      expect(s, (onset: 1000000, wake: 1000000 + 420 * 60));
    });
    test('nichts geschlafen → nichts', () {
      expect(sleepSpan([p(0, 'wake'), p(60, 'unobserved')]), isNull);
      expect(sleepSpan(null), isNull);
    });
  });
}
