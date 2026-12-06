import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/opgg/opgg_pins.dart';
import 'package:openstrap_edge/state/prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs.reload();
  });

  test('ohne eigene Auswahl: die sechs Standard-Karten', () {
    expect(pinnedIds(), kDefaultPins);
  });

  test('Auswahl bleibt, auch leer, unbekannte Karten fallen weg', () {
    savePins(['kcal', 'energie']);
    expect(pinnedIds(), ['kcal', 'energie']);
    savePins([]);
    expect(pinnedIds(), isEmpty);
    savePins(['gibtsnicht', 'puls']);
    expect(pinnedIds(), ['puls']);
  });

  test('jede Karte hat eine eigene Id und einen echten Tab', () {
    final ids = kPins.map((p) => p.id).toList();
    expect(ids.toSet().length, ids.length);
    const tabs = {'overview', 'tasks', 'routines', 'fitness', 'focus', 'body', 'nutrition', 'diary', 'health', 'sleep'};
    for (final p in kPins) {
      expect(tabs, contains(p.tab));
    }
    for (final id in kDefaultPins) {
      expect(ids, contains(id));
    }
  });
}
