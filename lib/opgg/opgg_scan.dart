// OPGG Paket 30a: Delta's own barcode scanner for Ernährung, in place of
// OpenStrap's scan sheet. Same camera widget from the engine (lib/scan), same
// product formats (no QR codes), nothing recorded: it opens, reads the first
// code and closes.

import 'package:flutter/material.dart';

import '../scan/barcode_reader.dart';
import 'opgg_style.dart';

/// Read one barcode. The digits, or null if the sheet was closed, the camera
/// was refused, or there is no camera.
Future<String?> scanBarcodeDelta(BuildContext context) => showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: O.tile,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (c) => TabAccent(color: O.accentOf('nutrition'), tab: 'nutrition', child: const _ScanSheet()),
    );

class _ScanSheet extends StatelessWidget {
  const _ScanSheet();

  /// What is printed on packaged food. `all` would read QR codes too.
  static const _formats = [
    BarcodeFormat.ean13,
    BarcodeFormat.ean8,
    BarcodeFormat.upcA,
    BarcodeFormat.upcE,
    BarcodeFormat.dataBar,
    BarcodeFormat.dataBarExpanded,
  ];

  @override
  Widget build(BuildContext c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              const Expanded(
                child: Text('Barcode scannen',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, letterSpacing: -0.3, color: O.ink)),
              ),
              Semantics(
                button: true,
                label: 'Schließen',
                excludeSemantics: true,
                child: Press(
                  onTap: () => Navigator.of(c).pop(),
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: const BoxDecoration(color: O.raised, shape: BoxShape.circle),
                    child: const Icon(Icons.close_rounded, size: 18, color: O.ink2),
                  ),
                ),
              ),
            ]),
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: AspectRatio(
                aspectRatio: 1,
                child: Stack(fit: StackFit.expand, children: [
                  BarcodeReaderWidget(
                    formats: _formats,
                    onDetect: (code) => Navigator.of(c).pop(code),
                    errorBuilder: (_, e) => _CameraProblem(e),
                  ),
                  // A quiet frame where the code should go.
                  IgnorePointer(
                    child: Center(
                      child: FractionallySizedBox(
                        widthFactor: .78,
                        heightFactor: .42,
                        child: Container(
                          decoration: BoxDecoration(
                            border: Border.all(color: O.nutrition.withValues(alpha: .8), width: 2),
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                  ),
                ]),
              ),
            ),
            const SizedBox(height: 14),
            const Text(
                'Den Strichcode in den Rahmen halten. Gespeichert wird nichts, gelesen werden nur die Ziffern.',
                style: TextStyle(fontSize: 13, height: 1.4, color: O.ink3)),
          ]),
        ),
      );
}

/// No camera, or no permission: the sheet says which.
class _CameraProblem extends StatelessWidget {
  const _CameraProblem(this.error);
  final BarcodeReaderError error;

  @override
  Widget build(BuildContext c) {
    final denied = error.permissionDenied;
    return ColoredBox(
      color: O.well,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          const Icon(Icons.no_photography_outlined, size: 34, color: O.ink3),
          const SizedBox(height: 12),
          Text(denied ? 'Kein Zugriff auf die Kamera' : 'Die Kamera startet nicht',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: O.ink)),
          const SizedBox(height: 6),
          Text(
              denied
                  ? 'Zum Scannen braucht Delta die Kamera. Erlauben in den iPhone-Einstellungen → Delta → Kamera.'
                  : 'Dieses iPhone hat die Kamera für den Scanner nicht geöffnet.',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, height: 1.4, color: O.ink3)),
          const SizedBox(height: 16),
          SizedBox(
            width: 200,
            child: OButton('Schließen', primary: false, height: 44, onTap: () => Navigator.of(c).pop()),
          ),
        ]),
      ),
    );
  }
}
