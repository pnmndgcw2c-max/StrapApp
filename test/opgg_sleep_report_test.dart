// Paket 23: the KI sleep report is a one-day report "Tagesbericht Schlaf",
// Rückblick = last night, Ausblick = today.
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/opgg/opgg_ai.dart';

void main() {
  test('Schlafbericht: Zeitraum und Titel', () {
    final now = DateTime(2026, 12, 6, 9, 30);
    final p = RPeriod.of(RKind.sleep, now);
    expect(p.total, 1);
    expect(p.back.single, DateTime(2026, 12, 5));
    expect(p.fwd.single, DateTime(2026, 12, 6));
    expect(p.backName, 'letzte Nacht (5.12. auf 6.12.)');
    expect(RKind.sleep.area, 'Schlaf');
    expect(reportTitle(RKind.sleep, p), startsWith('Tagesbericht Schlaf · '));
    expect(RKind.sleep.needsDay, isTrue);
  });
}
