import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/opgg/opgg_sleepinsight.dart' show alertTip;
import 'package:openstrap_edge/opgg/opgg_week.dart';

Map<String, dynamic> row(String date, {num? rhr, bool illness = false, bool temp = false, bool unsettled = false}) =>
    {'date': date, 'rhr': rhr, 'illness': illness, 'temp': temp, 'anomaly': false, 'unsettled': unsettled};

void main() {
  test('Karte nur sonntags und Montagvormittag', () {
    expect(weekCardDue(DateTime(2026, 12, 6, 20)), isTrue); // So
    expect(weekCardDue(DateTime(2026, 12, 7, 11, 59)), isTrue); // Mo
    expect(weekCardDue(DateTime(2026, 12, 7, 12)), isFalse);
    expect(weekCardDue(DateTime(2026, 12, 5, 9)), isFalse); // Sa
    expect(weekEnd(DateTime(2026, 12, 7, 9)), '2026-12-06');
  });

  test('ruhige Woche: keine Zeilen', () {
    final r = weekLookback([for (var d = 1; d <= 6; d++) row('2026-12-0$d', rhr: 52)], '2026-12-06');
    expect(r.nights, 6);
    expect(r.lines, isEmpty);
  });

  test('Krankheitszeichen zuerst, unruhige Tage zählen nicht', () {
    final r = weekLookback([
      row('2026-11-20', illness: true), // vor der Woche
      row('2026-12-04', illness: true),
      row('2026-12-05', illness: true, temp: true),
      row('2026-12-06', illness: true, unsettled: true),
    ], '2026-12-06');
    expect(r.nights, 2);
    expect(r.lines, ['Ruhepuls erhöht in 2 Nächten', 'Haut wärmer als üblich in 1 Nacht']);
  });

  test('Ruhepuls-Trend ab 3 bpm', () {
    final r = weekLookback([
      for (final (d, v) in [(1, 50), (2, 50), (3, 50), (4, 53), (5, 54), (6, 54)]) row('2026-12-0$d', rhr: v),
    ], '2026-12-06');
    expect(r.lines.single, contains('4 bpm höher'));
  });

  test('Wachheit: Tief, Hoch, nichts mehr', () {
    expect(alertTip(14, 16, 10, 15), 'Tief bis ca. 16:00 – eher leichte Aufgaben');
    expect(alertTip(14, 16, 10, 8.5), 'Hoch um ca. 10:00 – gut für Schweres');
    expect(alertTip(14, 16, 10, 12), 'Tief ab ca. 14:00 – Schweres lieber vorher');
    expect(alertTip(14, 16, 10, 18), isNull);
  });
}
