// Paket 9: Notion is the source of everything Jonas enters or keeps. Each
// table is mirrored here as Notion last delivered it, so the app can show
// it at once on start and without connection. A full pull replaces the
// mirror (rows deleted in Notion disappear); between full pulls only rows
// edited since the last pull are fetched and merged.

import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'notion_api.dart';

/// A row as the app keeps it: page id, last edit and the properties as plain
/// values (text, number, select name, date map, relation ids, checkbox).
class NRow {
  final String id;
  final int edited; // epoch ms of last_edited_time
  final int created;
  final Map<String, Object?> p;
  const NRow(this.id, this.edited, this.created, this.p);

  String? s(String k) {
    final v = p[k];
    if (v == null) return null;
    final t = '$v'.trim();
    return t.isEmpty ? null : t;
  }

  num? n(String k) => p[k] is num ? p[k] as num : null;
  bool b(String k) => p[k] == true;

  /// Start (and end) of a date property, local time.
  DateTime? start(String k) => _dt(p[k], 's');
  DateTime? end(String k) => _dt(p[k], 'e');
  static DateTime? _dt(Object? v, String w) =>
      v is Map && v[w] is String ? DateTime.tryParse(v[w] as String)?.toLocal() : null;

  List<String> rel(String k) => [for (final x in (p[k] is List ? p[k] as List : const [])) '$x'];

  Map<String, Object?> toJson() => {'i': id, 'e': edited, 'c': created, 'p': p};
  static NRow? fromJson(Object? j) => j is Map && j['i'] is String
      ? NRow(j['i'] as String, (j['e'] as num?)?.toInt() ?? 0, (j['c'] as num?)?.toInt() ?? 0,
          (j['p'] as Map?)?.cast<String, Object?>() ?? const {})
      : null;

  /// Notion page → row. Unknown property types are left out.
  static NRow fromPage(Map page) {
    final out = <String, Object?>{};
    final props = (page['properties'] as Map?) ?? const {};
    for (final e in props.entries) {
      final v = e.value;
      if (v is! Map) continue;
      final t = v['type'];
      final x = v[t];
      out['${e.key}'] = switch (t) {
        'title' || 'rich_text' => NotionApi.richText(x),
        'number' => x as num?,
        'select' || 'status' => x is Map ? x['name'] as String? : null,
        'multi_select' => [for (final o in (x as List? ?? const [])) if (o is Map) '${o['name']}'],
        'date' => x is Map ? {'s': x['start'], 'e': x['end']} : null,
        'relation' => [for (final o in (x as List? ?? const [])) if (o is Map) '${o['id']}'],
        'checkbox' => x == true,
        'formula' => x is Map ? (x['number'] ?? x['string'] ?? x['boolean']) : null,
        _ => null,
      };
    }
    int ms(Object? s) => DateTime.tryParse('${s ?? ''}')?.millisecondsSinceEpoch ?? 0;
    return NRow('${page['id']}', ms(page['last_edited_time']), ms(page['created_time']), out);
  }
}

String bareId(String id) => id.replaceAll('-', '');

class Mirror {
  final String key;
  Mirror(this.key);

  List<NRow> rows = [];
  int lastFull = 0, lastPull = 0; // epoch ms

  static Directory? _dir;
  Future<File> _file() async {
    _dir ??= await getApplicationSupportDirectory();
    return File('${_dir!.path}/opgg_mirror_$key.json');
  }

  Future<void> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final j = jsonDecode(await f.readAsString());
      if (j is! Map) return;
      lastFull = (j['full'] as num?)?.toInt() ?? 0;
      lastPull = (j['pull'] as num?)?.toInt() ?? 0;
      rows = [
        for (final r in (j['rows'] as List? ?? const []))
          if (NRow.fromJson(r) case final x?) x,
      ];
    } catch (_) {
      rows = [];
    }
  }

  Future<void> save() async {
    try {
      final f = await _file();
      await f.writeAsString(jsonEncode({
        'full': lastFull,
        'pull': lastPull,
        'rows': [for (final r in rows) r.toJson()],
      }));
    } catch (_) {}
  }

  Future<void> clear() async {
    rows = [];
    lastFull = lastPull = 0;
    try {
      final f = await _file();
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// Full pull (replaces) when [full] or the last one is over an hour old,
  /// otherwise only rows edited since the last pull (merged).
  Future<void> pull(NotionApi api, String ds, {bool full = false}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final whole = full || lastFull == 0 || now - lastFull > const Duration(hours: 1).inMilliseconds;
    if (whole) {
      final res = await api.query(ds);
      rows = [for (final r in res) NRow.fromPage(r)];
      lastFull = now;
    } else {
      // Two minutes overlap: Notion rounds last_edited_time to the minute.
      final since = DateTime.fromMillisecondsSinceEpoch(lastPull - 120000).toUtc().toIso8601String();
      final res = await api.query(ds, filter: {
        'timestamp': 'last_edited_time',
        'last_edited_time': {'on_or_after': since},
      });
      final byId = {for (final r in rows) bareId(r.id): r};
      for (final r in res) {
        final x = NRow.fromPage(r);
        byId[bareId(x.id)] = x;
      }
      rows = byId.values.toList();
    }
    lastPull = now;
    await save();
  }

  /// After the app wrote a row itself: keep the mirror current until the
  /// next pull brings Notion's own copy.
  void put(NRow r) {
    rows = [for (final x in rows) if (bareId(x.id) != bareId(r.id)) x, r];
  }

  void drop(String id) {
    rows = [for (final x in rows) if (bareId(x.id) != bareId(id)) x];
  }
}
