// Tab symbols (Paket 12), in their own file since Paket 14 so the charts can
// put the small symbol of a tab in front of a title.

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'opgg_style.dart';

/// Tab symbols (Paket 12): filled silhouettes like Apple Health, drawn in
/// `Ausgaben/Design/2026-12-03_Tab-Symbole` and picked by Jonas. Most come from
/// the Cupertino font (same shapes as Apple's SF Symbols); the rest are 24×24
/// SVGs. The gear stays the line drawing from the mockup.
const kTabIcons = <String, IconData>{
  'tasks': CupertinoIcons.square_list_fill,
  'fitness': CupertinoIcons.flame_fill,
  'sleep': CupertinoIcons.bed_double_fill,
  'wind': CupertinoIcons.sunset_fill,
};
const kTabGlyphs = {
  // four tiles, the top-left one a triangle with the same round corners
  'overview':
      '<svg viewBox="0 0 24 24" fill="#ffffff"><path d="M7 5.2 L8.8 8.8 L5.2 8.8 Z" stroke="#ffffff" stroke-width="4.4" stroke-linejoin="round"/><rect x="13" y="3" width="8" height="8" rx="2.2"/><rect x="3" y="13" width="8" height="8" rx="2.2"/><rect x="13" y="13" width="8" height="8" rx="2.2"/></svg>',
  // head in profile, like Health "Mental Wellbeing"
  'focus':
      '<svg viewBox="0 0 24 24" fill="#ffffff"><path d="M9.2 21.5v-3.1C6.4 17 4.4 14.1 4.4 10.7 4.4 6 8.2 2.4 12.9 2.4c4.2 0 7.4 3 7.4 6.9l1.5 3c.3.6-.1 1.2-.7 1.2h-1v2.5c0 1.2-1 2.1-2.1 2.1h-1.4v3.4z"/></svg>',
  // figure with arms out, like Health "Body Measurements"
  'body':
      '<svg viewBox="0 0 24 24" fill="none" stroke="#ffffff" stroke-width="2.8" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="3.9" r="2" fill="#ffffff" stroke="none"/><path d="M4.5 8.2 L12 9.6 L19.5 8.2M12 9.6v4.6M12 14.2 L9 21M12 14.2 L15 21"/></svg>',
  // apple with a leaf (Paket 16, prototype 04.12.)
  'nutrition':
      '<svg viewBox="0 0 24 24" fill="#ffffff"><path d="M15.6 2.2c.2 1.6-.9 3.1-2.4 3.4-.2-1.5.9-3 2.4-3.4zM12 7.1c1-.6 2.3-1.1 3.6-1.1 3.2 0 5.1 2.6 5.1 6.2 0 4.6-3.2 9.6-6 9.6-1 0-1.6-.5-2.7-.5s-1.7.5-2.7.5c-2.8 0-6-5-6-9.6C3.3 8.6 5.2 6 8.4 6c1.3 0 2.6.5 3.6 1.1z"/></svg>',
  // two circular arrows (Paket 17, prototype 04.12.)
  'routines':
      '<svg viewBox="0 0 24 24" fill="#ffffff"><path d="M12 3a9 9 0 0 1 8.5 6h-2.2A7 7 0 0 0 5.6 8.5L8 11H2V5l2.2 2.2A9 9 0 0 1 12 3zm-8.5 12h2.2a7 7 0 0 0 12.7.5L16 13h6v6l-2.2-2.2A9 9 0 0 1 3.5 15z"/></svg>',
  // book with a bookmark (Paket 27, mockup draft A)
  'diary':
      '<svg viewBox="0 0 24 24" fill="#ffffff" fill-rule="evenodd"><path fill-rule="evenodd" d="M6.5 2.5h11A2.5 2.5 0 0 1 20 5v14.5a2 2 0 0 1-2 2H6.5A2.5 2.5 0 0 1 4 19V5a2.5 2.5 0 0 1 2.5-2.5zM13 2.5v7.5l2-1.6 2 1.6V2.5z"/></svg>',
  // plain heart (Paket 27)
  'health':
      '<svg viewBox="0 0 24 24" fill="#ffffff"><path d="M12 21s-7.5-4.6-9.6-9.3C1 8.3 3.1 4.5 6.7 4.5c2.1 0 3.6 1.1 4.6 2.6 1-1.5 2.5-2.6 4.6-2.6 3.6 0 5.7 3.8 4.3 7.2C19.5 16.4 12 21 12 21z"/></svg>',
  'settings':
      '<svg viewBox="0 0 24 24" fill="none" stroke="#ffffff" stroke-width="2.4" stroke-linecap="round"><circle cx="12" cy="12" r="3.2"/><path d="M12 2.5v3M12 18.5v3M2.5 12h3M18.5 12h3M5.3 5.3l2.1 2.1M16.6 16.6l2.1 2.1M5.3 18.7l2.1-2.1M16.6 7.4l2.1-2.1"/></svg>',
};

class Glyph extends StatelessWidget {
  final String id;
  final double size;
  final Color? color;
  const Glyph(this.id, {super.key, this.size = 16, this.color});
  @override
  Widget build(BuildContext context) {
    final icon = kTabIcons[id];
    if (icon != null) return Icon(icon, size: size, color: color ?? O.ink);
    return SvgPicture.string(kTabGlyphs[id]!,
        width: size,
        height: size,
        colorFilter: ColorFilter.mode(color ?? O.ink, BlendMode.srcIn)); // Paket 32: black in light mode
  }
}

