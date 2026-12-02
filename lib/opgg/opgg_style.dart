// OPGG design tokens — Apple's dark system colours (Paket 11).
//
// Kept separate from `ui2/theme.dart` on purpose: OPGG is its own surface and
// should not shift when upstream retunes its palette.



import 'package:flutter/material.dart';

export 'opgg_glass.dart' show Glass, GlassFx;

class O {
  O._();
  // Apple system greys, "Default (Dark)" (Paket 11).
  static const gray = Color(0xFF8E8E93);
  static const gray2 = Color(0xFF636366);
  static const gray3 = Color(0xFF48484A);
  static const gray4 = Color(0xFF3A3A3C);
  static const gray5 = Color(0xFF2C2C2E);
  static const gray6 = Color(0xFF1C1C1E);

  static const bg = gray6;
  static const well = Color(0xFF000000); // input fields: systemBackground
  static const tile = gray5;
  static const pill = gray5;
  static const line = gray4;
  static const raised = gray4;
  static const raised2 = gray5;
  static const ink = Color(0xFFFFFFFF);
  static const ink2 = Color(0xFFD1D1D6);
  static const ink3 = gray;
  static const inkLight = Color(0xFFE5E5EA); // light Gray5, end of white gradients
  static const dim = gray3; // empty boxes, idle dots
  static const muted = gray2; // done / paused text

  // Signal colours, Apple "Default (Dark)".
  static const green = Color(0xFF30D158);
  static const orange = Color(0xFFFF9F0A);
  static const red = Color(0xFFFF453A);
  static const grey = gray2;
  static const bar = gray2;
  static const barEmpty = gray5;

  // Tab colours (Paket 11, Jonas 02.12.). The overview stays neutral.
  static const purple = Color(0xFFBF5AF2); // Aufgaben
  static const cyan = Color(0xFF64D2FF); // Fitness
  static const blue = Color(0xFF0A84FF); // Fokus
  static const mint = Color(0xFF66D4CF); // Körper
  static const indigo = Color(0xFF5E5CE6); // Schlaf

  /// Colour of a tab by its id (`OTab.name`); overview/settings → white.
  static Color accentOf(String tab) => switch (tab) {
        'tasks' => purple,
        'fitness' => cyan,
        'focus' => blue,
        'body' => mint,
        'sleep' => indigo,
        _ => ink,
      };

  static const label = TextStyle(
      fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 0.8, color: ink3);
  static const small = TextStyle(fontSize: 12, color: ink3);
  static const body = TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: ink);
  static const tabular = [FontFeature.tabularFigures()];
}

/// The colour of the tab a page belongs to (Paket 11). The shell puts one
/// around each tab's pages; statistics use it for the selected bar.
class TabAccent extends InheritedWidget {
  final Color color;
  const TabAccent({super.key, required this.color, required super.child});
  static Color of(BuildContext c) =>
      c.dependOnInheritedWidgetOfExactType<TabAccent>()?.color ?? O.ink;
  @override
  bool updateShouldNotify(TabAccent old) => old.color != color;
}

/// Card (Paket 7a/11): half-transparent dark with a fine light rim; since
/// Paket 11 a little lighter towards the top-left, where the light comes from
/// (like the glass buttons). Cards sit on the still background, so a real
/// blur behind them would look the same — it is left out for speed.
/// Real glass ([Glass]) is only on what floats over scrolling content.
BoxDecoration wellDeco({double r = 22}) => BoxDecoration(
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0x6B3A3A3C), Color(0x6B0C0C0E), Color(0x6B0C0C0E)],
        stops: [0, 0.45, 1],
      ),
      borderRadius: BorderRadius.circular(r),
      border: Border.all(color: const Color(0x17FFFFFF)), // white 9 %
    );

/// Tile inside or beside a card: faint white with the same rim and light.
BoxDecoration tileDeco({double r = 16}) => BoxDecoration(
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0x14FFFFFF), Color(0x09FFFFFF)],
      ),
      borderRadius: BorderRadius.circular(r),
      border: Border.all(color: const Color(0x17FFFFFF)),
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

/// The OPGG background: Gray6 #1c1c1e with two soft light spots (7a/11).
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
                      colors: [O.ink, O.inkLight]),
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
                              color: i == index ? O.bg : O.ink3)),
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
                  ? const [O.ink, O.inkLight]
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
