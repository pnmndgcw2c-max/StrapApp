// OPGG liquid glass (Paket 11): refraction at the rim of a rounded shape,
// used as a backdrop filter (ImageFilter.shader) by lib/opgg/opgg_glass.dart.
//
// The picture behind the glass bends inwards near the rim, like a lens, and
// gets a light frost. Inside the rim band it stays straight.
#include <flutter/runtime_effect.glsl>

uniform vec2 u_size;     // set by the engine: size of the bound texture
uniform vec4 u_rect;     // glass on screen: left, top, width, height (physical px)
uniform vec2 u_screen;   // screen size (physical px)
uniform float u_radius;  // corner radius (px)
uniform float u_edge;    // width of the bending rim band (px)
uniform float u_amount;  // how far the rim pulls the picture (px)
uniform float u_frost;   // frost tap distance (px)

uniform sampler2D u_tex;

out vec4 frag;

float sdRoundRect(vec2 p, vec2 h, float r) {
  vec2 q = abs(p) - h + vec2(r);
  return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

vec4 tap(vec2 px) {
  vec2 uv = clamp(px / u_size, vec2(0.0), vec2(1.0));
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return texture(u_tex, uv);
}

void main() {
  vec2 fc = FlutterFragCoord().xy;
  // The engine hands either the whole screen or just the area around the
  // glass. Whole screen: the glass sits at u_rect. Area only: it is centred.
  bool whole = abs(u_size.x - u_screen.x) < 4.0 && abs(u_size.y - u_screen.y) < 4.0;
  vec2 origin = whole ? u_rect.xy : (u_size - u_rect.zw) * 0.5;
  vec2 h = u_rect.zw * 0.5;
  vec2 p = fc - origin - h; // relative to the centre of the glass
  float r = min(u_radius, min(h.x, h.y));
  float d = sdRoundRect(p, h, r);

  vec2 src = fc;
  if (d < 0.0 && u_edge > 0.0) {
    float t = clamp(1.0 + d / u_edge, 0.0, 1.0); // 1 at the rim, 0 inside
    vec2 e = vec2(1.0, 0.0);
    vec2 n = vec2(sdRoundRect(p + e.xy, h, r) - sdRoundRect(p - e.xy, h, r),
                  sdRoundRect(p + e.yx, h, r) - sdRoundRect(p - e.yx, h, r));
    float len = length(n);
    if (len > 0.0001) {
      n /= len;
      src = fc - n * (t * t * t) * u_amount; // lens: pull from inside
    }
  }

  float f = u_frost;
  vec4 c = tap(src) * 0.36;
  c += (tap(src + vec2(f, 0.0)) + tap(src - vec2(f, 0.0)) +
        tap(src + vec2(0.0, f)) + tap(src - vec2(0.0, f))) * 0.12;
  c += (tap(src + vec2(f, f)) + tap(src - vec2(f, f)) +
        tap(src + vec2(f, -f)) + tap(src + vec2(-f, f))) * 0.04;
  frag = c;
}
