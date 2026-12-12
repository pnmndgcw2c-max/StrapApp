// OPGG ↔ Notion. Notion is the store: tasks are read from it, finished focus
// sessions and task progress are written to it. Writes go through a small
// persisted queue so nothing is lost offline; a sync runs in the background
// every few minutes, on app resume, right after something is queued, and on
// demand (holding the Sync pill). Every Notion and band sync lands in the
// in-app Protokoll.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../data/local_repository.dart';
import '../models/payloads.dart' show TrendPoint;
import '../state/prefs.dart';
import 'notion_api.dart';
import 'opgg_ai.dart' show Report;
import 'opgg_data.dart';
import 'opgg_focus.dart' show FocusSession, FocusStore;
import 'opgg_mirror.dart';
import 'opgg_style.dart' show wdDm, de, kWd, hhmm;

part 'opgg_sync9.dart';
part 'opgg_sync16.dart';
part 'opgg_sync27.dart';

// ── schema (created by OPGG on the shared "OPGG" page) ─────────────────────

const kTasksTitle = 'Aufgaben';
const kSessionsTitle = 'Sessions';
const kReportsTitle = 'Berichte';
const kLogTitle = 'Sync-Protokoll';
const kTrainTitle = 'Trainings';
const kBodyTitle = 'Körperwerte';
const kProfileTitle = 'Profil';
const kStatusOpen = 'Offen', kStatusDoing = 'In Arbeit', kStatusDone = 'Erledigt';
const kEnergies = ['niedrig', 'mittel', 'hoch'];
const kEfforts = ['kurz', 'mittel', 'lang'];
const kAreas = ['Uni', 'Arbeit', 'Privat'];

Map<String, Object?> _sel(List<(String, String)> opts) => {
      'select': {
        'options': [for (final o in opts) {'name': o.$1, 'color': o.$2}]
      }
    };

Map<String, Object?> tasksSchema() => {
      'Name': {'title': {}},
      'Status': _sel([(kStatusOpen, 'gray'), (kStatusDoing, 'yellow'), (kStatusDone, 'green')]),
      'Energie': _sel([('niedrig', 'blue'), ('mittel', 'yellow'), ('hoch', 'red')]),
      'Aufwand': _sel([('kurz', 'gray'), ('mittel', 'brown'), ('lang', 'purple')]),
      'Fällig': {'date': {}},
      'Bereich': _sel([('Uni', 'blue'), ('Arbeit', 'orange'), ('Privat', 'green')]),
      'Fortschritt': {
        'number': {'format': 'percent'}
      },
      'Fokuszeit (min)': {
        'number': {'format': 'number'}
      },
      'Erledigt am': {'date': {}},
    };

Map<String, Object?> sessionsSchema(String tasksDs) => {
      'Name': {'title': {}},
      'Zeit': {'date': {}},
      'Dauer (min)': {
        'number': {'format': 'number'}
      },
      'Pausen (min)': {
        'number': {'format': 'number'}
      },
      'Aufgabe': {
        'relation': {
          'data_source_id': tasksDs,
          'type': 'single_property',
          'single_property': {},
        }
      },
      'Fortschritt': {
        'number': {'format': 'percent'}
      },
      'Ø Puls': _num(),
    };

Map<String, Object?> reportsSchema() => {
      'Name': {'title': {}},
      'Art': _sel([('Tagesbericht', 'blue'), ('Wochenbericht', 'purple'), ('Monatsbericht', 'pink')]),
      'Bereich': _sel([('Überblick', 'gray'), ('Aufgaben', 'green'), ('Fitness', 'orange'), ('Schlaf', 'blue')]),
      'Zeitraum': {'date': {}},
      'Erstellt': {'date': {}},
      'Modell': {'rich_text': {}},
    };

Map<String, Object?> _num() => {
      'number': {'format': 'number'}
    };

/// Paket 5a. "Sätze" is one text column, as Jonas decided (29.11.):
/// "Bankdrücken: 8 × 40 kg, 8 × 40 kg; Klimmzüge: 8 × KG, …".
Map<String, Object?> trainSchema() => {
      'Name': {'title': {}},
      'Einheit': _sel(const []),
      'Zeit': {'date': {}},
      'Dauer (min)': _num(),
      'Pausen (min)': _num(),
      'Anzahl Pausen': _num(),
      'Pausen gesamt (min)': _num(),
      'Satzpausen (min)': _num(),
      'Volumen (kg)': _num(),
      'Satzanzahl': _num(),
      'Sätze': {'rich_text': {}},
      'Ø Puls': _num(),
      'Max Puls': _num(),
      'Strain': _num(),
      'kcal': _num(),
      'Zonen (min)': {'rich_text': {}},
    };

/// Paket 5b. One row per entry (Jonas, 30.11.), so own values need no column.
Map<String, Object?> bodySchema() => {
      'Name': {'title': {}},
      'Messwert': _sel(const [('Gewicht', 'blue'), ('Körperfett', 'orange'), ('Taille', 'green')]),
      'Wert': _num(),
      'Einheit': {'rich_text': {}},
      'Datum': {'date': {}},
    };

/// Paket 8b (Jonas, 01.12.): exactly one row with the fixed values; the app
/// works out the age from the birth year. Weight stays in "Körperwerte".
Map<String, Object?> profileSchema() => {
      'Name': {'title': {}},
      'Geburtsjahr': _num(),
      'Größe (cm)': _num(),
      'Geschlecht': _sel(const [('männlich', 'blue'), ('weiblich', 'pink'), ('keine Angabe', 'gray')]),
      'Trainings pro Woche': _num(),
    };

/// OpenStrap's sex codes ↔ the Notion choices.
const kSexToNotion = {'m': 'männlich', 'f': 'weiblich', 'other': 'keine Angabe'};

/// A Körperwerte row as the app takes it over (Paket 8b).
typedef BodyRow = ({String eid, String metric, double v, String unit, int t});

Map<String, Object?> logSchema() => {
      'Name': {'title': {}},
      'Quelle': _sel([('Notion', 'gray'), ('Band', 'blue'), ('KI', 'purple')]),
      'Status': _sel([('ok', 'green'), ('Fehler', 'red')]),
      'Zeit': {'date': {}},
    };

// ── model ────────────────────────────────────────────────────────────────────

class OTask {
  final String id, name, status;
  final String? energy, effort, area, url;
  final DateTime? due;
  final int progress; // 0–100
  final int focusMin;
  final DateTime? doneAt; // for finished tasks (stats)
  const OTask({
    required this.id,
    required this.name,
    required this.status,
    this.energy,
    this.effort,
    this.area,
    this.url,
    this.due,
    this.progress = 0,
    this.focusMin = 0,
    this.doneAt,
  });

  OTask copyWith({String? status, int? progress, int? focusMin, DateTime? doneAt, DateTime? due}) => OTask(
        id: id,
        name: name,
        status: status ?? this.status,
        energy: energy,
        effort: effort,
        area: area,
        url: url,
        due: due ?? this.due,
        progress: progress ?? this.progress,
        focusMin: focusMin ?? this.focusMin,
        doneAt: doneAt ?? this.doneAt,
      );

  bool get started => status == kStatusDoing || (progress > 0 && progress < 100);

  static String? _selOf(Map p, String k) {
    final v = p[k];
    return v is Map && v['select'] is Map ? '${v['select']['name']}' : null;
  }

  static num? _numOf(Map p, String k) {
    final v = p[k];
    return v is Map ? v['number'] as num? : null;
  }

  factory OTask.fromNotion(Map page) {
    final p = (page['properties'] as Map?) ?? const {};
    final d = p['Fällig'];
    DateTime? due;
    if (d is Map && d['date'] is Map) due = DateTime.tryParse('${d['date']['start']}');
    final e = p['Erledigt am'];
    DateTime? doneAt;
    if (e is Map && e['date'] is Map) doneAt = DateTime.tryParse('${e['date']['start']}')?.toLocal();
    doneAt ??= DateTime.tryParse('${page['last_edited_time']}')?.toLocal();
    return OTask(
      id: '${page['id']}',
      name: NotionApi.pageTitle(page).trim().isEmpty ? 'Ohne Titel' : NotionApi.pageTitle(page),
      status: _selOf(p, 'Status') ?? kStatusOpen,
      energy: _selOf(p, 'Energie'),
      effort: _selOf(p, 'Aufwand'),
      area: _selOf(p, 'Bereich'),
      url: page['url'] as String?,
      due: due,
      progress: (((_numOf(p, 'Fortschritt') ?? 0) * 100).round()).clamp(0, 100),
      focusMin: (_numOf(p, 'Fokuszeit (min)') ?? 0).round(),
      doneAt: doneAt,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'status': status,
        'energy': energy,
        'effort': effort,
        'area': area,
        'url': url,
        'due': due?.toIso8601String(),
        'progress': progress,
        'focusMin': focusMin,
        'doneAt': doneAt?.toIso8601String(),
      };

  static OTask? fromJson(Object? j) {
    if (j is! Map) return null;
    return OTask(
      id: '${j['id']}',
      name: '${j['name']}',
      status: '${j['status'] ?? kStatusOpen}',
      energy: j['energy'] as String?,
      effort: j['effort'] as String?,
      area: j['area'] as String?,
      url: j['url'] as String?,
      due: j['due'] == null ? null : DateTime.tryParse('${j['due']}'),
      progress: (j['progress'] as num?)?.toInt() ?? 0,
      focusMin: (j['focusMin'] as num?)?.toInt() ?? 0,
      doneAt: j['doneAt'] == null ? null : DateTime.tryParse('${j['doneAt']}'),
    );
  }
}

class SyncLogEntry {
  final int t; // epoch ms
  final String src; // 'Notion' | 'Band'
  final bool ok;
  final String msg;
  const SyncLogEntry(this.t, this.src, this.ok, this.msg);
  Map<String, Object?> toJson() => {'t': t, 'src': src, 'ok': ok, 'msg': msg};
  static SyncLogEntry? fromJson(Object? j) => j is Map
      ? SyncLogEntry((j['t'] as num?)?.toInt() ?? 0, '${j['src']}', j['ok'] == true, '${j['msg']}')
      : null;
}

enum SyncState { off, syncing, ok, idle, error }

// ── store ────────────────────────────────────────────────────────────────────

class NotionStore extends ChangeNotifier {
  NotionStore._() {
    _load();
  }
  static final NotionStore instance = NotionStore._();

  static const _secure = FlutterSecureStorage();

  /// Readable after the first unlock, like OpenStrap's KI key: iOS may start
  /// the app in the background (band, locked phone), where an item with the
  /// default accessibility cannot be read. That read used to look like "no
  /// key" and the app showed Notion as disconnected (F10).
  static const _kc = IOSOptions(accessibility: KeychainAccessibility.first_unlock);
  static const _kToken = 'opgg_notion_token';
  static const _kPage = 'opgg_notion_page', _kPageTitle = 'opgg_notion_page_title';
  static const _kTasksDs = 'opgg_notion_tasks_ds', _kSessDs = 'opgg_notion_sessions_ds';
  static const _kTasks = 'opgg_tasks_cache', _kQueue = 'opgg_sync_queue';
  static const _kLog = 'opgg_sync_log', _kLastOk = 'opgg_sync_last_ok';
  static const _kDone = 'opgg_tasks_done', _kDoneCol = 'opgg_notion_donecol';
  static const _kSessPages = 'opgg_session_pages';
  static const _kReportsDs = 'opgg_notion_reports_ds', _kLogDs = 'opgg_notion_log_ds';
  static const _kTrainDs = 'opgg_notion_train_ds', _kBodyDs = 'opgg_notion_body_ds';
  static const _kProfileDs = 'opgg_notion_profile_ds', _kProfileRow = 'opgg_notion_profile_row';
  static const _kProfileSeen = 'opgg_notion_profile_seen', _kBodyAdopted = 'opgg_body_adopted';
  static const _kProfileMade = 'opgg_notion_profile_made';
  static const _kLogOn = 'opgg_notion_log_on', _kLogUntil = 'opgg_notion_log_until';

  /// A body value → one row in "Körperwerte" (held for the undo window).
  /// The same [entryId] again (today's entry updated) updates that row.
  /// Returns the queue id, or null without a Notion connection.
  String? queueBody({
    required String entryId,
    required String metric,
    required double value,
    required String unit,
    required DateTime at,
  }) {
    if (!configured) return null;
    final uid = _enqueue({
      'op': 'body', 'eid': entryId, 'm': metric, 'v': value, 'u': unit, 't': at.millisecondsSinceEpoch,
    });
    syncSoon();
    return uid;
  }

  /// Takes back a still-held write (no task lists involved).
  void dropOp(String uid) {
    queue = [for (final o in queue) if (o['uid'] != uid) o];
    _persistQueue();
    notifyListeners();
  }

  /// A finished workout → one row in "Trainings" (table made on first use).
  /// No undo window: the workout is already closed in OpenStrap.
  void queueTraining({
    required String id,
    String? template,
    required DateTime start,
    required DateTime end,
    required int activeMin,
    required int breakMin,
    double? volumeKg,
    required int setCount,
    required String setsText,
    List<Map<String, Object?>> setList = const [],
    int breakCount = 0,
    int? restMin,
    int? avgHr,
    int? maxHr,
    double? strain,
    double? kcal,
    String? zones,
  }) {
    if (!configured) return;
    queue = [
      ...queue,
      {
        'op': 'training', 'uid': '${DateTime.now().microsecondsSinceEpoch}', 'nb': 0,
        'id': id, 'tpl': template, 'a': start.millisecondsSinceEpoch, 'b': end.millisecondsSinceEpoch,
        'dur': activeMin, 'pause': breakMin, 'vol': volumeKg, 'n': setCount, 'sets': setsText,
        'avg': avgHr, 'max': maxHr, 'strain': strain, 'sl': setList, 'np': breakCount,
        'rest': restMin, 'kcal': kcal, 'zones': zones,
      }
    ];
    _persistQueue();
    syncSoon();
  }

  /// Copy every Protokoll entry into the Notion table "Sync-Protokoll".
  bool get logToNotion => Prefs.getBool(_kLogOn, true);
  set logToNotion(bool v) {
    Prefs.setBool(_kLogOn, v);
    // Turning it on starts from now, not with the whole local history.
    if (v) Prefs.setInt(_kLogUntil, DateTime.now().millisecondsSinceEpoch);
    notifyListeners();
    if (v) syncSoon();
  }
  Map<String, String> _sessionPages = {};

  /// Körperwerte the app holds (set by the shell from BodyStore). Only used
  /// once, when the "Körperwerte" table does not exist yet: then the values
  /// already in the app go over. After that Notion is the source (8b).
  List<Map<String, dynamic>> Function()? bodyBackfill;

  /// Paket 8b: takes over the Körperwerte rows from Notion. [keep] are entry
  /// ids still waiting in the queue (not in Notion yet).
  void Function(List<BodyRow> rows, Set<String> keep)? bodyApply;

  /// Paket 8b: the profile as OpenStrap has it (name, age, height_cm, sex)
  /// and a way to set it from Notion. Set by the shell.
  Map<String, dynamic>? Function()? profileLocal;
  void Function(Map<String, dynamic> fields)? profileApply;


  static String _bare(String id) => id.replaceAll('-', '');

  /// Notion link of the table behind data source [ds] (Einstellungen →
  /// Notion), or null without a connection or table.
  Future<String?> tableUrl(String? ds) async {
    if (_token == null || ds == null) return null;
    try {
      final db = await NotionApi(_token!).databaseOf(ds).timeout(const Duration(seconds: 15));
      return db == null ? null : 'https://www.notion.so/${_bare(db)}';
    } catch (_) {
      return null;
    }
  }

  /// First time only: values typed before "Körperwerte" existed go to Notion.
  void _backfillBody() {
    Prefs.setBool(_kBodyAdopted, true);
    final items = bodyBackfill?.call() ?? const <Map<String, dynamic>>[];
    final queued = {for (final o in queue) if (o['op'] == 'body') '${o['eid']}'};
    final add = [
      for (final it in items)
        if (!_sessionPages.containsKey('body:${it['eid']}') && !queued.contains('${it['eid']}'))
          {...it, 'uid': 'bf${it['eid']}', 'nb': 0},
    ];
    if (add.isEmpty) return;
    queue = [...queue, ...add];
    _persistQueue();
  }

  /// Paket 8b: Notion wins. Rows deleted there disappear from the app and
  /// are not written again; rows added there show up in the app.
  Future<void> _pullBody(NotionApi api) async {
    if (bodyDs == null || bodyApply == null) return;
    final List<Map<String, dynamic>> rows;
    try {
      rows = await api.query(bodyDs!);
    } on NotionError catch (e) {
      if (e.status != 400 && e.status != 404) rethrow;
      // The whole table is gone: the next body value makes a new one.
      bodyDs = null;
      Prefs.setString(_kBodyDs, '');
      _sessionPages.removeWhere((k, _) => k.startsWith('body:'));
      Prefs.setString(_kSessPages, jsonEncode(_sessionPages));
      return;
    }
    final byPage = {
      for (final kv in _sessionPages.entries)
        if (kv.key.startsWith('body:')) _bare(kv.value): kv.key.substring(5)
    };
    final out = <BodyRow>[];
    final links = <String, String>{};
    for (final row in rows) {
      final p = (row['properties'] as Map?) ?? const {};
      final m = OTask._selOf(p, 'Messwert');
      final v = OTask._numOf(p, 'Wert');
      if (m == null || m.trim().isEmpty || v == null) continue;
      final d = p['Datum'];
      final at = (d is Map && d['date'] is Map ? DateTime.tryParse('${d['date']['start']}') : null) ??
          DateTime.tryParse('${row['created_time']}');
      if (at == null) continue;
      final pid = '${row['id']}';
      final eid = byPage[_bare(pid)] ?? 'n${_bare(pid)}';
      links['body:$eid'] = pid;
      final u = p['Einheit'];
      out.add((
        eid: eid,
        metric: m.trim(),
        v: v.toDouble(),
        unit: u is Map ? NotionApi.richText(u['rich_text']).trim() : '',
        t: at.toLocal().millisecondsSinceEpoch,
      ));
    }
    // Entries saved while this query ran are still in the queue: keep them
    // and their links.
    final keep = {for (final o in queue) if (o['op'] == 'body') '${o['eid']}'};
    _sessionPages
      ..removeWhere((k, _) => k.startsWith('body:') && !keep.contains(k.substring(5)))
      ..addAll(links);
    Prefs.setString(_kSessPages, jsonEncode(_sessionPages));
    out.sort((a, b) => a.t.compareTo(b.t));
    bodyApply!(out, keep);
  }

  // ── profile (Paket 8b) ──

  String? profileDs;

  static const _kTpw = 'opgg_notion_trainings_per_week';

  /// "Trainings pro Woche" from Notion "Profil", null until set there.
  num? get trainingsPerWeek => num.tryParse(Prefs.getString(_kTpw, ''));

  static String _profileSig(Map<String, dynamic>? u) => jsonEncode([
        _nameOf(u?['name']),
        (u?['age'] as num?)?.round(),
        (u?['height_cm'] as num?)?.round(),
        (u?['sex'] as String?)?.toLowerCase(),
      ]);

  static String? _nameOf(Object? v) {
    final s = v == null ? '' : '$v'.trim();
    return s.isEmpty ? null : s;
  }

  /// Called by the shell whenever OpenStrap's profile may have changed (OPGG
  /// profile page or OpenStrap's own form). A change OPGG did not get from
  /// Notion goes to Notion through the queue. The first look only remembers.
  void profileChanged(Map<String, dynamic>? u) {
    final sig = _profileSig(u);
    final seen = Prefs.getString(_kProfileSeen, '');
    if (sig == seen) return;
    Prefs.setString(_kProfileSeen, sig);
    if (seen.isEmpty || !configured) return;
    // Paket 10: held for the undo window like every write.
    queue = [
      ...queue.where((o) => o['op'] != 'profile'),
      {'op': 'profile', 'uid': 'pf${DateTime.now().microsecondsSinceEpoch}', 'nb': _held, 'f': _profileProps(u)},
    ];
    _persistQueue();
    syncSoon();
  }

  /// Paket 10: "Trainings pro Woche" typed in the app → Notion "Profil"
  /// (held for the undo window). Returns the undo.
  VoidCallback setTrainingsPerWeek(num? v) {
    final before = Prefs.getString(_kTpw, '');
    final prev = queue.where((o) => o['op'] == 'tpw').firstOrNull;
    Prefs.setString(_kTpw, v == null ? '' : '$v');
    final uid = 'tw${DateTime.now().microsecondsSinceEpoch}';
    if (configured) {
      queue = [
        ...queue.where((o) => o['op'] != 'tpw'),
        {'op': 'tpw', 'uid': uid, 'nb': _held, 'v': v},
      ];
      _persistQueue();
      syncSoon();
    }
    notifyListeners();
    return () {
      Prefs.setString(_kTpw, before);
      takeBack(uid, restore: prev);
    };
  }

  /// Profile → Notion columns. The birth year is worked out from the age
  /// (OpenStrap keeps only the age); missing values stay empty.
  static Map<String, dynamic> _profileProps(Map<String, dynamic>? u) {
    final age = (u?['age'] as num?)?.round();
    return {
      'name': _nameOf(u?['name']) ?? '',
      'year': age == null ? null : DateTime.now().year - age,
      'height': (u?['height_cm'] as num?)?.round(),
      'sex': kSexToNotion[(u?['sex'] as String?)?.toLowerCase()],
    };
  }

  static Map<String, Object?> _profileNotion(Map f) => {
        'Name': NotionApi.title('${f['name'] ?? ''}'),
        'Geburtsjahr': NotionApi.number(f['year'] as num?),
        'Größe (cm)': NotionApi.number(f['height'] as num?),
        'Geschlecht': NotionApi.select(f['sex'] as String?),
      };

  Future<void> _writeProfile(NotionApi api, Map f) => _writeProfileRow(api, _profileNotion(f));

  Future<void> _writeProfileRow(NotionApi api, Map<String, Object?> props) async {
    profileDs ??= await _ensureDs(api, kProfileTitle, '👤', profileSchema(), _kProfileDs);
    final known = _nz(Prefs.getString(_kProfileRow, ''));
    if (known != null) {
      try {
        await api.updatePage(known, props);
        return;
      } on NotionError catch (e) {
        if (e.status != 400 && e.status != 404) rethrow;
      }
    }
    final rows = await api.query(profileDs!);
    final String row;
    if (rows.isEmpty) {
      row = await api.createPage(profileDs!, props);
    } else {
      row = '${rows.first['id']}';
      await api.updatePage(row, props);
    }
    Prefs.setString(_kProfileRow, row);
  }

  /// Notion → OpenStrap profile. Makes the table and its one row the first
  /// time, from the values OpenStrap has (nothing made up).
  Future<void> _pullProfile(NotionApi api) async {
    if (profileApply == null || pageId == null) return;
    // A profile change still waiting goes first; pull on the next sync.
    if (queue.any((o) => o['op'] == 'profile')) return;
    profileDs ??= await _ensureDs(api, kProfileTitle, '👤', profileSchema(), _kProfileDs);
    final List<Map<String, dynamic>> rows;
    try {
      rows = await api.query(profileDs!);
    } on NotionError catch (e) {
      if (e.status != 400 && e.status != 404) rethrow;
      // Table gone: made again on the next sync.
      profileDs = null;
      Prefs.setString(_kProfileDs, '');
      Prefs.setString(_kProfileRow, '');
      return;
    }
    if (rows.isEmpty) {
      // Paket 10: a row deleted in Notion is not made again. Only the very
      // first time the OpenStrap values go over (nothing made up).
      if (Prefs.getBool(_kProfileMade, false)) return;
      final u = profileLocal?.call();
      Prefs.setString(_kProfileRow, await api.createPage(profileDs!, _profileNotion(_profileProps(u))));
      Prefs.setBool(_kProfileMade, true);
      Prefs.setString(_kProfileSeen, _profileSig(u));
      return;
    }
    Prefs.setBool(_kProfileMade, true);
    final known = _nz(Prefs.getString(_kProfileRow, ''));
    final row = rows.firstWhere((r) => known != null && _bare('${r['id']}') == _bare(known),
        orElse: () => rows.first);
    Prefs.setString(_kProfileRow, '${row['id']}');
    final p = (row['properties'] as Map?) ?? const {};
    // Paket 9: "Trainings pro Woche" (shown on the profile page).
    final tpw = OTask._numOf(p, 'Trainings pro Woche');
    Prefs.setString(_kTpw, tpw == null ? '' : '$tpw');
    _readProfile16(p); // Paket 16: Ernährungsziel, kcal-Ziel, Eiweiß pro kg
    final year = OTask._numOf(p, 'Geburtsjahr')?.round();
    final sex = OTask._selOf(p, 'Geschlecht');
    final fields = <String, dynamic>{
      'name': _nameOf(NotionApi.pageTitle(row)),
      'age': year == null ? null : DateTime.now().year - year,
      'height_cm': OTask._numOf(p, 'Größe (cm)')?.round(),
      'sex': kSexToNotion.entries.where((e) => e.value == sex).firstOrNull?.key,
    };
    // Remember first, so the change OPGG makes now is not sent back.
    Prefs.setString(_kProfileSeen, _profileSig(fields));
    profileApply!(fields);
  }

  /// Notion link of a logged session, once it has been uploaded.
  String? sessionUrl(String sessionId) {
    // Sessions from the mirror carry their Notion page id themselves.
    final id = _sessionPages[sessionId] ?? (sessionId.contains('-') ? sessionId : null);
    return id == null ? null : 'https://www.notion.so/${id.replaceAll('-', '')}';
  }

  /// True while the session still waits in the queue.
  bool sessionPending(String sessionId) => queue.any(
      (o) => o['op'] == 'session' && o['s'] is Map && '${(o['s'] as Map)['id']}' == sessionId);

  String? _token;
  String? pageId, pageTitle, tasksDs, sessionsDs, reportsDs, logDs, trainDs, bodyDs;

  // ── Paket 9: mirrors of the tables the app reads (see opgg_sync9.dart) ──
  String? unitsDs, exDs, setsDs, sleepDs, daysDs, metricsDs;
  final mSessions = Mirror('sessions'), mTrain = Mirror('trainings'), mSets = Mirror('saetze');
  final mUnits = Mirror('einheiten'), mEx = Mirror('uebungen'), mMetrics = Mirror('messwerte');
  final mSleep = Mirror('schlaf'), mDays = Mirror('tageswerte'), mReports = Mirror('berichte');
  // Pakete 16/17: Ernährung und Routinen (see opgg_sync16.dart).
  String? foodDs, mealsDs, routDs, rlogDs;
  final mFood = Mirror('lebensmittel'), mMeals = Mirror('mahlzeiten');
  final mRout = Mirror('routinen'), mRlog = Mirror('routinenlog');
  // Paket 27: Tagebuch und Gesundheit (see opgg_sync27.dart).
  final Map<String, String?> _ds27 = {};
  final Map<String, Mirror> _m27 = {for (final k in kP27.keys) k: Mirror('p27_$k')};
  bool mirrorsLoaded = false;
  void _changed() => notifyListeners();
  int mirrorStamp = 0; // changes whenever a mirror changed (screens reload)
  bool _fullDone = false; // first sync of this run pulls everything

  /// Set by the screens: OpenStrap's catalogue and Körper chips (copied to
  /// Notion once), the band data and repository for "Schlaf"/"Tageswerte".
  List<ExSeed> Function()? exCatalog;
  List<MetricSeed> Function()? metricsSeed;
  OpggDay? Function()? bandDay;
  double Function()? sleepNeed;
  LocalRepository? repo;
  List<OTask> tasks = [];
  List<OTask> done = []; // finished in the last ~62 days (Woche/Monat + Monatsbericht)
  List<Map<String, dynamic>> queue = [];
  List<SyncLogEntry> log = [];
  int lastOk = 0; // epoch ms of the last successful Notion sync
  bool syncing = false;
  String? lastError;
  Timer? _timer;
  AppLifecycleListener? _life;
  Timer? _soon;

  bool get configured => _token != null && tasksDs != null && sessionsDs != null;
  bool get hasToken => _token != null;

  /// Paket 9: no connection → the app shows the last Notion state and the
  /// Sync pill is orange (not red).
  bool offline = false;

  SyncState get state {
    if (!configured) return SyncState.off;
    if (syncing) return SyncState.syncing;
    if (offline) return SyncState.idle;
    final age = DateTime.now().millisecondsSinceEpoch - lastOk;
    if (lastError != null || age > const Duration(hours: 2).inMilliseconds) {
      return SyncState.error;
    }
    if (queue.isEmpty && age < const Duration(minutes: 5).inMilliseconds) return SyncState.ok;
    return SyncState.idle;
  }

  /// Started-but-unfinished tasks (drives the orange dot on Aufgaben).
  List<OTask> get started => [for (final t in tasks) if (t.started) t];

  void _load() {
    pageId = _nz(Prefs.getString(_kPage, ''));
    pageTitle = _nz(Prefs.getString(_kPageTitle, ''));
    tasksDs = _nz(Prefs.getString(_kTasksDs, ''));
    sessionsDs = _nz(Prefs.getString(_kSessDs, ''));
    reportsDs = _nz(Prefs.getString(_kReportsDs, ''));
    logDs = _nz(Prefs.getString(_kLogDs, ''));
    trainDs = _nz(Prefs.getString(_kTrainDs, ''));
    bodyDs = _nz(Prefs.getString(_kBodyDs, ''));
    profileDs = _nz(Prefs.getString(_kProfileDs, ''));
    // A table made before Paket 8b already has the app's values (F19).
    if (bodyDs != null) Prefs.setBool(_kBodyAdopted, true);
    lastOk = Prefs.getInt(_kLastOk, 0);
    tasks = _list(_kTasks, OTask.fromJson);
    done = _list(_kDone, OTask.fromJson);
    try {
      final m = jsonDecode(Prefs.getString(_kSessPages, '{}'));
      if (m is Map) _sessionPages = {for (final e in m.entries) '${e.key}': '${e.value}'};
    } catch (_) {}
    log = _list(_kLog, SyncLogEntry.fromJson);
    try {
      final q = jsonDecode(Prefs.getString(_kQueue, '[]'));
      queue = [
        if (q is List)
          for (final e in q)
            if (e is Map) e.cast<String, dynamic>()
      ];
    } catch (_) {
      queue = [];
    }
    unawaited(_readToken());
    unawaited(loadMirrors());
  }

  /// Reads the Notion key. A failed or empty read while a connection is on
  /// record is retried on the next resume instead of counting as "gone".
  ///
  /// F12/F10: the keychain query includes the accessibility, so an item
  /// written before b18 (default "unlocked") is invisible to a `first_unlock`
  /// read, and a `first_unlock` write over it fails as a duplicate. So: read
  /// both, and move an old item over by deleting it before writing.
  Future<void> _readToken() async {
    try {
      var v = await _readOne(_kc);
      if (v == null) {
        final old = await _readOne(const IOSOptions());
        if (old != null) {
          v = old;
          await _writeToken(old);
        }
      }
      if (v != null) _token = v;
    } catch (_) {/* locked keychain: retried on resume */}
    notifyListeners();
    _start();
  }

  static Future<String?> _readOne(IOSOptions o) async {
    try {
      final v = await _secure.read(key: _kToken, iOptions: o);
      return v == null || v.isEmpty ? null : v;
    } catch (_) {
      return null;
    }
  }

  /// Replaces the stored key with [v] (`first_unlock`). Throws if the keychain
  /// refuses the write.
  static Future<void> _writeToken(String v) async {
    for (final o in const [IOSOptions(), _kc]) {
      try {
        await _secure.delete(key: _kToken, iOptions: o);
      } catch (_) {}
    }
    await _secure.write(key: _kToken, value: v, iOptions: _kc);
  }

  void _onResume() {
    if (_token == null && pageId != null) {
      unawaited(_readToken());
    } else {
      syncSoon();
    }
  }

  static String? _nz(String s) => s.isEmpty ? null : s;

  static List<T> _list<T>(String key, T? Function(Object?) f) {
    try {
      final raw = jsonDecode(Prefs.getString(key, '[]'));
      return [
        if (raw is List)
          for (final e in raw)
            if (f(e) case final v?) v
      ];
    } catch (_) {
      return [];
    }
  }

  void _start() {
    _life ??= AppLifecycleListener(onResume: _onResume);
    _timer?.cancel();
    if (!configured) return;
    _timer = Timer.periodic(const Duration(minutes: 15), (_) => sync());
    syncSoon();
  }

  void syncSoon() {
    _soon?.cancel();
    final wait = _heldUntil - DateTime.now().millisecondsSinceEpoch;
    _soon = Timer(Duration(milliseconds: wait > 0 ? wait + 300 : 2000), () => sync());
  }

  void _persistQueue() => Prefs.setString(_kQueue, jsonEncode(queue));

  void addLog(String src, bool ok, String msg) {
    final now = DateTime.now().millisecondsSinceEpoch;
    // Paket 9: on the device the Protokoll keeps 7 days.
    final cut = now - const Duration(days: 7).inMilliseconds;
    log = [SyncLogEntry(now, src, ok, msg), for (final e in log) if (e.t >= cut) e];
    if (log.length > 400) log = log.sublist(0, 400);
    Prefs.setString(_kLog, jsonEncode([for (final e in log) e.toJson()]));
    notifyListeners();
  }

  // ── setup ──

  /// Saves the key, finds the "OPGG" page and creates (or re-finds) the two
  /// databases on it. Returns null on success, else a German error.
  /// Never throws and always comes back (each Notion call has a timeout), so
  /// the "Verbinde …" button cannot hang (F12).
  Future<String?> connect(String token) async {
    final api = NotionApi(token.trim());
    try {
      await api.me();
    } on NotionError catch (e) {
      addLog('Notion', false, 'Verbinden: ${e.human}');
      return e.human;
    } catch (e) {
      addLog('Notion', false, 'Verbinden fehlgeschlagen');
      return 'Verbinden fehlgeschlagen. Ist das Handy online?';
    }
    try {
      await _writeToken(token.trim());
    } catch (e) {
      addLog('Notion', false, 'Schlüssel nicht gespeichert (Schlüsselbund)');
      return 'Der Schlüssel ließ sich nicht im Schlüsselbund speichern.';
    }
    _token = token.trim();
    try {
      // Paket 15: the app is called Delta now; an existing "OPGG" page
      // keeps working. The page already in use wins (renaming it in Notion
      // changes nothing), then exact "Kallipolis" (Paket 32), "Delta", "OPGG".
      final used = pageId;
      final pages = [
        ...await api.searchPages('Kallipolis'),
        ...await api.searchPages('Delta'),
        ...await api.searchPages('OPGG'),
      ];
      if (pages.isEmpty) {
        return 'Keine Seite gefunden. Lege in Notion eine Seite „Kallipolis“ an und '
            'verbinde sie über „…“ → Verbindungen mit deiner Integration.';
      }
      bool named(({String id, String title}) p, String n) => p.title.trim().toUpperCase() == n;
      final page = pages.firstWhere((p) => used != null && bareId(p.id) == bareId(used),
          orElse: () => pages.firstWhere((p) => named(p, 'KALLIPOLIS'),
              orElse: () => pages.firstWhere((p) => named(p, 'DELTA'),
                  orElse: () => pages.firstWhere((p) => named(p, 'OPGG'),
                      orElse: () => pages.first))));
      Future<String?> existing(String title) => _existing(api, page.id, title);

      var t = await existing(kTasksTitle);
      t ??= await api.createDatabase(page.id, kTasksTitle, '✅', tasksSchema());
      Prefs.setBool(_kDoneCol, false); // re-check the column on next sync
      var s = await existing(kSessionsTitle);
      s ??= await api.createDatabase(page.id, kSessionsTitle, '⏱', sessionsSchema(t));
      pageId = page.id;
      pageTitle = page.title;
      tasksDs = t;
      sessionsDs = s;
      Prefs.setString(_kPage, page.id);
      Prefs.setString(_kPageTitle, page.title);
      Prefs.setString(_kTasksDs, t);
      Prefs.setString(_kSessDs, s);
      addLog('Notion', true, 'Verbunden mit „${page.title}“');
      _start();
      return null;
    } on NotionError catch (e) {
      addLog('Notion', false, 'Einrichten: ${e.human}');
      return e.human;
    } catch (e) {
      addLog('Notion', false, 'Einrichten fehlgeschlagen');
      return 'Einrichten fehlgeschlagen. Bitte nochmal versuchen.';
    }
  }

  /// A database OPGG already made on [page] (re-used instead of a duplicate).
  static Future<String?> _existing(NotionApi api, String page, String title) async {
    String norm(String s) => s.replaceAll('-', '');
    final ds = await api.searchDataSources(title);
    for (final d in ds) {
      if (d.title.trim() == title &&
          (d.parentPage == null || norm(d.parentPage!) == norm(page))) {
        return d.id;
      }
    }
    return null;
  }

  /// The extra tables (Berichte, Sync-Protokoll) are made the first time they
  /// are needed, so connections from before Paket 4 get them too.
  Future<String> _ensureDs(NotionApi api, String title, String emoji,
      Map<String, Object?> schema, String prefKey) async {
    var id = await _existing(api, pageId!, title);
    if (id == null) {
      try {
        id = await api.createDatabase(pageId!, title, emoji, schema);
      } on NotionError catch (e) {
        // Paket 27: Notion refuses some emoji as icon; the table matters more.
        if (e.status != 400) rethrow;
        id = await api.createDatabase(pageId!, title, null, schema);
      }
    }
    Prefs.setString(prefKey, id);
    return id;
  }

  /// Paket 10: a KI report goes to "Berichte" through the queue, held for
  /// the undo window like every other write. Returns the queue id, or null
  /// without a Notion connection.
  String? queueReport(Report r) {
    if (!configured || pageId == null) return null;
    final uid = _enqueue({'op': 'report', 'r': r.toJson()});
    notifyListeners();
    syncSoon();
    return uid;
  }

  /// True while a report with this title waits in the queue.
  bool reportPending(String title) =>
      queue.any((o) => o['op'] == 'report' && (o['r'] is Map) && (o['r'] as Map)['title'] == title);

  Future<void> _writeReport(NotionApi api, Report r) async {
    reportsDs ??= await _ensureDs(api, kReportsTitle, '📝', reportsSchema(), _kReportsDs);
    final art = r.title.split(' ').first;
    final row = await api.createRow(reportsDs!, {
      'Name': NotionApi.title(r.title),
      'Art': NotionApi.select(art),
      'Bereich': NotionApi.select(r.kind.name.startsWith('tasks')
          ? 'Aufgaben'
          : r.kind.name.startsWith('fit')
              ? 'Fitness'
              : r.kind.name == 'sleep'
                  ? 'Schlaf' // Paket 23 (Notion adds the option on first write)
              : 'Überblick'), // Notion option stays (Paket 12: rename only in the app)
      'Zeitraum': NotionApi.dayRange(r.from, r.to),
      'Erstellt': NotionApi.date(DateTime.fromMillisecondsSinceEpoch(r.at)),
      'Modell': NotionApi.text(r.model),
    }, children: [
      for (final s in r.sections) ...[
        NotionApi.block('heading_3', s.head),
        if (s.text.isNotEmpty) NotionApi.block('paragraph', s.text),
        for (final p in s.points) NotionApi.block('bulleted_list_item', p),
      ],
    ]);
    mReports.put(NRow.fromPage(row));
    await mReports.save();
    mirrorStamp++;
    addLog('Notion', true, 'Bericht gespeichert: ${r.title}');
  }

  /// Paket 9: one row per sync in "Sync-Protokoll" saying what and how much
  /// went to Notion. Never fails the sync.
  Future<void> _pushLog(NotionApi api, String summary, bool ok) async {
    if (!logToNotion || pageId == null || summary.isEmpty) return;
    try {
      logDs ??= await _ensureDs(api, kLogTitle, '🧾', logSchema(), _kLogDs);
      await api.createPage(logDs!, {
        'Name': NotionApi.title(summary),
        'Quelle': NotionApi.select('Notion'),
        'Status': NotionApi.select(ok ? 'ok' : 'Fehler'),
        'Zeit': NotionApi.date(DateTime.now()),
      });
    } catch (_) {/* the next sync writes its own line */}
  }

  Future<void> disconnect() async {
    for (final o in const [IOSOptions(), _kc]) {
      try {
        await _secure.delete(key: _kToken, iOptions: o);
      } catch (_) {}
    }
    _token = null;
    for (final k in [_kPage, _kPageTitle, _kTasksDs, _kSessDs, _kTasks, _kDone, _kReportsDs, _kLogDs, _kTrainDs, _kBodyDs, _kProfileDs, _kProfileRow, _kProfileSeen]) {
      Prefs.setString(k, '');
    }
    Prefs.setBool(_kDoneCol, false);
    done = [];
    pageId = pageTitle = tasksDs = sessionsDs = reportsDs = logDs = trainDs = bodyDs = profileDs = null;
    tasks = [];
    _timer?.cancel();
    unawaited(_clearMirrors());
    addLog('Notion', true, 'Getrennt');
  }

  // ── writes (queued) ──

  /// How long a fresh write waits before it goes to Notion, so the
  /// "Rückgängig" in the toast can still take it back.
  static const kUndoWindow = Duration(seconds: 10);

  /// Queues [op] (held for the undo window) and returns its id.
  String _enqueue(Map<String, dynamic> op) {
    final uid = '${DateTime.now().microsecondsSinceEpoch}';
    final nb = DateTime.now().add(kUndoWindow).millisecondsSinceEpoch;
    queue = [...queue, {...op, 'uid': uid, 'nb': nb}];
    _persistQueue();
    return uid;
  }

  /// Paket 10: every write from the app is held for the undo window.
  static int get _held => DateTime.now().add(kUndoWindow).millisecondsSinceEpoch;

  /// Paket 10: takes back a held write; [restore] (an op the write had
  /// replaced, e.g. an earlier change of the same Einheit) goes back in.
  void takeBack(String? uid, {Map<String, dynamic>? restore}) {
    if (uid == null) return;
    queue = [
      for (final o in queue) if (o['uid'] != uid) o,
      if (restore != null && !queue.any((o) => o['uid'] == restore['uid'])) restore,
    ];
    _persistQueue();
    notifyListeners();
  }

  /// Local task lists before a change — what an undo restores.
  ({List<OTask> tasks, List<OTask> done}) snapshot() => (tasks: [...tasks], done: [...done]);

  /// Takes back a still-held write and restores the task lists.
  void undo(String uid, ({List<OTask> tasks, List<OTask> done}) snap) {
    queue = [for (final o in queue) if (o['uid'] != uid) o];
    _persistQueue();
    tasks = snap.tasks;
    done = snap.done;
    _saveTasks();
    notifyListeners();
  }

  int get _heldUntil => queue.fold<int>(
      0, (a, o) => ((o['nb'] as num?)?.toInt() ?? 0) > a ? (o['nb'] as num).toInt() : a);

  String enqueueSession(FocusSession s) {
    final uid = _enqueue({'op': 'session', 's': s.toJson()});
    // Reflect progress locally right away; Notion follows on the next sync.
    final t = s.taskId == null ? null : tasks.where((x) => x.id == s.taskId).firstOrNull;
    if (t != null) {
      final addMin = (s.studiedMs / 60000).round();
      if ((s.progress ?? 0) >= 100) {
        _markDoneLocal(t, addMin: addMin);
      } else {
        tasks = [
          for (final x in tasks)
            if (x.id == t.id)
              x.copyWith(
                  status: kStatusDoing,
                  progress: s.progress ?? x.progress,
                  focusMin: x.focusMin + addMin)
            else
              x
        ];
      }
      _saveTasks();
    }
    notifyListeners();
    syncSoon();
    return uid;
  }

  void _saveTasks() {
    Prefs.setString(_kTasks, jsonEncode([for (final t in tasks) t.toJson()]));
    Prefs.setString(_kDone, jsonEncode([for (final t in done) t.toJson()]));
  }

  /// Moves a task to [done] locally (Notion follows via the queue).
  void _markDoneLocal(OTask t, {int addMin = 0}) {
    tasks = [for (final x in tasks) if (x.id != t.id) x];
    done = [
      t.copyWith(
          status: kStatusDone, progress: 100, focusMin: t.focusMin + addMin, doneAt: DateTime.now()),
      for (final x in done) if (x.id != t.id) x,
    ];
  }

  /// Progress change without a logged session (e.g. under a minute).
  String? setProgress(String taskId, int progress) {
    final t = tasks.where((x) => x.id == taskId).firstOrNull;
    if (t == null || t.progress == progress) return null;
    final uid = _enqueue({'op': 'progress', 'id': taskId, 'p': progress});
    if (progress >= 100) {
      _markDoneLocal(t);
    } else {
      tasks = [
        for (final x in tasks)
          if (x.id == taskId) x.copyWith(status: kStatusDoing, progress: progress) else x
      ];
    }
    _saveTasks();
    notifyListeners();
    syncSoon();
    return uid;
  }

  /// Creates a task directly (needs a connection).
  Future<({String? id, String? err})> createTask(
      {required String name, String? energy, String? effort, String? area, DateTime? due}) async {
    if (!configured) return (id: null, err: 'Notion ist nicht verbunden');
    try {
      final id = await NotionApi(_token!).createPage(tasksDs!, {
        'Name': NotionApi.title(name),
        'Status': NotionApi.select(kStatusOpen),
        'Energie': NotionApi.select(energy),
        'Aufwand': NotionApi.select(effort),
        'Bereich': NotionApi.select(area),
        if (due != null) 'Fällig': NotionApi.dateOnly(due),
      });
      tasks = [
        ...tasks,
        OTask(
            id: id,
            name: name,
            status: kStatusOpen,
            energy: energy,
            effort: effort,
            area: area,
            due: due),
      ];
      _saveTasks();
      addLog('Notion', true, 'Aufgabe angelegt: $name');
      notifyListeners();
      return (id: id, err: null);
    } on NotionError catch (e) {
      addLog('Notion', false, 'Aufgabe anlegen: ${e.human}');
      return (id: null, err: e.human);
    }
  }

  /// Undo of [createTask]: moves the page to Notion's trash.
  Future<void> trashTask(String id) async {
    tasks = [for (final t in tasks) if (t.id != id) t];
    _saveTasks();
    notifyListeners();
    try {
      await NotionApi(_token!).trashPage(id);
      addLog('Notion', true, 'Aufgabe zurückgenommen');
    } on NotionError catch (e) {
      addLog('Notion', false, 'Zurücknehmen: ${e.human}');
    }
  }

  /// Marks a task done right away (queued if offline).
  String completeTask(OTask t) {
    final uid = _enqueue({'op': 'done', 'id': t.id});
    _markDoneLocal(t);
    _saveTasks();
    notifyListeners();
    syncSoon();
    return uid;
  }

  /// Takes a finished task back into the open list (checkbox un-ticked).
  String reopenTask(OTask t) {
    final p = t.progress >= 100 ? 0 : t.progress;
    final uid = _enqueue({'op': 'reopen', 'id': t.id, 'p': p});
    done = [for (final x in done) if (x.id != t.id) x];
    tasks = [
      ...tasks,
      OTask(
          id: t.id,
          name: t.name,
          status: p > 0 ? kStatusDoing : kStatusOpen,
          energy: t.energy,
          effort: t.effort,
          area: t.area,
          url: t.url,
          due: t.due,
          progress: p,
          focusMin: t.focusMin),
    ];
    _saveTasks();
    notifyListeners();
    syncSoon();
    return uid;
  }

  // ── sync ──

  Future<void> sync({bool manual = false}) async {
    if (!configured || syncing) return;
    // A write still in its undo window: wait for it rather than pulling a
    // task list that would undo the local change.
    if (_heldUntil > DateTime.now().millisecondsSinceEpoch) {
      syncSoon();
      return;
    }
    syncing = true;
    notifyListeners();
    final api = NotionApi(_token!);
    final count = <String, int>{};
    // Paket 9: on start (and by hand) everything is pulled whole, so rows
    // deleted in Notion disappear; otherwise only changes (and about hourly
    // the whole table again, see Mirror.pull).
    final full = manual || !_fullDone;
    try {
      if (!mirrorsLoaded) await loadMirrors();
      // 0. databases made before 'Erledigt am' existed get the column once.
      if (!Prefs.getBool(_kDoneCol, false)) {
        await api.updateDataSource(tasksDs!, {'Erledigt am': {'date': {}}});
        Prefs.setBool(_kDoneCol, true);
      }
      // Paket 9 tables and new columns (once).
      await _ensure9(api);
      await _ensure16(api);
      await _ensure27(api);
      // 1. push queued writes in order; a transient failure stops the run.
      //    Values typed before "Körperwerte" existed go along once (8b).
      if (bodyDs == null && bodyBackfill != null && !Prefs.getBool(_kBodyAdopted, false)) _backfillBody();
      while (queue.isNotEmpty) {
        final op = queue.first;
        try {
          await _push(api, op, count);
        } on NotionError catch (e) {
          final transient = e.status == 0 || e.status == 409 || e.status == 429 || e.status >= 500;
          if (transient) rethrow;
          addLog('Notion', false, 'Verworfen (${e.human})');
        }
        queue = queue.sublist(1);
        _persistQueue();
      }
      // 2. pull open tasks (the local list is replaced).
      final rows = await api.query(tasksDs!,
          filter: {
            'property': 'Status',
            'select': {'does_not_equal': kStatusDone},
          },
          sorts: [
            {'property': 'Fällig', 'direction': 'ascending'},
          ]);
      tasks = [for (final r in rows) OTask.fromNotion(r)];
      // 3. tasks finished in the last two months (Woche/Monat, Monatsbericht).
      final since = DateTime.now().subtract(const Duration(days: 366)); // Paket 18a: J needs a year
      final doneRows = await api.query(tasksDs!, filter: {
        'and': [
          {
            'property': 'Status',
            'select': {'equals': kStatusDone},
          },
          {
            'timestamp': 'last_edited_time',
            'last_edited_time': {'on_or_after': since.toUtc().toIso8601String()},
          },
        ]
      });
      done = [for (final r in doneRows) OTask.fromNotion(r)];
      _saveTasks();
      // 4. Körperwerte and Profil come from Notion (Notion wins, 8b).
      await _pullBody(api);
      await _pullProfile(api);
      // 5. Paket 9: the other tables, one-time copies, nights and days.
      await _pull9(api, full: full);
      await _pull16(api, full: full);
      await _pull27(api, full: full);
      count['Übung'] = (count['Übung'] ?? 0) + await _seedExercises(api);
      count['Messwert'] = (count['Messwert'] ?? 0) + await _seedMetrics(api);
      final (nights, days) = await _writeNights(api);
      count['Nacht'] = nights;
      count['Tag'] = days;
      _fullDone = true;
      mirrorStamp++;
      lastOk = DateTime.now().millisecondsSinceEpoch;
      Prefs.setInt(_kLastOk, lastOk);
      lastError = null;
      offline = false;
      final summary = syncSummary(count);
      if (manual || summary.isNotEmpty) {
        addLog('Notion', true, summary.isEmpty ? '${tasks.length} offene Aufgaben' : summary);
      }
      // 6. one line per sync in "Sync-Protokoll".
      await _pushLog(api, summary, true);
    } on NotionError catch (e) {
      offline = e.status == 0;
      lastError = offline ? null : e.human;
      addLog('Notion', false, e.human);
      final summary = syncSummary(count);
      if (summary.isNotEmpty) await _pushLog(api, '$summary (dann: ${e.human})', false);
    } catch (e) {
      lastError = 'Sync fehlgeschlagen';
      addLog('Notion', false, 'Sync fehlgeschlagen');
    } finally {
      syncing = false;
      notifyListeners();
    }
  }

  Future<void> _push(NotionApi api, Map<String, dynamic> op, Map<String, int> count) async {
    if (await _push9(api, op, count)) return;
    if (await _push16(api, op, count)) return;
    if (await _push27(api, op, count)) return;
    void add(String k) => count[k] = (count[k] ?? 0) + 1;
    switch (op['op']) {
      case 'session':
        final s = FocusSession.fromJson(op['s']);
        if (s == null) return;
        final start = DateTime.fromMillisecondsSinceEpoch(s.start);
        final end = DateTime.fromMillisecondsSinceEpoch(s.end);
        final taskId = s.taskId;
        // Notion only knows real task ids (UUIDs).
        final linked = taskId != null && !taskId.startsWith('local');
        // Paket 9: "Ø Puls" from the band's 1 Hz data of the session time.
        final hr = await FocusStore.instance.avgHr(s);
        final row = await api.createRow(sessionsDs!, {
          'Name': NotionApi.title(s.label),
          'Zeit': NotionApi.date(start, end),
          'Dauer (min)': NotionApi.number((s.studiedMs / 60000).round()),
          'Pausen (min)': NotionApi.number((s.breakMs / 60000).round()),
          if (linked) 'Aufgabe': NotionApi.relation([taskId]),
          if (s.progress != null) 'Fortschritt': NotionApi.number(s.progress! / 100),
          'Ø Puls': NotionApi.number(hr),
        });
        final pid = '${row['id']}';
        _sessionPages[s.id] = pid;
        Prefs.setString(_kSessPages, jsonEncode(_sessionPages));
        mSessions.put(NRow.fromPage(row));
        await mSessions.save();
        FocusStore.instance.uploaded(s.id);
        add('Session');
        if (linked) {
          // Add the minutes onto what Notion has now (not our cached copy).
          final page = await api.getPage(taskId);
          final cur = OTask.fromNotion(page);
          final p = s.progress ?? cur.progress;
          await api.updatePage(taskId, {
            'Fokuszeit (min)': NotionApi.number(cur.focusMin + (s.studiedMs / 60000).round()),
            if (s.progress != null) 'Fortschritt': NotionApi.number(p / 100),
            'Status': NotionApi.select(p >= 100 ? kStatusDone : kStatusDoing),
            if (p >= 100) 'Erledigt am': NotionApi.dateOnly(DateTime.now()),
          });
        }
      case 'done':
        add('Aufgabe');
        await api.updatePage('${op['id']}', {
          'Status': NotionApi.select(kStatusDone),
          'Fortschritt': NotionApi.number(1),
          'Erledigt am': NotionApi.dateOnly(DateTime.now()),
        });
      case 'reopen':
        add('Aufgabe');
        final p = (op['p'] as num?)?.toInt() ?? 0;
        await api.updatePage('${op['id']}', {
          'Status': NotionApi.select(p > 0 ? kStatusDoing : kStatusOpen),
          'Fortschritt': NotionApi.number(p / 100),
          'Erledigt am': NotionApi.dateOnly(null),
        });
      case 'body':
        add('Körperwert');
        bodyDs ??= await _ensureDs(api, kBodyTitle, '📏', bodySchema(), _kBodyDs);
        final t = DateTime.fromMillisecondsSinceEpoch((op['t'] as num).toInt());
        final key = 'body:${op['eid']}';
        final props = {
          'Name': NotionApi.title('${op['m']} · ${t.day}.${t.month}.'),
          'Messwert': NotionApi.select('${op['m']}'),
          'Wert': NotionApi.number(op['v'] as num?),
          'Einheit': NotionApi.text('${op['u']}'),
          'Datum': NotionApi.date(t),
        };
        final pid = _sessionPages[key];
        var made = pid == null;
        if (pid != null) {
          try {
            await api.updatePage(pid, props);
          } on NotionError catch (e) {
            // The row was deleted in Notion (archived → 400, gone → 404):
            // write a new one instead of dropping the value (F19).
            if (e.status != 400 && e.status != 404) rethrow;
            made = true;
          }
        }
        if (made) {
          _sessionPages[key] = await api.createPage(bodyDs!, props);
          Prefs.setString(_kSessPages, jsonEncode(_sessionPages));
        }
      case 'profile':
        add('Profil');
        await _writeProfile(api, (op['f'] as Map?) ?? const {});
      case 'tpw':
        add('Profil');
        await _writeProfileRow(api, {'Trainings pro Woche': NotionApi.number(op['v'] as num?)});
      case 'report':
        final r = Report.fromJson(op['r']);
        if (r != null) {
          await _writeReport(api, r);
          add('Bericht');
        }
      case 'training':
        await _pushTraining(api, op, count);
      case 'due':
        // Only if Notion still has no date (Jonas may have set one meanwhile).
        final page = await api.getPage('${op['id']}');
        if (OTask.fromNotion(page).due == null) {
          await api.updatePage('${op['id']}', {
            'Fällig': NotionApi.dateOnly(DateTime.fromMillisecondsSinceEpoch((op['d'] as num).toInt())),
          });
        }
      case 'progress':
        add('Aufgabe');
        final p = (op['p'] as num).toInt();
        await api.updatePage('${op['id']}', {
          'Fortschritt': NotionApi.number(p / 100),
          'Status': NotionApi.select(p >= 100 ? kStatusDone : kStatusDoing),
          if (p >= 100) 'Erledigt am': NotionApi.dateOnly(DateTime.now()),
        });
    }
  }
}
