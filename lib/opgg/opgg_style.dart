// OPGG design tokens — the dark-grey system from the OPGG mockup.
//
// Kept separate from `ui2/theme.dart` on purpose: OPGG is its own surface and
// should not shift when upstream retunes its palette.

import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

class O {
  O._();
  static const bg = Color(0xFF1D1D20);
  static const well = Color(0xFF17171A);
  static const tile = Color(0xFF27272A);
  static const pill = Color(0xFF2E2E32);
  static const line = Color(0xFF36363A);
  static const raised = Color(0xFF3A3A3E);
  static const raised2 = Color(0xFF303034);
  static const ink = Color(0xFFF4F4F5);
  static const ink2 = Color(0xFFD1D1D6);
  static const ink3 = Color(0xFF9E9EA4);
  static const green = Color(0xFF4CD37E);
  static const orange = Color(0xFFF5A524);
  static const red = Color(0xFFFF5F57);
  static const grey = Color(0xFF5A5A5F);
  static const bar = Color(0xFF6C6C72);
  static const barEmpty = Color(0xFF333337);

  static const label = TextStyle(
      fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 0.8, color: ink3);
  static const small = TextStyle(fontSize: 12, color: ink3);
  static const body = TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: ink);
  static const tabular = [FontFeature.tabularFigures()];
}

/// Card (Paket 7a, Milchglas): half-transparent dark with a fine light rim.
/// Cards sit on the still background (#1d1d20 + two soft light spots), so a
/// real blur behind them would look the same — it is left out for speed.
/// Real blur ([Glass]) is only on what floats over scrolling content.
BoxDecoration wellDeco({double r = 22}) => BoxDecoration(
      color: const Color(0x6B0C0C0E), // rgba(12,12,14,0.42)
      borderRadius: BorderRadius.circular(r),
      border: Border.all(color: const Color(0x12FFFFFF)), // white 7 %
    );

/// Tile inside or beside a card (Milchglas): faint white with the same rim.
BoxDecoration tileDeco({double r = 16}) => BoxDecoration(
      color: const Color(0x0BFFFFFF), // white 4.5 %
      borderRadius: BorderRadius.circular(r),
      border: Border.all(color: const Color(0x12FFFFFF)),
    );

/// Room the shell keeps free for the floating header (top) and the round
/// buttons at the bottom. The shell removes the system padding for its pages
/// (so nested lists don't pick it up) and hands these values down instead.
class PageInsets extends InheritedWidget {
  final double top, bottom;
  const PageInsets({super.key, required this.top, required this.bottom, required super.child});
  static PageInsets? maybeOf(BuildContext c) =>
      c.dependOnInheritedWidgetOfExactType<PageInsets>();
  @override
  bool updateShouldNotify(PageInsets old) => old.top != top || old.bottom != bottom;
}

/// Top of the page content area (below the floating header).
double pageTop(BuildContext c) =>
    PageInsets.maybeOf(c)?.top ?? MediaQuery.paddingOf(c).top;

/// Page padding below the floating header and above the bottom buttons.
EdgeInsets pagePad(BuildContext c, {double extraBottom = 0}) {
  final i = PageInsets.maybeOf(c);
  final p = MediaQuery.paddingOf(c);
  return EdgeInsets.fromLTRB(
      16, (i?.top ?? p.top) + 14, 16, (i?.bottom ?? p.bottom) + 40 + extraBottom);
}

/// Frosted glass for things that float over content (header buttons, page
/// dots, the round tab button, the tab list).
class Glass extends StatelessWidget {
  final Widget child;
  final double radius;
  final double blur;
  final Color color;
  final Color rim;
  final double? width, height;
  final EdgeInsetsGeometry? padding;
  const Glass({
    super.key,
    required this.child,
    this.radius = 999,
    this.blur = 24,
    this.color = const Color(0xB81E1E22), // rgba(30,30,34,0.72)
    this.rim = const Color(0x1AFFFFFF), // white 10 %
    this.width,
    this.height,
    this.padding,
  });
  @override
  Widget build(BuildContext context) {
    final br = BorderRadius.circular(radius);
    return ClipRRect(
      borderRadius: br,
      // Grouped: the shell's BackdropGroup reads the background once for all
      // glass pieces instead of once per piece.
      child: BackdropFilter.grouped(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: Container(
          width: width,
          height: height,
          padding: padding,
          decoration: BoxDecoration(
              color: color, borderRadius: br, border: Border.all(color: rim)),
          child: child,
        ),
      ),
    );
  }
}

/// The OPGG background: #1d1d20 with two soft light spots (mockup 7a).
class GlassBackdrop extends StatelessWidget {
  const GlassBackdrop({super.key});
  static Widget _spot(double size, double alpha) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(colors: [
            Colors.white.withValues(alpha: alpha),
            Colors.white.withValues(alpha: 0),
          ], stops: const [0, 0.7]),
        ),
      );
  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: Stack(children: [
          const Positioned.fill(child: ColoredBox(color: O.bg)),
          Positioned(top: 170, left: -90, child: _spot(320, 0.07)),
          Positioned(top: 520, right: -120, child: _spot(360, 0.055)),
        ]),
      );
}

/// A small round status dot.
/// Status dot. Live states fade softly in and out; grey (off / nothing)
/// and legend dots ([blink] false) stay still.
class Dot extends StatefulWidget {
  final Color color;
  final double size;
  final bool blink;
  const Dot(this.color, {super.key, this.size = 7, this.blink = true});
  @override
  State<Dot> createState() => _DotState();
}

class _DotState extends State<Dot> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1600));

  bool get _live => widget.blink && widget.color != O.grey;

  @override
  void initState() {
    super.initState();
    if (_live) _c.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(Dot old) {
    super.didUpdateWidget(old);
    if (_live && !_c.isAnimating) _c.repeat(reverse: true);
    if (!_live && _c.isAnimating) {
      _c.stop();
      _c.value = 0;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dot = Container(
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle));
    if (!_live) return dot;
    return FadeTransition(
      opacity: Tween(begin: 1.0, end: 0.35)
          .animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut)),
      child: dot,
    );
  }
}

/// Section header: LABEL left, hint right.
class SectionHead extends StatelessWidget {
  final String label;
  final String? hint;
  final Widget? trailing;
  const SectionHead(this.label, {super.key, this.hint, this.trailing});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(children: [
          Text(label, style: O.label),
          const Spacer(),
          if (hint != null)
            Text(hint!, style: const TextStyle(fontSize: 12, color: O.ink2)),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
        ]),
      );
}

/// Pill segmented control (white sliding thumb), as in the mockup.
class Seg extends StatelessWidget {
  final List<String> labels;
  final int index;
  final ValueChanged<int> onPick;
  final double height;
  const Seg(
      {super.key,
      required this.labels,
      required this.index,
      required this.onPick,
      this.height = 40});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
          color: O.pill, borderRadius: BorderRadius.circular(14)),
      child: LayoutBuilder(builder: (c, box) {
        final w = (box.maxWidth - 4 * (labels.length - 1)) / labels.length;
        return SizedBox(
          height: height,
          child: Stack(children: [
            AnimatedPositioned(
              duration: const Duration(milliseconds: 450),
              curve: Curves.easeOutBack,
              left: index * (w + 4),
              top: 0,
              width: w,
              height: height,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [O.ink, Color(0xFFE3E3E6)]),
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
            Row(children: [
              for (var i = 0; i < labels.length; i++) ...[
                if (i > 0) const SizedBox(width: 4),
                SizedBox(
                  width: w,
                  height: height,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => onPick(i),
                    child: Center(
                      child: Text(labels[i],
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              color: i == index ? O.bg : const Color(0xFFA1A1A6))),
                    ),
                  ),
                ),
              ],
            ]),
          ]),
        );
      }),
    );
  }
}

/// White primary / grey secondary button.
class OButton extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final bool primary;
  final double height;
  const OButton(this.label,
      {super.key, this.onTap, this.primary = true, this.height = 54});
  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Opacity(
      opacity: enabled ? 1 : 0.35,
      child: Material(
        color: Colors.transparent,
        child: Ink(
          height: height,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: primary
                  ? const [O.ink, Color(0xFFE2E2E5)]
                  : const [O.raised, O.pill],
            ),
            borderRadius: BorderRadius.circular(16),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onTap,
            child: Center(
              child: Text(label,
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: primary ? FontWeight.w600 : FontWeight.w500,
                      color: primary ? O.bg : O.ink)),
            ),
          ),
        ),
      ),
    );
  }
}

String de(num v, int d) => v.toStringAsFixed(d).replaceAll('.', ',');
String pad2(int n) => n.toString().padLeft(2, '0');
String hhmm(DateTime t) => '${pad2(t.hour)}:${pad2(t.minute)}';
const kWd = ['Mo', 'Di', 'Mi', 'Do', 'Fr', 'Sa', 'So'];
String wdDm(DateTime d) => '${kWd[d.weekday - 1]} ${d.day}.${d.month}.';
/// "heute Nacht" / "Nacht zum Mi" for a night labelled by its wake day.
String nightLabel(DateTime wakeDay) {
  final now = DateTime.now();
  final isToday =
      wakeDay.year == now.year && wakeDay.month == now.month && wakeDay.day == now.day;
  return isToday ? 'letzte Nacht' : 'Nacht zum ${kWd[wakeDay.weekday - 1]}';
}

String hMin(num minutes) {
  final m = minutes.round();
  return m >= 60 ? '${m ~/ 60} h ${pad2(m % 60)}' : '$m min';
}
