// OPGG Paket 30a/30c: pairing the band, as Delta's own page instead of
// OpenStrap's RePair/DevicePicker. Pairing itself is OpenStrap's engine
// (AppState: AccessorySetupKit picker on iOS 18+, otherwise a scan); this file
// is only the screen. The failure cases and their advice follow OpenStrap's
// pairing screen (bluetooth blocked, nothing in range, bond refused,
// cancelled, failed with the raw message), written for the WHOOP 4.0.
//
// [PairPanel] is the body, used on its own page ([OpggPairPage], from the
// header and the settings) and inside the first-start flow (opgg_welcome).

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../ble/ble_state.dart' show BleBlocker, BleUnavailableException, classifyBleBlocker;
import '../state/app_state.dart';
import 'opgg_style.dart';
import 'opgg_sync.dart' show NotionStore;

enum PairStep { idle, scanning, blocked, notFound, bondRefused, cancelled, failed, paired }

/// The phone-side blocker behind a pairing error, or null when the failure is
/// about the band (same rule as OpenStrap's `pairBlocker`).
BleBlocker? pairBlockerOf(Object error) =>
    error is BleUnavailableException ? error.blocker : classifyBleBlocker(error: error);

/// Sort a pairing error into a step (same rule as OpenStrap's
/// `classifyPairError`): phone-side first, then cancelled, then bond refused.
PairStep pairStepOf(Object error, {int bondRefusals = 0}) {
  if (pairBlockerOf(error) != null) return PairStep.blocked;
  final s = error.toString().toLowerCase();
  if (s.contains('cancel') || s.contains('dismiss')) return PairStep.cancelled;
  if (bondRefusals > 0 || s.contains('bond') || s.contains('encrypt')) return PairStep.bondRefused;
  return PairStep.failed;
}

/// Title and text for a step, in Delta's words.
(String, String) pairText(PairStep s, [BleBlocker? b]) => switch (s) {
      PairStep.idle => (
          'Band in den Kopplungsmodus',
          'Band vom Handgelenk nehmen und schnell und mehrmals auf die Oberseite tippen, '
              'bis es blau blinkt. iPhone in der Nähe halten.'
        ),
      PairStep.scanning => (
          'Suche dein Band …',
          'Kommt das Band gerade vom Ladegerät, kann es bis zu einer halben Minute dauern.'
        ),
      PairStep.blocked => switch (b) {
          BleBlocker.adapterOff => (
              'Bluetooth ist aus',
              'Im Kontrollzentrum oder in den iPhone-Einstellungen Bluetooth einschalten, dann nochmal versuchen.'
            ),
          BleBlocker.unsupported => (
              'Kein Bluetooth',
              'Dieses Gerät kann sich nicht mit dem Band verbinden.'
            ),
          _ => (
              'Delta darf Bluetooth nicht nutzen',
              'In den iPhone-Einstellungen → Delta → Bluetooth erlauben, dann nochmal versuchen.'
            ),
        },
      PairStep.notFound => (
          'Kein Band in Reichweite',
          'Das Band ist nur zu sehen, wenn es wach ist und mit keinem anderen Handy verbunden ist.'
        ),
      PairStep.bondRefused => (
          'Das Band hat die Kopplung abgelehnt',
          'Meist liegt eine alte Kopplung auf diesem iPhone, kein Defekt am Band.'
        ),
      PairStep.cancelled => (
          'Kopplung abgebrochen',
          'Die Auswahl wurde geschlossen, bevor ein Band gewählt war.'
        ),
      PairStep.failed => (
          'Kopplung nicht fertig',
          'Das Band war erreichbar, aber die Verbindung kam nicht ganz zustande.'
        ),
      PairStep.paired => (
          'Gekoppelt',
          'Delta holt jetzt die ersten Daten vom Band.'
        ),
    };

/// What to do about a step, when there is something to do.
(String, List<String>)? pairAdvice(PairStep s) => switch (s) {
      PairStep.notFound => (
          'Drei Gründe, warum das Band nicht antwortet',
          [
            'Es liegt noch auf dem Ladegerät.',
            'Es ist zu weit weg.',
            'Es ist noch mit einem anderen Handy oder der WHOOP-App verbunden: dort beenden und nochmal suchen.',
          ]
        ),
      PairStep.bondRefused => (
          'So geht es weiter',
          [
            'iPhone-Einstellungen → Bluetooth öffnen.',
            'Beim WHOOP auf ⓘ tippen und „Dieses Gerät ignorieren“.',
            'Zurück zu Delta und „Nochmal versuchen“.',
          ]
        ),
      PairStep.failed => (
          'So geht es weiter',
          [
            'Band wieder in den Kopplungsmodus bringen (blinkt blau).',
            'Dann „Nochmal versuchen“.',
          ]
        ),
      _ => null,
    };

/// The pairing body: a status card, advice when something went wrong, and the
/// one button. [onPaired] runs once the band is saved.
class PairPanel extends StatefulWidget {
  final VoidCallback? onPaired;
  const PairPanel({super.key, this.onPaired});
  @override
  State<PairPanel> createState() => _PairPanelState();
}

class _PairPanelState extends State<PairPanel> {
  PairStep _step = PairStep.idle;
  BleBlocker? _blocker;
  String _detail = '';

  Future<void> _pair() async {
    final app = context.read<AppState>();
    setState(() {
      _step = PairStep.scanning;
      _blocker = null;
      _detail = '';
    });
    try {
      if (await app.accessorySetupSupported()) {
        await app.pairViaAccessorySetup();
      } else {
        final found = await app.scanForBand();
        if (!mounted) return;
        if (found == null) {
          setState(() => _step = PairStep.notFound);
          Buzz.error();
          return;
        }
        await app.pairWith(found);
      }
      if (!mounted) return;
      setState(() => _step = PairStep.paired);
      Buzz.done();
      NotionStore.instance.addLog('Band', true, 'Band gekoppelt');
      widget.onPaired?.call();
    } catch (e) {
      if (!mounted) return;
      final step = pairStepOf(e, bondRefusals: app.device.bondRefusals);
      setState(() {
        _blocker = pairBlockerOf(e);
        _step = step;
        _detail = '$e';
      });
      if (step != PairStep.cancelled) {
        Buzz.error();
        NotionStore.instance.addLog('Band', false, 'Koppeln: ${pairText(step, _blocker).$1}');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final (title, text) = pairText(_step, _blocker);
    final advice = pairAdvice(_step);
    final busy = _step == PairStep.scanning;
    final bad = switch (_step) {
      PairStep.blocked || PairStep.notFound || PairStep.bondRefused || PairStep.failed => true,
      _ => false,
    };
    final color = _step == PairStep.paired ? O.green : (bad ? O.orange : O.blue);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        padding: const EdgeInsets.all(16),
        decoration: tileDeco(),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: color.withValues(alpha: .18), shape: BoxShape.circle),
            child: busy
                ? Padding(
                    padding: const EdgeInsets.all(12),
                    child: CircularProgressIndicator(strokeWidth: 2.2, color: color),
                  )
                : Icon(
                    _step == PairStep.paired
                        ? Icons.check_rounded
                        : bad
                            ? Icons.priority_high_rounded
                            : Icons.watch_outlined,
                    size: 22,
                    color: color),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: O.ink)),
              const SizedBox(height: 4),
              Text(text, style: const TextStyle(fontSize: 15, height: 1.4, color: O.ink2)),
            ]),
          ),
        ]),
      ),
      if (advice != null) ...[
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: tileDeco(),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(advice.$1, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: O.ink)),
            const SizedBox(height: 8),
            for (var i = 0; i < advice.$2.length; i++)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(
                      width: 22,
                      child: Text('${i + 1}.', style: const TextStyle(fontSize: 15, color: O.ink3))),
                  Expanded(
                      child: Text(advice.$2[i], style: const TextStyle(fontSize: 15, height: 1.4, color: O.ink2))),
                ]),
              ),
          ]),
        ),
      ],
      if (_detail.isNotEmpty && (_step == PairStep.failed || _step == PairStep.bondRefused)) ...[
        const SizedBox(height: 10),
        // The raw message: useless to read, useful in a bug report.
        Text(_detail, style: const TextStyle(fontSize: 11, height: 1.35, color: O.ink3)),
      ],
      const SizedBox(height: 12),
      const Text(
          'Das Band nie wieder mit der WHOOP-App verbinden, sonst drohen Firmware-Updates.',
          style: TextStyle(fontSize: 12, height: 1.4, color: O.ink3)),
      const SizedBox(height: 18),
      if (_step != PairStep.paired)
        OButton(
          switch (_step) {
            PairStep.idle => 'Band suchen',
            PairStep.scanning => 'Suche läuft …',
            PairStep.cancelled => 'Auswahl nochmal öffnen',
            _ => 'Nochmal versuchen',
          },
          accent: O.blue,
          onTap: busy || _blocker == BleBlocker.unsupported ? null : _pair,
        ),
    ]);
  }
}

/// Own page for pairing (from the header placeholder and Einstellungen → Band).
/// Closes itself once the band is paired.
class OpggPairPage extends StatelessWidget {
  const OpggPairPage({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const OpggPairPage()));

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Scaffold(
      backgroundColor: O.black,
      body: ListView(
        padding: EdgeInsets.fromLTRB(20, top + 8, 20, 40),
        children: [
          Row(children: [
            const Expanded(
              child: Text('Band koppeln',
                  style: TextStyle(fontSize: 34, fontWeight: FontWeight.w700, letterSpacing: -0.5, color: O.ink)),
            ),
            SizedBox(
              width: 104,
              child: OButton('Schließen', primary: false, height: 34, onTap: () => Navigator.of(context).maybePop()),
            ),
          ]),
          const SizedBox(height: 18),
          PairPanel(onPaired: () {
            Future<void>.delayed(const Duration(milliseconds: 900), () {
              if (context.mounted) Navigator.of(context).maybePop();
            });
          }),
        ],
      ),
    );
  }
}
