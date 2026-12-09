// OPGG Schrift (Paket 29a): every literal font size in lib/opgg is one of the
// fixed steps in `O.typeSteps` (after Apple's text styles), nothing below 11,
// and sizes from 20 up carry their own (tighter) letter spacing.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/opgg/opgg_style.dart';

void main() {
  final files = Directory('lib/opgg')
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  test('font sizes stay on the fixed steps', () {
    final bad = <String>[];
    for (final f in files) {
      final s = f.readAsStringSync();
      for (final m in RegExp(r'fontSize:\s*([^,)]+)').allMatches(s)) {
        for (final n in RegExp(r'\b(\d+(?:\.\d+)?)\b').allMatches(m.group(1)!)) {
          final v = double.parse(n.group(1)!);
          if (!O.typeSteps.contains(v)) bad.add('${f.path}: ${m.group(0)}');
        }
      }
    }
    expect(bad, isEmpty);
  });

  test('large sizes are tracked tighter', () {
    final bad = <String>[];
    for (final f in files) {
      final s = f.readAsStringSync();
      for (final m in RegExp(r'fontSize: (\d+),').allMatches(s)) {
        if (int.parse(m.group(1)!) < 20) continue;
        final st = s.lastIndexOf('TextStyle(', m.start);
        if (st < 0) continue;
        final end = s.indexOf(')', m.end);
        if (!s.substring(st, end).contains('letterSpacing')) {
          bad.add('${f.path}: ${m.group(0)}');
        }
      }
    }
    expect(bad, isEmpty);
  });

  test('trackOf tightens with size, small text untouched', () {
    expect(O.trackOf(13), 0);
    expect(O.trackOf(20), lessThan(0));
    expect(O.trackOf(64), lessThan(O.trackOf(20)));
  });
}
