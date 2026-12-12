// Minimal Notion REST client for OPGG (API version 2025-09-03: databases are
// containers, rows live in data sources). Only what OPGG needs: find the
// shared "OPGG" page, create the two databases on it, query and write rows.
//
// The integration secret is entered in the app and kept in the iOS keychain;
// it is never part of the repo or of any log line.

import 'dart:convert';

import 'package:http/http.dart' as http;

const kNotionVersion = '2025-09-03';

class NotionError implements Exception {
  final int status;
  final String code, message;
  NotionError(this.status, this.code, this.message);

  /// Short German text for the UI.
  String get human => switch (status) {
        0 => 'Keine Verbindung zu Notion',
        401 => 'Schlüssel ungültig',
        403 => 'Integration hat keinen Zugriff',
        404 => 'Nicht gefunden – ist die Seite mit Phylax verbunden?',
        409 => 'Notion war beschäftigt, nächster Versuch folgt',
        429 => 'Zu viele Anfragen, kurz warten',
        // Paket 27 (F-Meldung "Fehler 400"): Notion's own sentence says
        // what it refused (a missing column, a bad value …).
        400 when message.isNotEmpty =>
          'Notion-Fehler (400): ${message.length > 160 ? '${message.substring(0, 160)} …' : message}',
        _ => 'Notion-Fehler ($status)',
      };

  @override
  String toString() => 'NotionError($status $code: $message)';
}

class NotionApi {
  final String token;
  final http.Client _c;
  NotionApi(this.token, {http.Client? client}) : _c = client ?? http.Client();

  static final _base = Uri.parse('https://api.notion.com/v1/');

  // Paket 9: Notion allows about 3 requests per second. Calls are spaced
  // 350 ms apart; a 429 waits as long as Notion asks (Retry-After) and tries
  // again, twice at most.
  static int _next = 0;
  static Future<void> _pace() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final at = _next > now ? _next : now;
    _next = at + 350;
    if (at > now) await Future<void>.delayed(Duration(milliseconds: at - now));
  }

  Future<Map<String, dynamic>> _call(String method, String path, [Map<String, Object?>? body]) async {
    for (var attempt = 0;; attempt++) {
      try {
        return await _call1(method, path, body);
      } on NotionError catch (e) {
        if (e.status != 429 || attempt >= 2) rethrow;
        final wait = (_retryAfter ?? 1).clamp(1, 30);
        await Future<void>.delayed(Duration(seconds: wait));
      }
    }
  }

  int? _retryAfter;

  Future<Map<String, dynamic>> _call1(String method, String path,
      [Map<String, Object?>? body]) async {
    await _pace();
    final req = http.Request(method, _base.resolve(path))
      ..headers.addAll({
        'Authorization': 'Bearer $token',
        'Notion-Version': kNotionVersion,
        'Content-Type': 'application/json',
      });
    if (body != null) req.body = jsonEncode(body);
    http.StreamedResponse res;
    try {
      res = await _c.send(req).timeout(const Duration(seconds: 20));
    } catch (e) {
      throw NotionError(0, 'network', '$e');
    }
    String text;
    try {
      text = await res.stream.bytesToString().timeout(const Duration(seconds: 20));
    } catch (e) {
      throw NotionError(0, 'network', '$e');
    }
    Map<String, dynamic> j;
    try {
      j = (jsonDecode(text) as Map).cast<String, dynamic>();
    } catch (_) {
      j = {};
    }
    _retryAfter = int.tryParse(res.headers['retry-after'] ?? '');
    if (res.statusCode >= 300) {
      throw NotionError(res.statusCode, '${j['code'] ?? ''}', '${j['message'] ?? text}');
    }
    return j;
  }

  /// Bot user — a cheap "is the key valid" check.
  Future<Map<String, dynamic>> me() => _call('GET', 'users/me');

  /// Pages shared with the integration, best title match first.
  Future<List<({String id, String title})>> searchPages(String query) async {
    final j = await _call('POST', 'search', {
      'query': query,
      'filter': {'property': 'object', 'value': 'page'},
      'page_size': 25,
    });
    return [
      for (final r in (j['results'] as List? ?? const []))
        if (r is Map && r['object'] == 'page' && r['archived'] != true && r['in_trash'] != true)
          (id: '${r['id']}', title: pageTitle(r)),
    ];
  }

  /// Data sources shared with the integration whose title matches.
  Future<List<({String id, String title, String? parentPage})>> searchDataSources(
      String query) async {
    final j = await _call('POST', 'search', {
      'query': query,
      'filter': {'property': 'object', 'value': 'data_source'},
      'page_size': 25,
    });
    return [
      for (final r in (j['results'] as List? ?? const []))
        if (r is Map && r['archived'] != true && r['in_trash'] != true)
          (
            id: '${r['id']}',
            title: richText(r['title']),
            parentPage: _parentPage(r),
          ),
    ];
  }

  static String? _parentPage(Map r) {
    // A data source's parent is its database; the database's parent the page.
    final dp = r['database_parent'];
    if (dp is Map && dp['type'] == 'page_id') return '${dp['page_id']}';
    final p = r['parent'];
    if (p is Map && p['type'] == 'page_id') return '${p['page_id']}';
    return null;
  }

  /// Creates a database under [pageId]; returns its first data source id.
  Future<String> createDatabase(
      String pageId, String title, String? emoji, Map<String, Object?> properties) async {
    final j = await _call('POST', 'databases', {
      'parent': {'type': 'page_id', 'page_id': pageId},
      'title': [
        {
          'type': 'text',
          'text': {'content': title}
        }
      ],
      if (emoji != null) 'icon': {'type': 'emoji', 'emoji': emoji},
      'initial_data_source': {'properties': properties},
    });
    String? first(Map m) {
      final ds = m['data_sources'];
      return ds is List && ds.isNotEmpty && ds.first is Map ? '${ds.first['id']}' : null;
    }

    final id = first(j) ?? first(await _call('GET', 'databases/${j['id']}'));
    if (id != null) return id;
    throw NotionError(500, 'no_data_source', 'database created without data source');
  }

  /// All rows of a data source matching [filter] (follows pagination).
  Future<List<Map<String, dynamic>>> query(String dataSourceId,
      {Map<String, Object?>? filter, List<Map<String, Object?>>? sorts}) async {
    final out = <Map<String, dynamic>>[];
    String? cursor;
    do {
      final j = await _call('POST', 'data_sources/$dataSourceId/query', {
        'filter': ?filter,
        'sorts': ?sorts,
        'page_size': 100,
        'start_cursor': ?cursor,
      });
      for (final r in (j['results'] as List? ?? const [])) {
        if (r is Map) out.add(r.cast<String, dynamic>());
      }
      cursor = j['has_more'] == true ? j['next_cursor'] as String? : null;
    } while (cursor != null && out.length < 1000);
    return out;
  }

  Future<String> createPage(String dataSourceId, Map<String, Object?> properties,
          {List<Map<String, Object?>>? children}) async =>
      '${(await createRow(dataSourceId, properties, children: children))['id']}';

  /// Like [createPage], but returns the whole new page (for the mirror).
  Future<Map<String, dynamic>> createRow(String dataSourceId, Map<String, Object?> properties,
          {List<Map<String, Object?>>? children}) =>
      _call('POST', 'pages', {
        'parent': {'type': 'data_source_id', 'data_source_id': dataSourceId},
        'properties': properties,
        'children': ?children,
      });

  /// Text of a page's paragraphs/headings/list items (a saved report).
  Future<String> pageText(String pageId) async {
    final out = <String>[];
    String? cursor;
    do {
      final j = await _call('GET',
          'blocks/$pageId/children?page_size=100${cursor == null ? '' : '&start_cursor=$cursor'}');
      for (final b in (j['results'] as List? ?? const [])) {
        if (b is! Map) continue;
        final t = b['type'];
        final x = b[t];
        if (x is Map && x['rich_text'] != null) {
          final line = richText(x['rich_text']);
          out.add(switch (t) {
            'heading_1' || 'heading_2' || 'heading_3' => '## $line',
            'bulleted_list_item' || 'numbered_list_item' => '- $line',
            _ => line,
          });
        }
      }
      cursor = j['has_more'] == true ? j['next_cursor'] as String? : null;
    } while (cursor != null);
    return out.join('\n');
  }

  Future<Map<String, dynamic>> updatePage(String pageId, Map<String, Object?> properties) =>
      _call('PATCH', 'pages/$pageId', {'properties': properties});

  Future<Map<String, dynamic>> getPage(String pageId) => _call('GET', 'pages/$pageId');

  /// The database a data source belongs to (for a link that opens it).
  Future<String?> databaseOf(String dataSourceId) async {
    final j = await _call('GET', 'data_sources/$dataSourceId');
    final p = j['parent'];
    return p is Map ? p['database_id'] as String? : null;
  }

  Future<Map<String, dynamic>> trashPage(String pageId) =>
      _call('PATCH', 'pages/$pageId', {'in_trash': true});

  /// Adds/changes columns on an existing data source.
  /// Column names of a data source.
  Future<Set<String>> columnsOf(String dataSourceId) async {
    final j = await _call('GET', 'data_sources/$dataSourceId');
    final p = j['properties'];
    return p is Map ? {for (final k in p.keys) '$k'} : <String>{};
  }

  Future<Map<String, dynamic>> updateDataSource(String id, Map<String, Object?> properties) =>
      _call('PATCH', 'data_sources/$id', {'properties': properties});

  // ── property helpers ──
  static String richText(Object? rt) => rt is List
      ? rt.map((e) => e is Map ? (e['plain_text'] ?? e['text']?['content'] ?? '') : '').join()
      : '';

  static String pageTitle(Map page) {
    final props = page['properties'];
    if (props is Map) {
      for (final v in props.values) {
        if (v is Map && v['type'] == 'title') return richText(v['title']);
      }
    }
    return '';
  }

  static Map<String, Object?> title(String t) => {
        'title': [
          {
            'type': 'text',
            'text': {'content': t}
          }
        ]
      };
  static Map<String, Object?> select(String? name) =>
      {'select': name == null ? null : {'name': name}};
  static Map<String, Object?> number(num? v) => {'number': v};
  static Map<String, Object?> date(DateTime? start, [DateTime? end]) => {
        'date': start == null
            ? null
            : {
                'start': start.toUtc().toIso8601String(),
                if (end != null) 'end': end.toUtc().toIso8601String(),
              }
      };
  static Map<String, Object?> dateOnly(DateTime? d) => {
        'date': d == null
            ? null
            : {'start': '${d.year}-${_p(d.month)}-${_p(d.day)}'}
      };
  static Map<String, Object?> text(String t) => {
        'rich_text': [
          {
            'type': 'text',
            'text': {'content': t.length > 1900 ? t.substring(0, 1900) : t}
          }
        ]
      };
  /// Text over Notion's 2000-character limit per piece, split into pieces.
  static Map<String, Object?> longText(String t) => {
        'rich_text': [
          for (var i = 0; i < t.length && i < 1900 * 50; i += 1900)
            {
              'type': 'text',
              'text': {'content': t.substring(i, i + 1900 > t.length ? t.length : i + 1900)}
            }
        ]
      };
  static Map<String, Object?> dayRange(DateTime a, DateTime b) => {
        'date': {
          'start': '${a.year}-${_p(a.month)}-${_p(a.day)}',
          if (b != a) 'end': '${b.year}-${_p(b.month)}-${_p(b.day)}',
        }
      };

  /// A simple page block (heading_3 / paragraph / bulleted_list_item).
  static Map<String, Object?> block(String type, String t) => {
        'object': 'block',
        'type': type,
        type: {
          'rich_text': [
            {
              'type': 'text',
              'text': {'content': t.length > 1900 ? t.substring(0, 1900) : t}
            }
          ]
        },
      };
  static Map<String, Object?> relation(List<String> ids) => {
        'relation': [for (final i in ids) {'id': i}]
      };
  static String _p(int v) => v.toString().padLeft(2, '0');
}
