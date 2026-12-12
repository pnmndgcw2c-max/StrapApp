// Liquid glass for everything that floats over content (Paket 11).
//
// Look (Referenzen "Glass Buttons refractions", "Liquid glass UI"): a clear
// glass body, a light rim that is strong top-left and bottom-right, a soft
// shadow, and real refraction: the content behind bends at the rim like a
// lens. The refraction is our own fragment shader (`shaders/opgg_glass.frag`)
// run as a backdrop filter; Flutter 3.41 + Impeller can do that without a new
// package. Where the shader is not available (no Impeller, load failed, or the
// switch in Einstellungen → Debug is off) the glass falls back to the plain
// blur it had before.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../state/prefs.dart';
import 'opgg_motion.dart';
import 'opgg_style.dart' show O;

/// Loads the refraction shader once and holds the Debug switch.
class GlassFx {
  GlassFx._();
  static const _pref = 'opgg_glass_refract';
  static ui.FragmentProgram? _program;
  static bool _tried = false;

  /// On/off switch (Einstellungen → Debug → „Lichtbrechung“). On by default.
  static final refract = ValueNotifier<bool>(Prefs.getBool(_pref, true));

  static final _loaded = ValueNotifier<bool>(false);

  /// Fires when the switch flips or the shader has loaded.
  static final Listenable changes = Listenable.merge([refract, _loaded]);

  static void setRefract(bool v) {
    Prefs.setBool(_pref, v);
    refract.value = v;
  }

  /// True when the shader is loaded and may be used.
  static bool get ready =>
      _program != null && refract.value && ui.ImageFilter.isShaderFilterSupported;

  /// Start loading; safe to call more than once. The glass redraws when done.
  static Future<void> load() async {
    if (_tried) return;
    _tried = true;
    if (!ui.ImageFilter.isShaderFilterSupported) return;
    try {
      _program = await ui.FragmentProgram.fromAsset('shaders/opgg_glass.frag');
      _loaded.value = true;
    } catch (_) {
      _program = null; // stays on the blur fallback
    }
  }

  static ui.FragmentShader? _shader() {
    try {
      return _program?.fragmentShader();
    } catch (_) {
      return null;
    }
  }
}

/// Liquid glass. Same parameters as the former Milchglas `Glass`, so every
/// floating piece (header buttons, pills, page dots, round buttons, tab list
/// gear, dictation panel) switches over without other changes.
class Glass extends StatefulWidget {
  final Widget child;
  final double radius;
  final double blur;
  final Color? color; // Paket 32: null = O.glassBody (light or dark)
  final Color rim;
  final double? width, height;
  final EdgeInsetsGeometry? padding;

  /// Grows a little and brightens while a finger is on it (buttons).
  final bool press;
  const Glass({
    super.key,
    required this.child,
    this.radius = 999,
    this.blur = 24,
    this.color,
    this.rim = const Color(0x8CFFFFFF), // rim light at its brightest: white 55 %
    this.width,
    this.height,
    this.padding,
    this.press = true,
  });
  @override
  State<Glass> createState() => _GlassState();
}

class _GlassState extends State<Glass> {
  bool _down = false;

  void _set(bool v) {
    if (widget.press && _down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final br = BorderRadius.circular(widget.radius);
    // Paket 29c: with "Kontrast erhöhen" on the iPhone the glass turns into
    // a solid grey button with a clear light border (Flutter cannot ask for
    // "Transparenz reduzieren", so this switch stands in for it).
    if (MediaQuery.highContrastOf(context)) {
      final solid = Container(
        width: widget.width,
        height: widget.height,
        padding: widget.padding,
        decoration: BoxDecoration(
          color: _down ? O.gray4 : O.gray5,
          borderRadius: br,
          border: Border.all(color: O.line, width: 1),
        ),
        child: widget.child,
      );
      if (!widget.press) return solid;
      return Listener(
        onPointerDown: (_) => _set(true),
        onPointerUp: (_) => _set(false),
        onPointerCancel: (_) => _set(false),
        child: solid,
      );
    }
    final body = Container(
      width: widget.width,
      height: widget.height,
      padding: widget.padding,
      decoration: BoxDecoration(
        color: Color.lerp(widget.color ?? O.glassBody, Colors.white, _down ? 0.10 : 0),
        borderRadius: br,
      ),
      child: widget.child,
    );
    final glass = ListenableBuilder(
      listenable: GlassFx.changes,
      builder: (context, _) => CustomPaint(
        painter: _ShadowPainter(widget.radius),
        foregroundPainter: _RimPainter(widget.radius, widget.rim),
        child: ClipRRect(
          borderRadius: br,
          child: GlassFx.ready
              ? _Refract(
                  radius: widget.radius,
                  backdropKey: BackdropGroup.of(context)?.backdropKey,
                  child: body,
                )
              : BackdropFilter.grouped(
                  filter: ui.ImageFilter.blur(sigmaX: widget.blur, sigmaY: widget.blur),
                  child: body,
                ),
        ),
      ),
    );
    if (!widget.press) return glass;
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      // Paket 20b: like every button, the glass gets a little smaller while
      // pressed (was bigger, with a bounce); with "Bewegung reduzieren" it
      // only brightens.
      child: AnimatedScale(
        scale: _down && !reducedMotion(context) ? 0.94 : 1,
        duration: Duration(milliseconds: _down ? 90 : 240),
        curve: Curves.easeOutCubic,
        child: glass,
      ),
    );
  }
}

RRect _rrect(Size s, double radius) {
  final r = math.min(radius, s.shortestSide / 2);
  return RRect.fromRectAndRadius(Offset.zero & s, Radius.circular(r));
}

/// Light rim: bright top-left and bottom-right, almost gone on the sides, plus
/// a faint glow along the top inside the glass.
class _RimPainter extends CustomPainter {
  final double radius;
  final Color rim;
  const _RimPainter(this.radius, this.rim);
  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rr = _rrect(size, radius);
    final rect = Offset.zero & size;
    final a = rim.a;
    Color w(double f) => rim.withValues(alpha: a * f);
    canvas.drawRRect(
      rr.deflate(0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [w(1), w(0.12), w(0.08), w(0.7)],
          stops: const [0, 0.38, 0.62, 1],
        ).createShader(rect),
    );
    // Inner glow at the top: light caught by the curved glass.
    canvas.save();
    canvas.clipRRect(rr);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, size.height * 0.5),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.white.withValues(alpha: 0.10), Colors.white.withValues(alpha: 0)],
        ).createShader(Rect.fromLTWH(0, 0, size.width, size.height * 0.5)),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_RimPainter old) => old.radius != radius || old.rim != rim;
}

/// Soft shadow under the glass, painted only outside its shape so the glass
/// itself does not turn darker (the backdrop filter reads what is below).
class _ShadowPainter extends CustomPainter {
  final double radius;
  const _ShadowPainter(this.radius);
  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rr = _rrect(size, radius);
    canvas.save();
    canvas.clipPath(Path()
      ..fillType = PathFillType.evenOdd
      ..addRect((Offset.zero & size).inflate(40))
      ..addRRect(rr));
    canvas.drawRRect(
      rr.shift(const Offset(0, 5)),
      Paint()
        ..color = Colors.black.withValues(alpha: O.dark ? 0.32 : 0.12)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ShadowPainter old) => old.radius != radius;
}

/// Backdrop filter running the refraction shader. It needs to know where it
/// sits on screen (in physical pixels), so the uniforms are set while
/// painting, when that position is known.
class _Refract extends SingleChildRenderObjectWidget {
  final double radius;
  final BackdropKey? backdropKey;
  const _Refract({required this.radius, this.backdropKey, super.child});
  @override
  RenderObject createRenderObject(BuildContext context) => _RenderRefract(
      radius, MediaQuery.devicePixelRatioOf(context), MediaQuery.sizeOf(context), backdropKey);
  @override
  void updateRenderObject(BuildContext context, _RenderRefract r) {
    r
      ..radius = radius
      ..dpr = MediaQuery.devicePixelRatioOf(context)
      ..screen = MediaQuery.sizeOf(context)
      ..backdropKey = backdropKey;
    r.markNeedsPaint();
  }
}

class _RenderRefract extends RenderProxyBox {
  double radius, dpr;
  Size screen;
  BackdropKey? backdropKey;
  final ui.FragmentShader? _shader = GlassFx._shader();
  _RenderRefract(this.radius, this.dpr, this.screen, this.backdropKey);

  @override
  bool get alwaysNeedsCompositing => _shader != null;

  @override
  BackdropFilterLayer? get layer => super.layer as BackdropFilterLayer?;

  @override
  void paint(PaintingContext context, Offset offset) {
    final s = _shader;
    if (s == null || size.isEmpty) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    final g = localToGlobal(Offset.zero) * dpr;
    final w = size.width * dpr, h = size.height * dpr;
    final half = math.min(w, h) / 2;
    // Uniform order must match shaders/opgg_glass.frag. 0–1 (u_size) are
    // filled in by the engine.
    s
      ..setFloat(0, 0)
      ..setFloat(1, 0)
      ..setFloat(2, g.dx)
      ..setFloat(3, g.dy)
      ..setFloat(4, w)
      ..setFloat(5, h)
      ..setFloat(6, screen.width * dpr)
      ..setFloat(7, screen.height * dpr)
      ..setFloat(8, math.min(radius * dpr, half))
      ..setFloat(9, math.min(16 * dpr, half)) // width of the bending rim
      ..setFloat(10, 10 * dpr) // how far the rim bends the picture
      ..setFloat(11, 1.6 * dpr); // light frost
    layer ??= BackdropFilterLayer();
    layer!
      ..filter = ui.ImageFilter.shader(s)
      ..backdropKey = backdropKey;
    context.pushLayer(layer!, super.paint, offset);
  }

  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }
}
