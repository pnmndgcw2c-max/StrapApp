// "gespeichert · an Notion" with a 10-second "Rückgängig", as in the mockup.
// One toast at a time; a new one replaces the old (its undo lapses).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'opgg_style.dart';
import 'opgg_sync.dart' show NotionStore;

class OToast extends ChangeNotifier {
  OToast._();
  static final OToast instance = OToast._();

  String? msg;
  VoidCallback? _undo;
  int _at = 0;
  Timer? _tick;

  bool get canUndo => _undo != null;

  /// Paket 8 (12): the capsule under the header shows only briefly; the
  /// undo itself stays at the Sync pill for the whole 10 s. An entry that
  /// can be undone shows "wird gespeichert", other messages their own text.
  static const _kCapsule = Duration(milliseconds: 1500), _kCapsuleInfo = Duration(milliseconds: 2500);
  String? get capsule {
    if (msg == null) return null;
    final age = DateTime.now().millisecondsSinceEpoch - _at;
    if (canUndo) return age < _kCapsule.inMilliseconds ? 'wird gespeichert' : null;
    return age < _kCapsuleInfo.inMilliseconds ? msg : null;
  }
  int get secondsLeft {
    final left = NotionStore.kUndoWindow.inMilliseconds -
        (DateTime.now().millisecondsSinceEpoch - _at);
    return (left / 1000).ceil().clamp(0, 99);
  }

  /// Paket 10 (Diktat): while set, [show] only collects – the dictation
  /// then shows one capsule for all its commands with one Rückgängig.
  List<(String, VoidCallback?)>? collect;

  void show(String message, {VoidCallback? undo}) {
    final c = collect;
    if (c != null) {
      c.add((message, undo));
      return;
    }
    msg = message;
    _undo = undo;
    _at = DateTime.now().millisecondsSinceEpoch;
    _tick?.cancel();
    final life = undo == null ? _kCapsuleInfo : NotionStore.kUndoWindow;
    _tick = Timer.periodic(const Duration(milliseconds: 250), (t) {
      if (DateTime.now().millisecondsSinceEpoch - _at >= life.inMilliseconds) {
        t.cancel();
        msg = null;
        _undo = null;
      }
      notifyListeners();
    });
    notifyListeners();
  }

  void undo() {
    final u = _undo;
    _tick?.cancel();
    msg = null;
    _undo = null;
    notifyListeners();
    if (u != null) {
      HapticFeedback.mediumImpact();
      u();
    }
  }
}

/// Paket 8a/12: small capsule under the header, shown only briefly. Undo no longer sits here –
/// while an entry can be taken back, the Sync pill carries the mark and its
/// popover offers "Rückgängig".
class ToastBar extends StatelessWidget {
  final Color dot;
  final double top;
  const ToastBar({super.key, required this.dot, required this.top});
  @override
  Widget build(BuildContext context) {
    final t = OToast.instance;
    return ListenableBuilder(
      listenable: t,
      builder: (context, _) {
        final m = t.capsule;
        return AnimatedPositioned(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          left: 0,
          right: 0,
          top: m == null ? top - 60 : top,
          child: IgnorePointer(
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 180),
              opacity: m == null ? 0 : 1,
              child: Center(
                child: m == null
                    ? const SizedBox.shrink()
                    : Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        constraints: const BoxConstraints(maxWidth: 300),
                        decoration: BoxDecoration(
                          color: O.raised,
                          borderRadius: BorderRadius.circular(999),
                          boxShadow: const [
                            BoxShadow(color: Color(0x66000000), blurRadius: 18, offset: Offset(0, 6))
                          ],
                        ),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Dot(dot, blink: false),
                          const SizedBox(width: 8),
                          Flexible(
                              child: Text(m,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12, color: O.ink))),
                        ]),
                      ),
              ),
            ),
          ),
        );
      },
    );
  }
}
