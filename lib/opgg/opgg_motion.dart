// Motion and touch response like Apple's (Paket 20).
//
// - `Press`: every button answers on touch-down (smaller and dimmer), not on
//   release; replaces Material's ink ripple.
// - `Reveal`: an overlay grows out of the button that opened it and shrinks
//   back into it, on a critically damped spring (no overshoot) that can be
//   reversed mid-way without a jump.
// - `reducedMotion`: the iPhone setting "Bewegung reduzieren"; then overlays
//   only fade and buttons only dim.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter/widgets.dart';

/// Paket 29d: one rule for the phone's vibration (Apple: feedback only where
/// it means something, never just for opening a window).
/// - [pick]: a choice clicks into place (segment, wheel, slider step, chip).
/// - [done]: something is done or saved (check off, set, start, save, undo).
/// - [alert]: a timer ran out (rest between sets, focus block).
/// - [error]: something did not work (missing input, not understood).
/// Holding Band/Sync keeps its own pattern (Bleibt-bewusst-so).
class Buzz {
  Buzz._();
  static void pick() => HapticFeedback.selectionClick();
  static void done() => HapticFeedback.mediumImpact();
  static void alert() => HapticFeedback.heavyImpact();
  static Future<void> error() async {
    await HapticFeedback.heavyImpact();
    await Future<void>.delayed(const Duration(milliseconds: 90));
    await HapticFeedback.heavyImpact();
  }
}

/// True when the iPhone asks for less motion (Bedienungshilfen → Bewegung).
bool reducedMotion(BuildContext c) => MediaQuery.maybeDisableAnimationsOf(c) ?? false;

/// Apple's spring with damping ratio 1.0 (no overshoot) and the given
/// response in seconds (Paket 20: 0.3 for overlays).
SpringDescription appleSpring({double response = 0.3}) {
  final k = math.pow(2 * math.pi / response, 2).toDouble();
  return SpringDescription.withDampingRatio(mass: 1, stiffness: k, ratio: 1);
}

/// Touch response for anything tappable (Paket 20b). Answers the moment the
/// finger lands: the child shrinks a little ([shrink]) and dims. Lifting
/// lets it settle back. A tap that is over before the highlight was seen
/// still shows it briefly. In a list, scrolling cancels the highlight.
///
/// Takes the same arguments the former `InkWell`s used; [borderRadius] is
/// accepted for that reason and not needed. Rows (no [borderRadius]) only
/// dim by default, rounded buttons also shrink.
class Press extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap, onLongPress;
  final BorderRadius? borderRadius;
  final bool? shrink;
  /// Paket 29c: VoiceOver name, for buttons that only show a symbol.
  final String? semanticLabel;
  const Press(
      {super.key,
      required this.child,
      this.onTap,
      this.onLongPress,
      this.borderRadius,
      this.shrink,
      this.semanticLabel});
  @override
  State<Press> createState() => _PressState();
}

class _PressState extends State<Press> {
  bool _down = false;
  DateTime _since = DateTime(0);
  Timer? _late;

  bool get _enabled => widget.onTap != null || widget.onLongPress != null;

  void _press() {
    _late?.cancel();
    _since = DateTime.now();
    if (!_down) setState(() => _down = true);
  }

  void _release() {
    if (!_down) return;
    // Keep a quick tap visible for at least 90 ms.
    final left = 90 - DateTime.now().difference(_since).inMilliseconds;
    _late?.cancel();
    if (left > 0) {
      _late = Timer(Duration(milliseconds: left), () {
        if (mounted) setState(() => _down = false);
      });
    } else {
      setState(() => _down = false);
    }
  }

  @override
  void dispose() {
    _late?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shrink = (widget.shrink ?? widget.borderRadius != null) && !reducedMotion(context);
    // In fast, out slower: the press lands at once, the release settles.
    final d = Duration(milliseconds: _down ? 90 : 240);
    final g = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: _enabled ? (_) => _press() : null,
      onTapUp: _enabled ? (_) => _release() : null,
      onTapCancel: _enabled ? _release : null,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress == null
          ? null
          : () {
              _release();
              widget.onLongPress!();
            },
      child: AnimatedOpacity(
        opacity: _down ? 0.6 : 1,
        duration: d,
        curve: Curves.easeOutCubic,
        child: AnimatedScale(
          scale: _down && shrink ? 0.96 : 1,
          duration: d,
          curve: Curves.easeOutCubic,
          child: widget.child,
        ),
      ),
    );
    if (widget.semanticLabel == null) return g;
    return Semantics(button: true, label: widget.semanticLabel, child: g);
  }
}

/// An overlay that grows out of the point it was opened from ([from], e.g.
/// the round button bottom right) and shrinks back into it (Paket 20a).
/// Runs on [appleSpring]; tapping again mid-way turns it around from where
/// it is, with its current speed. While closing it lets touches through and
/// keeps showing what it showed when it was open.
class Reveal extends StatefulWidget {
  final bool open;
  final Alignment from;
  final Widget child;
  const Reveal({super.key, required this.open, required this.from, required this.child});
  @override
  State<Reveal> createState() => _RevealState();
}

class _RevealState extends State<Reveal> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, value: widget.open ? 1 : 0, lowerBound: -0.1, upperBound: 1.1);
  late Widget _last = widget.child;

  @override
  void didUpdateWidget(Reveal old) {
    super.didUpdateWidget(old);
    if (widget.open) _last = widget.child;
    if (widget.open != old.open) _run(widget.open ? 1 : 0);
  }

  void _run(double to) {
    if (reducedMotion(context)) {
      _c.animateTo(to, duration: const Duration(milliseconds: 200), curve: Curves.linear);
    } else {
      _c.animateWith(SpringSimulation(appleSpring(), _c.value, to, _c.velocity));
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = reducedMotion(context);
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) {
        final t = _c.value.clamp(0.0, 1.0);
        if (!widget.open && t < 0.01) return const SizedBox.shrink();
        Widget w = Opacity(opacity: t, child: child);
        if (!still) {
          w = Transform.scale(scale: 0.9 + 0.1 * t, alignment: widget.from, child: w);
        }
        return IgnorePointer(ignoring: !widget.open, child: w);
      },
      child: widget.open ? widget.child : _last,
    );
  }
}

/// Paket 21c (F25, Jonas 06.12.): the tab list no longer grows out of the
/// round button — that came too abruptly. It slides in calmly from the right
/// edge and goes back out to the right, on the same critically damped spring
/// with a slower response; reversible mid-way. With "Bewegung reduzieren" it
/// only fades (Apple Health shows it without motion).
class SlideIn extends StatefulWidget {
  final bool open;
  final Widget child;
  final double response;
  const SlideIn({super.key, required this.open, required this.child, this.response = 0.45});
  @override
  State<SlideIn> createState() => _SlideInState();
}

class _SlideInState extends State<SlideIn> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, value: widget.open ? 1 : 0, lowerBound: -0.1, upperBound: 1.1);
  late Widget _last = widget.child;

  @override
  void didUpdateWidget(SlideIn old) {
    super.didUpdateWidget(old);
    if (widget.open) _last = widget.child;
    if (widget.open != old.open) {
      final to = widget.open ? 1.0 : 0.0;
      if (reducedMotion(context)) {
        _c.animateTo(to, duration: const Duration(milliseconds: 200), curve: Curves.linear);
      } else {
        _c.animateWith(SpringSimulation(appleSpring(response: widget.response), _c.value, to, _c.velocity));
      }
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = reducedMotion(context);
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) {
        final t = _c.value.clamp(0.0, 1.0);
        if (!widget.open && t < 0.01) return const SizedBox.shrink();
        Widget w = child!;
        if (still) {
          w = Opacity(opacity: t, child: w);
        } else {
          // Only the last stretch fades, so the list reads as one sheet moving.
          w = FractionalTranslation(
            translation: Offset(1 - t, 0),
            child: Opacity(opacity: (0.4 + 0.6 * t).clamp(0.0, 1.0), child: w),
          );
        }
        return IgnorePointer(ignoring: !widget.open, child: w);
      },
      child: widget.open ? widget.child : _last,
    );
  }
}

/// Settings come down from the gear and go back up (Paket 20a); everything
/// else in that switcher only fades. With "Bewegung reduzieren" all fade.
Widget fromTopTransition(Widget child, Animation<double> a, {required Key slideKey}) {
  final fade = FadeTransition(opacity: a, child: child);
  if (child.key != slideKey) return fade;
  return Builder(
    builder: (c) => reducedMotion(c)
        ? fade
        : SlideTransition(
            position: Tween(begin: const Offset(0, -0.04), end: Offset.zero).animate(a),
            child: fade),
  );
}
