// Paket 11: the glass builds and reacts to a press without the shader
// (tests run without Impeller, so this is the blur fallback), and the tab
// colours are where Jonas wanted them.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/opgg/opgg_style.dart';

void main() {
  // Paket 20b: pressed glass gets smaller (was bigger until Paket 19).
  testWidgets('Glas baut, Drücken verkleinert kurz', (t) async {
    await t.pumpWidget(MaterialApp(
      home: BackdropGroup(
        child: Center(
          child: Glass(width: 56, height: 56, child: const Icon(Icons.add)),
        ),
      ),
    ));
    expect(find.byType(Glass), findsOneWidget);
    final g = await t.startGesture(t.getCenter(find.byType(Glass)));
    await t.pump(const Duration(milliseconds: 200));
    expect(t.widget<AnimatedScale>(find.byType(AnimatedScale)).scale, lessThan(1));
    await g.up();
    await t.pump(const Duration(milliseconds: 200));
    expect(t.widget<AnimatedScale>(find.byType(AnimatedScale)).scale, 1);
  });

  test('Tab-Farben', () {
    expect(O.accentOf('overview'), O.ink);
    expect(O.accentOf('tasks'), const Color(0xFFAC8E68)); // Paket 14: braun
    expect(O.accentOf('fitness'), const Color(0xFFFF9F0A)); // Paket 13: orange
    expect(O.accentOf('focus'), const Color(0xFF0A84FF));
    expect(O.accentOf('body'), const Color(0xFF66D4CF));
    expect(O.accentOf('sleep'), const Color(0xFF5E5CE6));
    expect(O.bg, const Color(0xFF1C1C1E));
  });
}
