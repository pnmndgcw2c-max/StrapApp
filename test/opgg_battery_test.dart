// Paket 21b: the Band pill tells how long the band still lasts.
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/notify/battery_forecast.dart';
import 'package:openstrap_edge/opgg/opgg_shell.dart' show battLong, battShort;

void main() {
  test('Akku-Vorhersage kurz und lang', () {
    BatteryForecast inHours(int h) => BatteryForecast(
          samplesUsed: 6,
          spanUsed: const Duration(hours: 3),
          drainPctPerHour: 1,
          currentPct: 50,
          predictedEmptyAt: DateTime.now().add(Duration(hours: h, minutes: 30)),
        );
    expect(battShort(null), isNull);
    expect(battShort(const BatteryForecast.abstain('need_history:have=1,need=4')), isNull);
    expect(battShort(const BatteryForecast.abstain(ForecastNote.charging)), 'lädt');
    expect(battShort(inHours(14)), '14 h');
    expect(battShort(inHours(50)), '2 T');
    expect(battLong(null), 'Reicht bis —');
    expect(battLong(inHours(14)), startsWith('Reicht bis ca. '));
  });
}
