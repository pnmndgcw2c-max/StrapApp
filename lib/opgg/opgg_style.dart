// OPGG design tokens — Apple's dark system colours (Paket 11).
//
// Kept separate from `ui2/theme.dart` on purpose: OPGG is its own surface and
// should not shift when upstream retunes its palette.



import 'package:flutter/material.dart';

import 'opgg_motion.dart';

export 'opgg_glass.dart' show Glass, GlassFx;
export 'opgg_motion.dart' show Buzz, Press, Reveal, SlideIn, reducedMotion, fromTopTransition;

class O {
  O._();
  // Apple system greys, "Default (Dark)" (Paket 11).
  static const gray = Color(0xFF8E8E93);
  static const gray2 = Color(0xFF636366);
  static const gray3 = Color(0xFF48484A);
  static const gray4 = Color(0xFF3A3A3C);
  static const gray5 = Color(0xFF2C2C2E);
  static const gray6 = Color(0xFF1C1C1E);

  static const bg = gray6; // sheets, text on white
  static const black = Color(0xFF000000); // page background (Paket 12, like Health)
  static const well = Color(0xFF000000); // input fields: systemBackground
  static const tile = gray5;
  static const pill = gray5;
  static const line = Color(0xFF38383A); // separator, Health (Paket 12)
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
  static const purple = Color(0xFFBF5AF2); // (Aufgaben until Paket 14)
  static const brown = Color(0xFFAC8E68); // Aufgaben (Jonas, Paket 14)
  static const cyan = Color(0xFF64D2FF); // (Fitness until Paket 13)
  static const fitness = orange; // Fitness (Jonas, Paket 13)
  static const blue = Color(0xFF0A84FF); // Fokus
  static const mint = Color(0xFF66D4CF); // Körper
  static const indigo = Color(0xFF5E5CE6); // Schlaf
  static const yellow = Color(0xFFFFD60A); // Routinen (Jonas, Paket 17)
  static const nutrition = green; // Ernährung (Jonas, Paket 16)
  static const diary = cyan; // Tagebuch (Jonas, Paket 27)
  static const health = Color(0xFFFF375F); // Gesundheit, Apple Pink (Jonas, Paket 27)

  /// Colour of a tab by its id (`OTab.name`); overview/settings → white.
  static Color accentOf(String tab) => switch (tab) {
        'tasks' => brown,
        'fitness' => fitness,
        'focus' => blue,
        'body' => mint,
        'sleep' => indigo,
        'nutrition' => nutrition,
        'routines' => yellow,
        'diary' => diary,
        'health' => health,
        _ => ink,
      };

  /// Paket 14: colour for what used to be a white surface (bars, sliders,
  /// curves, filled boxes). The tab colour; neutral tabs (Übersicht,
  /// Einstellungen) get the light system grey instead of white.
  static Color tone(Color accent) => accent == ink ? gray : accent;

  /// Paket 14: the selected part of a segmented control or chip row, like
  /// Apple's dark segmented control (Gray2 with white text).
  static const sel = gray2;

  /// Paket 14: tab colour of the top gradient, darkened like Apple Health;
  /// neutral tabs get Gray5.
  static Color glow(Color accent) =>
      accent == ink ? gray5 : Color.lerp(black, accent, .55)!;

  /// Paket 29a: the only font sizes Delta uses, after Apple's text styles —
  /// Caption 2 11 · Caption 12 · Footnote 13 · Subheadline 15 · Body/Headline
  /// 17 · Title 3 20 · Title 2 22 · Title 1 28 · Large Title 34 — plus the
  /// big numbers 40/48/56/64 (timers, weight, sleep). Nothing below 11.
  /// Sizes from 20 up are tracked tighter (about −1.5 to −2 %), see
  /// [trackOf]; big numbers sit on a tight line (height 1–1.1).
  /// `test/opgg_type_test.dart` keeps lib/opgg on these steps.
  static const typeSteps = [11.0, 12.0, 13.0, 15.0, 17.0, 20.0, 22.0, 28.0, 34.0, 40.0, 48.0, 56.0, 64.0];

  /// Paket 29a: letter spacing for a size (Apple: tighter as type grows,
  /// none for small text).
  static double trackOf(double size) => switch (size) {
        < 20 => 0,
        < 22 => -0.3,
        < 28 => -0.4,
        < 34 => -0.5,
        < 40 => -0.7,
        < 48 => -0.8,
        < 56 => -1.0,
        < 64 => -1.1,
        _ => -1.3,
      };

  static const label = TextStyle(
      fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 0.8, color: ink3);
  static const small = TextStyle(fontSize: 12, color: ink3);
  static const body = TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: ink);
  static const tabular = [FontFeature.tabularFigures()];
}

/// The colour of the tab a page belongs to (Paket 11). The shell puts one
/// around each tab's pages; statistics use it for the selected bar.
class TabAccent extends InheritedWidget {
  final Color color;
  final String tab; // Paket 14: tab id (`OTab.name`), for the small symbol in titles
  const TabAccent({super.key, required this.color, this.tab = 'overview', required super.child});
  static Color of(BuildContext c) =>
      c.dependOnInheritedWidgetOfExactType<TabAccent>()?.color ?? O.ink;
  static String tabOf(BuildContext c) =>
      c.dependOnInheritedWidgetOfExactType<TabAccent>()?.tab ?? 'overview';
  @override
  bool updateShouldNotify(TabAccent old) => old.color != color || old.tab != tab;
}

/// Card (Paket 12): solid Gray6 on the black page, like the cards in Apple
/// Health — no transparency, no gradient, no light rim.
BoxDecoration wellDeco({double r = 22}) => BoxDecoration(
      color: O.gray6,
      borderRadius: BorderRadius.circular(r),
    );

/// Tile (Paket 12): a smaller module on the page, solid Gray6 like the cards
/// (Health puts every module on black in Gray6; pills and fields inside use
/// Gray5).
BoxDecoration tileDeco({double r = 16}) => BoxDecoration(
      color: O.gray6,
      borderRadius: BorderRadius.circular(r),
    );

/// Paket 29c: a fixed height that holds text, grown with the iPhone text
/// size (capped at 1.3× in app.dart), so nothing is cut off.
double textRoom(BuildContext c, double h) =>
    h * MediaQuery.textScalerOf(c).scale(100).clamp(100, 130) / 100;

/// Paket 29c: iPhone "Kontrast erhöhen" is on.
bool moreContrast(BuildContext c) => MediaQuery.highContrastOf(c);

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

/// The OPGG background (Paket 12): plain black like Apple Health.
class GlassBackdrop extends StatelessWidget {
  const GlassBackdrop({super.key});
  @override
  Widget build(BuildContext context) =>
      const IgnorePointer(child: ColoredBox(color: O.black));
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

/// Pill segmented control with a sliding thumb, as in the mockup.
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
            // Paket 20c: glides over without overshooting (was 450 ms with
            // a bounce).
            AnimatedPositioned(
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOutCubic,
              left: index * (w + 4),
              top: 0,
              width: w,
              height: height,
              // Paket 14: Gray2 thumb with white text, like Apple's dark
              // segmented control (was a white thumb).
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: O.sel,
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
                  // Paket 20b: dims on touch, like Apple's segmented control.
                  child: Press(
                    shrink: false,
                    onTap: () => onPick(i),
                    child: Center(
                      child: Text(labels[i],
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w500,
                              color: i == index ? O.ink : O.ink3)),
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

/// Primary / grey secondary button. Paket 14: the primary one is tinted in
/// the tab colour like Apple's "tinted" buttons (tab colour at 20 % as the
/// surface, the label in the tab colour); without a tab colour (Übersicht,
/// Einstellungen, Profil, Diktat) Gray4 with a white label. No white surface.
class OButton extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final bool primary;
  final double height;
  final Color? accent; // overrides the tab colour (e.g. a dialog outside the tab)
  /// Paket 29c: what VoiceOver says for a symbol-only label like „+“.
  final String? semanticLabel;
  const OButton(this.label,
      {super.key, this.onTap, this.primary = true, this.height = 54, this.accent, this.semanticLabel});
  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final a = accent ?? TabAccent.of(context);
    final neutral = a == O.ink;
    final fg = !primary || neutral ? O.ink : a;
    // Paket 20b: answers on touch (smaller, dimmer) instead of a ripple.
    final button = Opacity(
      opacity: enabled ? 1 : 0.35,
      child: Press(
        shrink: true,
        onTap: onTap,
        child: Container(
          height: height,
          decoration: BoxDecoration(
            color: primary
                ? (neutral ? O.raised : a.withValues(alpha: .2))
                : null,
            gradient: primary
                ? null
                : const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [O.raised, O.pill],
                  ),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Center(
            child: Text(label,
                style: TextStyle(
                    fontSize: 17,
                    fontWeight: primary ? FontWeight.w600 : FontWeight.w500,
                    color: fg)),
          ),
        ),
      ),
    );
    if (semanticLabel == null) return button;
    return Semantics(
        button: true, enabled: enabled, label: semanticLabel, excludeSemantics: true, child: button);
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
