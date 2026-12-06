// Paket 20: buttons answer on touch-down, overlays grow out of their button
// and can be turned around mid-way, and "Bewegung reduzieren" turns the
// motion into a plain fade.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/opgg/opgg_style.dart';

Widget _app(Widget child, {bool reduce = false}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduce),
        child: Center(child: child),
      ),
    );

double _scale(WidgetTester t) => t.widget<AnimatedScale>(find.byType(AnimatedScale)).scale;
double _opacity(WidgetTester t) => t.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;

void main() {
  testWidgets('Knopf antwortet beim Berühren, Tippen kommt an', (t) async {
    var taps = 0;
    await t.pumpWidget(_app(Press(
        borderRadius: BorderRadius.circular(12),
        onTap: () => taps++,
        child: const SizedBox(width: 80, height: 44))));
    final g = await t.startGesture(t.getCenter(find.byType(Press)));
    await t.pump();
    expect(_scale(t), lessThan(1));
    expect(_opacity(t), lessThan(1));
    await g.up();
    await t.pump(const Duration(milliseconds: 400));
    expect(taps, 1);
    expect(_scale(t), 1);
    expect(_opacity(t), 1);
  });

  testWidgets('Zeile wird nur dunkler, mit „Bewegung reduzieren“ auch Knöpfe', (t) async {
    await t.pumpWidget(_app(Press(onTap: () {}, child: const SizedBox(width: 200, height: 44))));
    var g = await t.startGesture(t.getCenter(find.byType(Press)));
    await t.pump();
    expect(_scale(t), 1);
    expect(_opacity(t), lessThan(1));
    await g.up();
    await t.pump(const Duration(milliseconds: 400));

    await t.pumpWidget(_app(
        Press(borderRadius: BorderRadius.circular(12), onTap: () {}, child: const SizedBox(width: 80, height: 44)),
        reduce: true));
    g = await t.startGesture(t.getCenter(find.byType(Press)));
    await t.pump();
    expect(_scale(t), 1);
    expect(_opacity(t), lessThan(1));
    await g.up();
    await t.pump(const Duration(milliseconds: 400));
  });

  testWidgets('Fenster wächst auf, dreht mitten drin um und verschwindet', (t) async {
    Widget reveal(bool open) => _app(Reveal(
        open: open, from: Alignment.bottomRight, child: const SizedBox(key: Key('x'), width: 100, height: 100)));
    await t.pumpWidget(reveal(false));
    expect(find.byKey(const Key('x')), findsNothing);

    await t.pumpWidget(reveal(true));
    await t.pump(const Duration(milliseconds: 60));
    expect(find.byKey(const Key('x')), findsOneWidget);

    // Turn around mid-way: it shrinks back from where it is.
    await t.pumpWidget(reveal(false));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('x')), findsNothing);

    await t.pumpWidget(reveal(true));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('x')), findsOneWidget);
  });

  // Paket 21c (F25): the tab list slides in from the right and back out.
  testWidgets('Tab-Liste kommt von rechts und geht nach rechts', (t) async {
    Widget slide(bool open) => _app(SizedBox(
          width: 300,
          height: 300,
          child: SlideIn(open: open, child: Container(key: const Key('s'), color: Colors.red)),
        ));
    await t.pumpWidget(slide(false));
    expect(find.byKey(const Key('s')), findsNothing);
    await t.pumpWidget(slide(true));
    await t.pump(const Duration(milliseconds: 60));
    final mid = t.getTopLeft(find.byKey(const Key('s'))).dx;
    await t.pumpAndSettle();
    final end = t.getTopLeft(find.byKey(const Key('s'))).dx;
    expect(mid, greaterThan(end)); // came from the right
    await t.pumpWidget(slide(false));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('s')), findsNothing);
  });
}
