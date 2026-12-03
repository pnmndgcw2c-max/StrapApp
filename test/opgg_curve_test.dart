// Paket 12: the soft curve never overshoots between two values, a trend card
// with gaps draws and answers a tap, and the cards are solid (no alpha).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/opgg/opgg_charts.dart';
import 'package:openstrap_edge/opgg/opgg_style.dart';

void main() {
  test('Kurve bleibt zwischen den Werten', () {
    final pts = [const Offset(0, 50), const Offset(10, 10), const Offset(20, 10), const Offset(30, 60)];
    final m = smoothPath(pts).computeMetrics().first;
    for (var d = 0.0; d <= m.length; d += 0.5) {
      final y = m.getTangentForOffset(d)!.position.dy;
      expect(y, inInclusiveRange(10 - 0.01, 60 + 0.01));
    }
  });

  testWidgets('Trend-Karte mit Lücken', (t) async {
    final days = lastDays(7);
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TrendCard(
          spec: const TrendSpec('x', 'Test', 'h', goal: 8, goalLabel: 'Ziel'),
          days: days,
          values: const [7, null, 6.5, null, null, 8.2, 7.4],
        ),
      ),
    ));
    expect(find.byType(CustomPaint), findsWidgets);
    expect(find.text('Ø pro Tag'), findsOneWidget);
    await t.tapAt(t.getTopLeft(find.byType(CustomPaint).last) + const Offset(4, 40));
    await t.pump();
    expect(find.text('Ø pro Tag'), findsNothing); // a day is selected
  });

  test('Karten deckend', () {
    expect(wellDeco().color!.a, 1);
    expect(tileDeco().color!.a, 1);
    expect(wellDeco().gradient, isNull);
    expect(wellDeco().border, isNull);
  });
}
