// Fitness (Paket 5a): Einheit aus einer Vorlage, Sätze (Gewicht × Wdh.),
// Satzpause mit Band-Vibration, Übungen-Seite mit Verlauf, Woche/Monat.
//
// One source per concern (AGENTS.md §3.8): the workout itself is OpenStrap's
// live session (`AppState.startWorkout` / `stopWorkout` — heart rate, strain,
// zones, HealthKit export, the `sessions` row) and every set goes into
// OpenStrap's `strength_set` table (`LocalDb.replaceStrengthSets`, the same
// path the OpenStrap workout screen uses). OPGG keeps only what OpenStrap has
// no place for: the templates, the pause bookkeeping, the rest timer and the
// Notion copy ("Trainings").
//
// A bodyweight set is stored with load null, never 0 kg (summary.dart).

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:home_widget/home_widget.dart';
import 'package:provider/provider.dart';

import '../data/db.dart';
import '../live/live_activity.dart';
import '../models/activity_suggestion.dart' show ActivityKind;
import '../state/app_state.dart';
import '../state/prefs.dart';
import 'opgg_engine.dart' show LoggedSet, exerciseByKey, exerciseLibrary, strengthSetsToRows;
import '../widget/widget_service.dart';
import 'opgg_ai.dart' show RKind, ReportPanel, ReportPen;
import 'opgg_charts.dart';
import 'opgg_data.dart' show OpggDay;
import 'opgg_detected.dart';
import 'opgg_mirror.dart' show NRow, bareId;
import 'opgg_move.dart';
import 'opgg_style.dart';
import 'opgg_sync.dart';
import 'opgg_toast.dart';
import 'opgg_training.dart';

/// OpenStrap activity key for these sessions ("Weight training").
const kFitType = 'weight_training';

// ── model ────────────────────────────────────────────────────────────────────

class FitEx {
  final String key, name;
  final int sets, reps;
  final double? kg; // null = Körpergewicht
  const FitEx(this.key, this.name, {this.sets = 3, this.reps = 10, this.kg});
  Map<String, Object?> toJson() => {'k': key, 'n': name, 's': sets, 'r': reps, 'kg': kg};
  static FitEx fromJson(Map j) => FitEx('${j['k']}', '${j['n']}',
      sets: (j['s'] as num?)?.toInt() ?? 3,
      reps: (j['r'] as num?)?.toInt() ?? 10,
      kg: (j['kg'] as num?)?.toDouble());
}

class FitTemplate {
  final String id, name;
  final List<FitEx> ex;
  const FitTemplate(this.id, this.name, this.ex);
  Map<String, Object?> toJson() => {'id': id, 'n': name, 'ex': [for (final e in ex) e.toJson()]};
  static FitTemplate fromJson(Map j) => FitTemplate('${j['id']}', '${j['n']}',
      [for (final e in (j['ex'] as List? ?? const [])) if (e is Map) FitEx.fromJson(e)]);
}

/// One finished strength session, read back from OpenStrap's tables.
class FitSession {
  final String id;
  final DateTime start;
  final int durMin;
  final double? strain;
  final int? maxHr;
  final List<LoggedSet> sets;
  final String? template; // Einheit
  final int breakMs; // 0 when unknown
  final bool hasPause; // pauses were counted (Paket 5 on)
  final int? avgHr;
  final bool pending; // finished, not in Notion yet ("wartet auf Sync")
  final int? restMin; // Paket 28: rest between sets, null when not counted
  final double? kcal; // Paket 31: OpenStrap's estimate, null when none
  final String? zones; // Paket 31: "Z1 12 · Z2 20 …"
  const FitSession(this.id, this.start, this.durMin, this.strain, this.maxHr, this.sets,
      this.template, this.breakMs, {this.hasPause = false, this.avgHr, this.pending = false, this.restMin, this.kcal, this.zones});

  double? get volumeKg {
    var t = 0.0;
    var any = false;
    for (final s in sets) {
      if (s.loadKg == null) continue;
      t += s.loadKg! * s.reps;
      any = true;
    }
    return any ? t : null;
  }
}

enum WPhase { idle, running, paused }

/// Name of an exercise: Notion "Übungen" first, then OpenStrap's catalogue
/// and the app's own names.
String exName(String key) => exerciseNameOf(key) ?? FitStore.instance.customNames[key] ?? key;

String? exerciseNameOf(String key) {
  for (final r in NotionStore.instance.mEx.rows) {
    if (r.s('Schlüssel') == key) return r.s('Name');
  }
  return exerciseByKey(key)?.labelFor('de');
}

String _low(String s) => s.trim().toLowerCase();

/// Key for an exercise name: "Übungen" in Notion, the catalogue (German name,
/// name, alias), the app's own names, else a new own key.
String exerciseKeyFor(String name) {
  final q = _low(name);
  for (final r in NotionStore.instance.mEx.rows) {
    if (_low(r.s('Name') ?? '') == q) return r.s('Schlüssel') ?? 'opgg_${_slug(name)}';
  }
  for (final e in exerciseLibrary) {
    if (_low(e.labelFor('de')) == q || _low(e.label) == q || e.aliases.any((a) => _low(a) == q)) return e.key;
  }
  for (final e in FitStore.instance.customNames.entries) {
    if (_low(e.value) == q) return e.key;
  }
  return 'opgg_${_slug(name)}';
}

/// "Übungen" text of a unit: "Bankdrücken · 3 × 10 · 60 kg; Klimmzüge · 3 × 8 · KG".
String unitText(List<FitEx> ex) =>
    [for (final e in ex) '${e.name} · ${e.sets} × ${e.reps} · ${fmtKg(e.kg)}'].join('; ');

/// Reads the "Übungen" text back (also when edited by hand in Notion: only
/// the name is needed, the rest falls back to 3 × 10 · KG).
List<FitEx> parseUnitText(String t) {
  final out = <FitEx>[];
  for (final part in t.split(RegExp(r'[;\n]'))) {
    final bits = part.split('·').map((x) => x.trim()).toList();
    final name = bits.first;
    if (name.isEmpty) continue;
    var sets = 3, reps = 10;
    double? kg;
    for (final b in bits.skip(1)) {
      final sr = RegExp(r'^(\d+)\s*[×x]\s*(\d+)$').firstMatch(b);
      if (sr != null) {
        sets = int.parse(sr[1]!);
        reps = int.parse(sr[2]!);
        continue;
      }
      final w = RegExp(r'^(\d+(?:[.,]\d+)?)\s*kg$', caseSensitive: false).firstMatch(b);
      if (w != null) kg = double.tryParse(w[1]!.replaceAll(',', '.'));
    }
    final k = exerciseKeyFor(name);
    if (out.any((e) => e.key == k)) continue;
    out.add(FitEx(k, name, sets: sets, reps: reps, kg: kg));
  }
  return out;
}

/// The old "Sätze" text of a training (before the table "Sätze"):
/// "Bankdrücken: 8 × 40 kg, 8 × 40 kg; Klimmzüge: 8 × KG".
List<LoggedSet> parseSetsText(String t, DateTime at) {
  final out = <LoggedSet>[];
  for (final part in t.split(';')) {
    final i = part.indexOf(':');
    if (i <= 0) continue;
    final k = exerciseKeyFor(part.substring(0, i));
    for (final s in part.substring(i + 1).split(',')) {
      final m = RegExp(r'(\d+)\s*×\s*(KG|(\d+(?:[.,]\d+)?)\s*kg)', caseSensitive: false).firstMatch(s);
      if (m == null) continue;
      out.add(LoggedSet(k, int.parse(m[1]!),
          loadKg: m[3] == null ? null : double.tryParse(m[3]!.replaceAll(',', '.')), at: at));
    }
  }
  return out;
}

String fmtKg(double? kg) => kg == null ? 'KG' : '${de(kg, kg % 1 == 0 ? 0 : 1)} kg';
String fmtSet(LoggedSet s) => '${s.reps} × ${fmtKg(s.loadKg)}';

String _slug(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9äöüß]+'), '_').replaceAll(RegExp(r'^_|_$'), '');

/// Notion "Sätze" text, as Jonas asked: "Bankdrücken: 8 × 40 kg, 8 × 40 kg;
/// Klimmzüge: 8 × KG, …" (Wdh. × Gewicht, KG = Körpergewicht), in log order.
String setsText(List<LoggedSet> sets) {
  final order = <String>[];
  final by = <String, List<LoggedSet>>{};
  for (final s in sets) {
    if (!by.containsKey(s.exerciseKey)) order.add(s.exerciseKey);
    (by[s.exerciseKey] ??= []).add(s);
  }
  return [for (final k in order) '${exName(k)}: ${by[k]!.map(fmtSet).join(', ')}'].join('; ');
}

// ── store ────────────────────────────────────────────────────────────────────

class FitStore extends ChangeNotifier {
  FitStore._() {
    _load();
    NotionStore.instance.addListener(_onNotion);
    NotionStore.instance.exCatalog = () => [
          for (final e in exerciseLibrary)
            (key: e.key, name: e.labelFor('de'), bw: e.bodyweight, group: e.category),
          for (final e in customNames.entries) (key: e.key, name: e.value, bw: false, group: 'eigene'),
        ];
  }
  static final FitStore instance = FitStore._();

  static const _kTpl = 'opgg_fit_templates', _kCur = 'opgg_fit_current', _kRun = 'opgg_fit_run';
  static const _kRest = 'opgg_fit_rest', _kNames = 'opgg_fit_names';
  static const _kLocal = 'opgg_fit_units_local', _kWiped = 'opgg_p9_fit_wiped';

  /// Paket 9: units come from Notion "Einheiten". [_local] holds the app's
  /// own changes until they reached Notion (new units, edits).
  List<FitTemplate> _local = [];
  Set<String> _deleted = {};
  String? current;
  Map<String, String> customNames = {};
  int restSel = 90; // seconds, 0 = aus

  // running workout (OPGG side; the session itself is OpenStrap's)
  String? workoutId;
  String? runTemplate;
  int startMs = 0;
  WPhase phase = WPhase.idle;
  int breakMs = 0, pauseStart = 0, breaks = 0;
  List<LoggedSet> sets = [];
  int restAt = 0; // when the last set was logged (rest timer start)
  // Paket 28: rest between sets, counted apart from the real pauses. A rest
  // runs from "Satz" until its timer ends, or until the next set / "Pause"
  // / "Beenden" if that comes first. No timer (aus) = no rest counted.
  int restMs = 0, restFrom = 0, restLen = 0; // restLen in s
  bool restCounted = false;
  bool _restBuzzed = false;
  final Map<String, (double?, int)> draft = {}; // key → (kg, reps)

  /// Every finished training from Notion ("Trainings" + "Sätze") and the ones
  /// still waiting for the sync, newest first.
  List<FitSession> recent = [];
  bool loaded = false;

  Future<void> Function()? buzz;
  Timer? _watch;

  int _stamp = -1;
  void _onNotion() {
    final n = NotionStore.instance;
    if (n.mirrorStamp == _stamp && n.queue.length == _qLen) return;
    unawaited(reload());
  }

  int _qLen = -1;

  /// Units as Notion has them, with the app's changes still on their way.
  List<FitTemplate> get templates {
    final n = NotionStore.instance;
    final out = <FitTemplate>[];
    final pendingIds = {for (final o in n.pendingOps('unit')) '${o['lid']}'};
    final localById = {for (final t in _local) t.id: t};
    for (final r in n.mUnits.rows) {
      if (_deleted.contains(r.id)) continue;
      final own = localById[r.id];
      out.add(own != null && pendingIds.contains(r.id)
          ? own
          : FitTemplate(r.id, r.s('Name') ?? 'Einheit', parseUnitText(r.s('Übungen') ?? '')));
    }
    final have = {for (final t in out) bareId(t.id)};
    for (final t in _local) {
      final pid = n.unitPage(t.id);
      if (have.contains(bareId(t.id)) || (pid != null && have.contains(bareId(pid)))) continue;
      if (_deleted.contains(t.id) || !pendingIds.contains(t.id)) continue;
      out.add(t);
    }
    return out;
  }

  FitTemplate? get tpl {
    final ts = templates;
    final cur = current == null ? null : (NotionStore.instance.unitPage(current!) ?? current);
    return ts.where((t) => t.id == current || (cur != null && bareId(t.id) == bareId(cur))).firstOrNull ??
        ts.firstOrNull;
  }

  void _load() {
    // Paket 9 (Jonas): old local templates are deleted, not copied.
    if (!Prefs.getBool(_kWiped, false)) {
      Prefs.setString(_kTpl, '[]');
      Prefs.setString(_kCur, '');
      Prefs.setBool(_kWiped, true);
    }
    try {
      final t = jsonDecode(Prefs.getString(_kLocal, '{}'));
      if (t is Map) {
        _local = [for (final x in (t['u'] as List? ?? const [])) if (x is Map) FitTemplate.fromJson(x)];
        _deleted = {for (final x in (t['d'] as List? ?? const [])) '$x'};
      }
    } catch (_) {}
    current = Prefs.getString(_kCur, '').isEmpty ? null : Prefs.getString(_kCur, '');
    restSel = Prefs.getInt(_kRest, 90);
    try {
      final m = jsonDecode(Prefs.getString(_kNames, '{}')) as Map;
      customNames = {for (final e in m.entries) '${e.key}': '${e.value}'};
    } catch (_) {}
    try {
      final r = jsonDecode(Prefs.getString(_kRun, ''));
      if (r is Map && r['id'] != null) {
        workoutId = '${r['id']}';
        runTemplate = r['tpl'] as String?;
        startMs = (r['start'] as num).toInt();
        phase = WPhase.values.byName('${r['phase']}');
        breakMs = (r['bm'] as num?)?.toInt() ?? 0;
        pauseStart = (r['ps'] as num?)?.toInt() ?? 0;
        breaks = (r['br'] as num?)?.toInt() ?? 0;
        restAt = (r['ra'] as num?)?.toInt() ?? 0;
        restMs = (r['rm'] as num?)?.toInt() ?? 0;
        restFrom = (r['rf'] as num?)?.toInt() ?? 0;
        restLen = (r['rl'] as num?)?.toInt() ?? 0;
        restCounted = r['rc'] == true;
        sets = [
          for (final s in (r['sets'] as List? ?? const []))
            if (s is Map)
              LoggedSet('${s['k']}', (s['r'] as num).toInt(),
                  loadKg: (s['kg'] as num?)?.toDouble(),
                  at: DateTime.fromMillisecondsSinceEpoch((s['t'] as num).toInt()))
        ];
      }
    } catch (_) {
      workoutId = null;
    }
    _arm();
    unawaited(reload());
  }

  void _saveTpl() {
    Prefs.setString(_kLocal, jsonEncode({
      'u': [for (final t in _local) t.toJson()],
      'd': _deleted.toList(),
    }));
    Prefs.setString(_kCur, current ?? '');
    Prefs.setString(_kNames, jsonEncode(customNames));
  }

  void _saveRun() {
    if (workoutId == null) {
      Prefs.setString(_kRun, '');
      return;
    }
    Prefs.setString(
        _kRun,
        jsonEncode({
          'id': workoutId, 'tpl': runTemplate, 'start': startMs, 'phase': phase.name,
          'bm': breakMs, 'ps': pauseStart, 'br': breaks, 'ra': restAt,
          'rm': restMs, 'rf': restFrom, 'rl': restLen, 'rc': restCounted,
          'sets': [
            for (final s in sets)
              {'k': s.exerciseKey, 'r': s.reps, 'kg': s.loadKg, 't': s.at.millisecondsSinceEpoch}
          ],
        }));
  }

  // ── units (Notion "Einheiten") ──

  void pick(String id) {
    current = id;
    _saveTpl();
    notifyListeners();
  }

  /// Paket 10: what an undo of a unit change restores locally.
  VoidCallback _snapUnits() {
    final l = [..._local], d = {..._deleted}, c = current, cn = {...customNames};
    return () {
      _local = l;
      _deleted = d;
      current = c;
      customNames = cn;
      _saveTpl();
      notifyListeners();
    };
  }

  /// Paket 10: "wird gespeichert" and 10 s Rückgängig for every unit change.
  void _undoable(String msg, VoidCallback restore, List<Held> held) {
    OToast.instance.show(msg, undo: () {
      NotionStore.instance.undoHeld(held);
      restore();
    });
  }

  /// Keeps a changed unit until Notion has it and queues it.
  Held _put(FitTemplate t) {
    _local = [for (final x in _local) if (x.id != t.id) x, t];
    _saveTpl();
    final n = NotionStore.instance;
    final isPage = t.id.contains('-');
    final h = n.queueUnit(t.id, isPage ? t.id : null, t.name, unitText(t.ex));
    notifyListeners();
    return h;
  }

  void createTemplate(String name) {
    final n = name.trim();
    if (n.isEmpty) return;
    final snap = _snapUnits();
    final t = FitTemplate('u${DateTime.now().millisecondsSinceEpoch}', n, const []);
    current = t.id;
    _undoable('Einheit „$n“ angelegt', snap, [_put(t)]);
  }

  void deleteTemplate(String id) {
    final n = NotionStore.instance;
    final snap = _snapUnits();
    final name = templates.where((t) => t.id == id).firstOrNull?.name ?? 'Einheit';
    _deleted = {..._deleted, id};
    _local = [for (final t in _local) if (t.id != id) t];
    final h = n.queueUnitDelete(id, id.contains('-') ? id : n.unitPage(id));
    if (current == id) current = templates.firstOrNull?.id;
    _saveTpl();
    notifyListeners();
    _undoable('„$name“ gelöscht', snap, [h]);
  }

  /// Adds an exercise by name: one from Notion "Übungen" (or OpenStrap's
  /// catalogue while "Übungen" is still empty) when the name matches, else an
  /// own exercise, which also goes to "Übungen".
  void addExercise(String raw, {String? key}) {
    final t = tpl;
    final n = raw.trim();
    if (t == null || (n.isEmpty && key == null)) return;
    final k = key ?? exerciseKeyFor(n);
    if (t.ex.any((e) => e.key == k)) return;
    final snap = _snapUnits();
    final held = <Held>[];
    final def = exerciseByKey(k);
    final known = exerciseNameOf(k);
    if (known == null) {
      customNames[k] = n;
      final h = NotionStore.instance.queueExercise(k, n, false);
      if (h != null) held.add(h);
    }
    final last = lastOf(k);
    final ex = FitEx(k, known ?? n,
        reps: last?.reps ?? 10, kg: last?.loadKg ?? (def == null || def.bodyweight ? null : 20));
    held.add(_put(FitTemplate(t.id, t.name, [...t.ex, ex])));
    _undoable('${ex.name} hinzugefügt', snap, held);
  }

  void removeExercise(String key) {
    final t = tpl;
    if (t == null) return;
    final snap = _snapUnits();
    final name = t.ex.where((e) => e.key == key).firstOrNull?.name ?? 'Übung';
    _undoable('$name entfernt', snap, [_put(FitTemplate(t.id, t.name, [for (final e in t.ex) if (e.key != key) e]))]);
  }

  // ── history (Notion "Trainings" + "Sätze") ──

  /// Sets of the newest finished session per exercise ("zuletzt").
  final Map<String, List<LoggedSet>> _lastByEx = {};
  List<LoggedSet> lastSets(String key) => _lastByEx[key] ?? const [];
  LoggedSet? lastOf(String key) => lastSets(key).lastOrNull;

  Future<void> reload() async {
    final n = NotionStore.instance;
    _stamp = n.mirrorStamp;
    _qLen = n.queue.length;
    try {
      final setsBy = <String, List<NRow>>{};
      for (final r in n.mSets.rows) {
        for (final t in r.rel('Training')) {
          (setsBy[bareId(t)] ??= []).add(r);
        }
      }
      final out = <FitSession>[];
      for (final r in n.mTrain.rows) {
        final a = r.start('Zeit');
        if (a == null) continue;
        final rows = setsBy[bareId(r.id)];
        List<LoggedSet> s;
        if (rows != null && rows.isNotEmpty) {
          rows.sort((x, y) => (x.n('Nr') ?? 0).compareTo(y.n('Nr') ?? 0));
          s = [
            for (final x in rows)
              if (x.n('Wiederholungen') != null)
                LoggedSet(x.s('Schlüssel') ?? exerciseKeyFor(x.s('Übung') ?? ''), x.n('Wiederholungen')!.round(),
                    loadKg: x.n('Gewicht (kg)')?.toDouble(), at: x.start('Zeit') ?? a)
          ];
        } else {
          s = parseSetsText(r.s('Sätze') ?? '', a); // trainings from before "Sätze"
        }
        final pause = r.n('Pausen gesamt (min)') ?? r.n('Pausen (min)');
        out.add(FitSession(
          r.id,
          a,
          r.n('Dauer (min)')?.round() ?? 0,
          r.n('Strain')?.toDouble(),
          r.n('Max Puls')?.round(),
          s,
          r.s('Einheit') ?? r.s('Vorlage'),
          pause == null ? 0 : (pause * 60000).round(),
          hasPause: pause != null,
          avgHr: r.n('Ø Puls')?.round(),
          restMin: r.n('Satzpausen (min)')?.round(),
          kcal: r.n('kcal')?.toDouble(),
          zones: r.s('Zonen (min)'),
        ));
      }
      // Finished but not in Notion yet: "wartet auf Sync".
      for (final o in n.pendingOps('training')) {
        if (o['tid'] != null && n.mTrain.rows.any((r) => bareId(r.id) == bareId('${o['tid']}'))) continue;
        final a = DateTime.fromMillisecondsSinceEpoch((o['a'] as num).toInt());
        out.add(FitSession(
          '${o['id']}',
          a,
          (o['dur'] as num?)?.toInt() ?? 0,
          (o['strain'] as num?)?.toDouble(),
          (o['max'] as num?)?.toInt(),
          [
            for (final x in (o['sl'] as List? ?? const []))
              if (x is Map)
                LoggedSet('${x['k']}', (x['r'] as num).toInt(),
                    loadKg: (x['kg'] as num?)?.toDouble(),
                    at: DateTime.fromMillisecondsSinceEpoch((x['t'] as num?)?.toInt() ?? 0))
          ],
          o['tpl'] as String?,
          ((o['pause'] as num?)?.toInt() ?? 0) * 60000,
          hasPause: o['pause'] != null,
          avgHr: (o['avg'] as num?)?.toInt(),
          pending: true,
          restMin: (o['rest'] as num?)?.toInt(),
          kcal: (o['kcal'] as num?)?.toDouble(),
          zones: o['zones'] as String?,
        ));
      }
      out.sort((x, y) => y.start.compareTo(x.start));
      recent = out;
      _lastByEx.clear();
      for (final s in out) {
        for (final x in s.sets) {
          if (_lastByEx.containsKey(x.exerciseKey)) continue;
          _lastByEx[x.exerciseKey] = [for (final y in s.sets) if (y.exerciseKey == x.exerciseKey) y];
        }
      }
    } catch (_) {/* keeps what it had */}
    // Units that reached Notion no longer need the local copy.
    final pendingIds = {for (final o in n.pendingOps('unit')) '${o['lid']}'};
    final delPending = {for (final o in n.pendingOps('unit_del')) '${o['lid']}'};
    final before = _local.length + _deleted.length;
    _local = [for (final t in _local) if (pendingIds.contains(t.id)) t];
    _deleted = {for (final d in _deleted) if (delPending.contains(d)) d};
    if (current != null && !current!.contains('-')) {
      final pid = n.unitPage(current!);
      if (pid != null) current = pid;
    }
    if (_local.length + _deleted.length != before) _saveTpl();
    loaded = true;
    notifyListeners();
  }

  /// Every finished session of [key], oldest first: (day, sets).
  Future<List<(DateTime, List<LoggedSet>)>> historyOf(String key) async {
    final out = <(DateTime, List<LoggedSet>)>[];
    for (final s in recent) {
      final l = [for (final x in s.sets) if (x.exerciseKey == key) x];
      if (l.isNotEmpty) out.add((s.start, l));
    }
    out.sort((a, b) => a.$1.compareTo(b.$1));
    return out;
  }

  // ── running workout ──

  int get now => DateTime.now().millisecondsSinceEpoch;
  int get curBreak => phase == WPhase.paused ? now - pauseStart : 0;

  /// Training time without the pauses.
  int get activeMs => workoutId == null ? 0 : math.max(0, now - startMs - breakMs - curBreak);

  /// Paket 28: rest of the set that is resting right now (capped at its timer).
  int get curRest => restFrom == 0 ? 0 : math.min(math.max(0, now - restFrom), restLen * 1000);

  /// Paket 28: all rest between sets so far.
  int get restTotal => restMs + curRest;

  void _closeRest(int t) {
    if (restFrom == 0) return;
    restMs += math.min(math.max(0, t - restFrom), restLen * 1000);
    restFrom = 0;
  }

  bool start(AppState app) {
    if (workoutId != null) return true;
    // Paket 10: the last training is still in its undo window – end it now,
    // OpenStrap needs a moment before the next one can start.
    if (_ending != null) {
      unawaited(flushEnd());
      OToast.instance.show('Letztes Training wird gespeichert – gleich nochmal tippen');
      return false;
    }
    if (app.activeWorkout != null) {
      OToast.instance.show('In OpenStrap läuft schon ein Workout');
      return false;
    }
    app.startWorkout(type: kFitType);
    final id = app.activeWorkout?.workoutId;
    if (id == null) {
      OToast.instance.show('Training konnte nicht starten');
      return false;
    }
    workoutId = id;
    runTemplate = tpl?.name;
    startMs = now;
    phase = WPhase.running;
    breakMs = breaks = pauseStart = restAt = 0;
    restMs = restFrom = restLen = 0;
    restCounted = false;
    sets = [];
    _restBuzzed = false;
    _saveRun();
    _arm();
    notifyListeners();
    return true;
  }

  void primary(AppState app) {
    if (phase == WPhase.idle) {
      start(app);
      return;
    }
    _togglePause();
  }

  /// Pause / Weiter of a running training (also from the lock screen).
  void _togglePause() {
    switch (phase) {
      case WPhase.idle:
        return;
      case WPhase.running:
        phase = WPhase.paused;
        pauseStart = now;
        _closeRest(pauseStart);
        breaks++;
      case WPhase.paused:
        breakMs += now - pauseStart;
        pauseStart = 0;
        phase = WPhase.running;
    }
    _saveRun();
    _arm();
    notifyListeners();
  }

  void logSet(AppState app, String key, double? kg, int reps) {
    if (workoutId == null && !start(app)) return;
    _addSet(key, kg, reps);
  }

  /// Logs a set of the running training (also from the lock screen).
  void _addSet(String key, double? kg, int reps) {
    if (workoutId == null) return;
    if (phase == WPhase.paused) _togglePause();
    sets = [...sets, LoggedSet(key, reps, loadKg: kg, at: DateTime.now())];
    restAt = now;
    _closeRest(restAt);
    if (restSel > 0) {
      restFrom = restAt;
      restLen = restSel;
      restCounted = true;
    }
    _restBuzzed = false;
    _saveRun();
    _bank();
    _arm();
    notifyListeners();
  }

  void deleteSet(int index) {
    if (index < 0 || index >= sets.length) return;
    sets = [...sets]..removeAt(index);
    _saveRun();
    _bank();
    _pushLa();
    notifyListeners();
  }

  /// Every set goes to OpenStrap's table at once: a typed set is the one thing
  /// no sensor can reproduce (same reasoning as workout_screen `_bankSets`).
  void _bank() {
    final id = workoutId;
    if (id == null) return;
    unawaited(LocalDb.replaceStrengthSets(id, strengthSetsToRows(sets)).catchError((_) {}));
  }

  void setRest(int sec) {
    restSel = sec;
    Prefs.setInt(_kRest, sec);
    _arm();
    notifyListeners();
  }

  /// ms left in the rest between sets, null when no rest is counting.
  int? get restLeft {
    if (restSel == 0 || restAt == 0 || phase != WPhase.running) return null;
    final left = restSel * 1000 - (now - restAt);
    return left < -60000 ? null : left;
  }

  void _arm() {
    // Paket 28: every state change also reaches the lock screen.
    _pushLa();
    _armLa();
    _watch?.cancel();
    _watch = null;
    if (phase != WPhase.running || restSel == 0) return;
    _watch = Timer.periodic(const Duration(seconds: 2), (_) => _check());
  }

  void _check() {
    final l = restLeft;
    if (l != null && l <= 0 && !_restBuzzed) {
      _restBuzzed = true;
      unawaited(buzz?.call());
      Buzz.alert();
      _pushLa();
      notifyListeners();
    }
  }


  // ── Paket 28: lock screen (Live Activity) ──

  Timer? _laPoll;

  /// The unit this training runs, if it is still there.
  FitTemplate? get _runTpl => runTemplate == null
      ? null
      : templates.where((t) => t.name == runTemplate).firstOrNull;

  /// What "Satz ✓" on the lock screen logs: the last set again (same exercise,
  /// reps, weight). Once that exercise has its planned sets, the unit's next
  /// exercise not done yet, with the entry the page shows for it (draft, last
  /// time, plan). Before any set: the unit's first exercise. Null without a
  /// set and without a unit — then the tap is left for the page.
  ({String key, double? kg, int reps})? nextSetGuess() {
    final t = _runTpl;
    ({String key, double? kg, int reps}) entryFor(FitEx e) {
      final d = draft[e.key];
      if (d != null) return (key: e.key, kg: d.$1, reps: d.$2);
      final l = lastOf(e.key);
      if (l != null) return (key: e.key, kg: l.loadKg, reps: l.reps);
      return (key: e.key, kg: e.kg, reps: e.reps);
    }

    final last = sets.lastOrNull;
    if (last == null) {
      final first = t?.ex.firstOrNull;
      return first == null ? null : entryFor(first);
    }
    final plan = t?.ex.where((e) => e.key == last.exerciseKey).firstOrNull;
    final doneOfLast = sets.where((s) => s.exerciseKey == last.exerciseKey).length;
    if (t != null && plan != null && doneOfLast >= plan.sets) {
      for (final e in t.ex) {
        if (sets.where((s) => s.exerciseKey == e.key).length < e.sets) return entryFor(e);
      }
    }
    return (key: last.exerciseKey, kg: last.loadKg, reps: last.reps);
  }

  /// "Push · Satz 7 von 15 · Bankdrücken" (planned sets from the unit).
  String _laLabel() {
    final t = _runTpl;
    final planned = t == null ? 0 : t.ex.fold<int>(0, (a, e) => a + e.sets);
    final n = sets.length;
    final next = nextSetGuess();
    return [
      runTemplate ?? 'Training',
      planned > 0 ? 'Satz $n von $planned' : '$n ${n == 1 ? 'Satz' : 'Sätze'}',
      if (next != null) exName(next.key),
    ].join(' · ');
  }

  /// Pushes Delta's part of the lock screen frame (empty when nothing runs).
  void _pushLa() {
    if (workoutId == null) {
      unawaited(LiveActivity.setExtra(const {}));
      return;
    }
    final left = restLeft;
    final String ph;
    if (phase == WPhase.paused) {
      ph = 'pause';
    } else if (left != null && left > 0) {
      ph = 'rest';
    } else if (left != null) {
      ph = 'next';
    } else {
      ph = 'run';
    }
    unawaited(LiveActivity.setExtra({
      'label': _laLabel(),
      'phase': ph,
      'restEndMs': ph == 'rest' ? (restAt + restSel * 1000).toDouble() : null,
      'pausedAtMs': ph == 'pause' ? pauseStart.toDouble() : null,
    }));
    unawaited(_laWrite('opgg_rest_sec', restSel));
  }

  static Future<void> _laWrite(String k, int v) async {
    try {
      await WidgetService.init();
      await HomeWidget.saveWidgetData<int>(k, v);
    } catch (_) {}
  }

  static Future<int> _laTake(String k) async {
    try {
      await WidgetService.init();
      final v = await HomeWidget.getWidgetData<int>(k, defaultValue: 0) ?? 0;
      if (v > 0) await HomeWidget.saveWidgetData<int>(k, 0);
      return v;
    } catch (_) {
      return 0;
    }
  }

  /// Taps on the lock screen buttons arrive as counters in the App Group;
  /// this 1 Hz poll turns them into sets and pauses while a training runs.
  void _armLa() {
    _laPoll?.cancel();
    _laPoll = null;
    if (workoutId == null) return;
    var busy = false;
    _laPoll = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (busy || workoutId == null) return;
      busy = true;
      try {
        final pauses = await _laTake('opgg_pause_taps');
        if (pauses.isOdd) _togglePause();
        final taps = await _laTake('opgg_set_taps');
        for (var i = 0; i < taps; i++) {
          final g = nextSetGuess();
          if (g == null) break;
          _addSet(g.key, g.kg, g.reps);
        }
        if (pauses > 0 || taps > 0) _pushLa();
      } finally {
        busy = false;
      }
    });
  }

  /// Paket 10: "Training beenden" is held for the undo window like every
  /// write. The page goes idle at once; only after 10 s does OpenStrap close
  /// its session, the sets are written once more (OpenStrap needs them) and
  /// the training with its sets is queued for Notion ("Trainings" + "Sätze").
  /// "Rückgängig" in that time simply carries on with the training. The run
  /// stays saved until then, so a closed app keeps the training.
  Timer? _ending;
  Future<void> Function()? _commitEnd;
  bool get ending => _ending != null;

  /// Runs a held end now (e.g. a new training is started meanwhile).
  Future<void> flushEnd() async {
    final c = _commitEnd;
    _ending?.cancel();
    _ending = null;
    _commitEnd = null;
    if (c != null) await c();
  }

  /// Ends the workout (see above). Returns false if nothing ran.
  Future<bool> finish(AppState app) async {
    final id = workoutId;
    if (id == null || _ending != null) return false;
    if (phase == WPhase.paused) {
      breakMs += now - pauseStart;
      pauseStart = 0;
      phase = WPhase.running;
    }
    final end = now;
    // Paket 28: the rest that was running ends with the training.
    final restBefore = (rm: restMs, rf: restFrom);
    _closeRest(end);
    final keep = (
      tpl: runTemplate, start: startMs, bm: breakMs, br: breaks, ra: restAt, sets: [...sets],
      rm: restMs, rl: restLen, rc: restCounted,
    );
    void restore() {
      workoutId = id;
      runTemplate = keep.tpl;
      startMs = keep.start;
      breakMs = keep.bm;
      breaks = keep.br;
      restAt = keep.ra;
      restMs = restBefore.rm;
      restFrom = restBefore.rf;
      restLen = keep.rl;
      restCounted = keep.rc;
      sets = keep.sets;
      phase = WPhase.running;
      _saveRun();
      _arm();
      notifyListeners();
    }

    workoutId = null;
    runTemplate = null;
    phase = WPhase.idle;
    sets = [];
    restAt = breakMs = breaks = pauseStart = 0;
    restMs = restFrom = restLen = 0;
    restCounted = false;
    _arm();
    notifyListeners();
    _commitEnd = () async {
      final w = app.activeWorkout;
      final hrs = w != null && w.workoutId == id ? w.perMinuteHr() : const <double>[];
      final avgHr = hrs.isEmpty ? null : hrs.reduce((a, b) => a + b) / hrs.length;
      final maxHr = w != null && w.workoutId == id && w.maxHrSeen > 0 ? w.maxHrSeen : null;
      final strain = w != null && w.workoutId == id ? w.strain : null;
      // Paket 31 (30c): kcal and minutes per zone go to Notion as well.
      final kcal = w != null && w.workoutId == id ? w.caloriesOrNull : null;
      final zones = w != null && w.workoutId == id ? zonesText(w.zoneMinutes()) : null;
      final done = keep.sets;
      try {
        if (w != null && w.workoutId == id) await app.stopWorkout();
        await LocalDb.replaceStrengthSets(id, strengthSetsToRows(done));
      } catch (_) {
        restore();
        OToast.instance.show('Speichern fehlgeschlagen – Sätze bleiben, bitte nochmal beenden');
        return;
      }
      var vol = 0.0;
      for (final s in done) {
        if (s.loadKg != null) vol += s.loadKg! * s.reps;
      }
      NotionStore.instance.queueTraining(
        id: id,
        template: keep.tpl,
        start: DateTime.fromMillisecondsSinceEpoch(keep.start),
        end: DateTime.fromMillisecondsSinceEpoch(end),
        activeMin: ((end - keep.start - keep.bm) / 60000).round(),
        breakMin: (keep.bm / 60000).round(),
        volumeKg: done.any((s) => s.loadKg != null) ? vol : null,
        setCount: done.length,
        setsText: setsText(done),
        setList: [
          for (final s in done)
            {'k': s.exerciseKey, 'n': exName(s.exerciseKey), 'kg': s.loadKg, 'r': s.reps, 't': s.at.millisecondsSinceEpoch}
        ],
        breakCount: keep.br,
        restMin: keep.rc ? (keep.rm / 60000).round() : null,
        avgHr: avgHr?.round(),
        maxHr: maxHr,
        strain: strain,
        kcal: kcal?.toDouble(),
        zones: zones,
      );
      if (keep.rc && keep.rl > 0) saveRestLen(id, keep.rl);
      if (workoutId == null) _saveRun(); // the saved run goes only now
      notifyListeners();
      unawaited(reload());
    };
    _ending = Timer(NotionStore.kUndoWindow, () => unawaited(flushEnd()));
    final n = keep.sets.length;
    OToast.instance.show(
        // Paket 28: the end shows all three times.
        'Training beendet · $n ${n == 1 ? 'Satz' : 'Sätze'} · ${_clock(end - keep.start)} gesamt'
        '${keep.rc ? ' · Satzpausen ${_clock(keep.rm)}' : ''} · Pausen ${_clock(keep.bm)}'
        '${NotionStore.instance.configured ? ' · an Notion' : ''}',
        undo: () {
      _ending?.cancel();
      _ending = null;
      _commitEnd = null;
      restore();
    });
    return true;
  }
}

// ── Heute ────────────────────────────────────────────────────────────────────

String _clock(int ms) {
  final t = ms ~/ 1000;
  final h = t ~/ 3600, m = (t % 3600) ~/ 60, s = t % 60;
  return h > 0 ? '$h:${pad2(m)}:${pad2(s)}' : '${pad2(m)}:${pad2(s)}';
}

String _mmss(int ms) {
  final t = math.max(0, (ms / 1000).ceil());
  return '${t ~/ 60}:${pad2(t % 60)}';
}

String _secTxt(int v) => v >= 60 ? (v % 60 == 0 ? '${v ~/ 60} min' : '${v ~/ 60}:${pad2(v % 60)} min') : '$v s';

class FitnessToday extends StatefulWidget {
  final OpggDay day;
  const FitnessToday({super.key, required this.day});
  @override
  State<FitnessToday> createState() => _FitnessTodayState();
}

class _FitnessTodayState extends State<FitnessToday> {
  final f = FitStore.instance;
  Timer? _tick;
  AppState? _app;
  bool _tplMenu = false, _restMenu = false, _creating = false;
  // Paket 22: the big training area stays folded until a training runs (or
  // Jonas opens it to edit the Einheit); menus hang below their chip.
  bool _open = false;
  final _stackKey = GlobalKey(), _tplKey = GlobalKey(), _restKey = GlobalKey();

  /// Top of a menu right below [k], in the coordinates of the page's Stack.
  double _below(GlobalKey k, double fallback) {
    final box = k.currentContext?.findRenderObject() as RenderBox?;
    final stack = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || stack == null || !box.attached || !stack.attached) return fallback;
    return box.localToGlobal(Offset(0, box.size.height + 6), ancestor: stack).dy;
  }

  /// Paket 22: tapping an open training routine picks its Einheit (Bezug).
  void _pickRoutine(String ref) {
    final want = ref.trim().toLowerCase();
    for (final x in f.templates) {
      if (x.name.trim().toLowerCase() == want) {
        if (f.workoutId == null) f.pick(x.id);
        Buzz.pick();
        setState(() {});
        return;
      }
    }
    OToast.instance.show('Keine Einheit „$ref“ gefunden');
  }

  Widget _unitChip(FitTemplate? t) => GestureDetector(
        key: _tplKey,
        onTap: () => setState(() {
          _tplMenu = !_tplMenu;
          _creating = f.templates.isEmpty;
        }),
        child: Container(
          height: 52,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: tileDeco(),
          child: Row(children: [
            Text('EINHEIT', style: O.label),
            const SizedBox(width: 10),
            Expanded(
                child: Text(t?.name ?? 'Neue Einheit erstellen',
                    overflow: TextOverflow.ellipsis, style: O.body.copyWith(color: t == null ? O.ink3 : O.ink))),
            Icon(_tplMenu ? Icons.expand_less : Icons.expand_more, size: 18, color: O.ink3),
          ]),
        ),
      );
  int? _selSet;
  final _newTpl = TextEditingController();
  final _newEx = TextEditingController();
  final _exFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    _app = context.read<AppState>();
    _app!.retainLiveHrView();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && f.phase != WPhase.idle) setState(() {});
    });
    _exFocus.addListener(() => setState(() {}));
    _newEx.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _tick?.cancel();
    _app?.releaseLiveHrView();
    _newTpl.dispose();
    _newEx.dispose();
    _exFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    return ListenableBuilder(
      listenable: f,
      builder: (context, _) {
        final t = f.tpl;
        final left = f.restLeft;
        final rState = left == null ? 'idle' : left <= 0 ? 'due' : left <= 15000 ? 'soon' : 'ok';
        final rColor = switch (rState) { 'ok' => O.green, 'soon' => O.orange, 'due' => O.red, _ => O.grey };
        final rLabel = f.restSel == 0
            ? 'Satzpause aus'
            : rState == 'idle'
                ? 'Satzpause ${_secTxt(f.restSel)}'
                : rState == 'due'
                    ? 'Nächster Satz'
                    : 'Pause ${_mmss(left!)}';
        final w = app.activeWorkout;
        final live = f.workoutId != null && w?.workoutId == f.workoutId ? w : null;
        final strain = live?.strain;
        final sub = switch (f.phase) {
          WPhase.paused => 'Pause seit ${_clock(f.curBreak)}',
          WPhase.running => rState == 'ok' || rState == 'soon'
              ? 'Satzpause · noch ${_mmss(left!)}'
              : rState == 'due'
                  ? 'Weiter mit dem nächsten Satz · Band vibriert'
                  : strain == null
                      ? '${f.sets.length} ${f.sets.length == 1 ? 'Satz' : 'Sätze'}'
                      : 'Strain ${de(strain, 1)} · ${f.sets.length} ${f.sets.length == 1 ? 'Satz' : 'Sätze'}',
          WPhase.idle => t == null
              ? 'Leg zuerst eine Einheit an'
              : t.ex.isEmpty
                  ? 'Füg unten Übungen hinzu'
                  : 'Start oder einfach den ersten Satz speichern',
        };
        final hr = f.phase != WPhase.idle && app.isConnected ? app.liveHr : null;
        final hrs = live?.perMinuteHr() ?? const <double>[];
        final avg = hrs.isEmpty ? null : hrs.reduce((a, b) => a + b) / hrs.length;
        var done = 0, total = 0;
        for (final e in t?.ex ?? const <FitEx>[]) {
          total += e.sets;
          done += f.sets.where((s) => s.exerciseKey == e.key).length;
        }

        final big = _open || f.phase != WPhase.idle || f.sets.isNotEmpty;

        return Stack(key: _stackKey, children: [
          GestureDetector(
            onTap: () => setState(() => _selSet = null),
            child: ListView(
              padding: pagePad(context),
              children: [
                // Paket 22: steps + kcal, this week's trainings, then the rest.
                MoveCard(day: widget.day),
                const SizedBox(height: 12),
                WeekTrainings(onPick: _pickRoutine),
                // Paket 21a: efforts the band found without a started workout.
                const DetectedCard(kind: ActivityKind.workout),
                if (!big) ...[
                  // Paket 22: folded start area: Einheit chip + "Training starten".
                  _unitChip(t),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(
                      flex: 3,
                      child: OButton('Training starten', height: 54, onTap: () {
                        Buzz.done();
                        f.primary(app);
                      }),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: OButton('Übungen',
                          primary: false, height: 54, onTap: () => setState(() => _open = true)),
                    ),
                  ]),
                ] else ...[
                // Einheit
                Row(children: [
                  Expanded(child: _unitChip(t)),
                  if (f.phase == WPhase.idle && f.sets.isEmpty) ...[
                    const SizedBox(width: 8),
                    Press(
                      semanticLabel: 'Einklappen', // Paket 29c
                      onTap: () => setState(() => _open = false),
                      child: Container(
                        width: 52,
                        height: 52,
                        decoration: tileDeco(),
                        child: Icon(Icons.expand_less, size: 20, color: O.ink3),
                      ),
                    ),
                  ],
                ]),
                const SizedBox(height: 10),
                // Training
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                  decoration: wellDeco(),
                  child: Column(children: [
                    Row(children: [
                      Dot(switch (f.phase) {
                        WPhase.running => O.green,
                        WPhase.paused => O.orange,
                        WPhase.idle => O.grey,
                      }),
                      const SizedBox(width: 7),
                      Text(
                          switch (f.phase) {
                            WPhase.running => 'Training',
                            WPhase.paused => 'Pause',
                            WPhase.idle => 'Bereit',
                          },
                          style: O.body),
                      const Spacer(),
                      GestureDetector(
                        key: _restKey,
                        onTap: () => setState(() => _restMenu = !_restMenu),
                        child: Container(
                          height: 30,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(color: O.pill, borderRadius: BorderRadius.circular(999)),
                          child: Row(children: [
                            Dot(rColor, size: 6, blink: rState == 'ok' || rState == 'due'),
                            const SizedBox(width: 6),
                            Text(rLabel,
                                style: TextStyle(fontSize: 12, color: O.ink2, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
                            const SizedBox(width: 4),
                            Icon(_restMenu ? Icons.expand_less : Icons.expand_more, size: 14, color: O.ink3),
                          ]),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 18),
                    Text(_clock(f.activeMs),
                        style: TextStyle(
                            fontSize: 64, letterSpacing: -1.3,
                            fontWeight: FontWeight.w200,
                            height: 1,
                            fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback,
                            color: switch (f.phase) {
                              WPhase.running => O.ink,
                              WPhase.paused => O.muted,
                              WPhase.idle => O.dim,
                            })),
                    const SizedBox(height: 8),
                    Text(sub, style: O.small, textAlign: TextAlign.center),
                  ]),
                ),
                const SizedBox(height: 8),
                // Paket 28: rest between sets next to the real pauses.
                Row(children: [
                  Expanded(
                      child: _Mini('Satzpausen', f.restCounted ? _clock(f.restTotal) : '—',
                          f.restSel == 0 ? 'Timer aus' : 'nach jedem Satz')),
                  const SizedBox(width: 8),
                  Expanded(
                      child: _Mini('Pausen', _clock(f.breakMs + f.curBreak),
                          '${f.breaks} ${f.breaks == 1 ? 'Pause' : 'Pausen'}')),
                ]),
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(
                      child: _Mini(
                          'Puls',
                          hr == null ? '—' : '$hr bpm',
                          f.phase == WPhase.idle
                              ? 'während des Trainings'
                              : avg == null
                                  ? 'Ø —'
                                  : 'Ø ${avg.round()}${live!.maxHrSeen > 0 ? ' · max ${live.maxHrSeen}' : ''}',
                          dot: hr == null ? O.grey : O.green)),
                ]),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    flex: 3,
                    child: OButton(
                      switch (f.phase) {
                        WPhase.idle => 'Start',
                        WPhase.running => 'Pause',
                        WPhase.paused => 'Weiter',
                      },
                      onTap: () {
                        Buzz.done();
                        f.primary(app);
                      },
                      height: 54,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: OButton('Beenden',
                        primary: false,
                        height: 54,
                        onTap: f.phase == WPhase.idle ? null : () => _finish(app)),
                  ),
                ]),
                const SizedBox(height: 24),
                SectionHead('Übungen', hint: t == null || t.ex.isEmpty ? null : '$done/$total'),
                const SizedBox(height: 10),
                if (t != null)
                  Container(
                    decoration: tileDeco(),
                    child: Column(children: [
                      for (var i = 0; i < t.ex.length; i++) ...[
                        if (i > 0) Divider(height: 1, thickness: 1, color: O.line, indent: 14),
                        _exercise(app, t.ex[i]),
                      ],
                      if (t.ex.isNotEmpty) Divider(height: 1, thickness: 1, color: O.line),
                      _addField(),
                      if (_exFocus.hasFocus || _newEx.text.isNotEmpty) _suggestions(t),
                    ]),
                  )
                else
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: tileDeco(),
                    child: Text(
                        'Noch keine Einheit. Tipp oben auf „Neue Einheit erstellen“, z. B. „Brust · Bizeps“.',
                        style: O.small),
                  ),
                ],
                const SizedBox(height: 24),
                const LastTrainings(),
              ],
            ),
          ),
          if (_tplMenu) ..._tplOverlay(t),
          if (_restMenu) ..._restOverlay(),
        ]);
      },
    );
  }

  Widget _exercise(AppState app, FitEx e) {
    final done = [
      for (var i = 0; i < f.sets.length; i++)
        if (f.sets[i].exerciseKey == e.key) (i, f.sets[i])
    ];
    final last = f.lastSets(e.key);
    final top = last.isEmpty
        ? null
        : last.reduce((a, b) => (b.loadKg ?? -1) > (a.loadKg ?? -1) ||
                ((b.loadKg ?? -1) == (a.loadKg ?? -1) && b.reps > a.reps)
            ? b
            : a);
    final d = f.draft[e.key];
    final cur = done.isNotEmpty ? done.last.$2 : null;
    final kg = d != null ? d.$1 : (cur?.loadKg ?? top?.loadKg ?? e.kg);
    final reps = d?.$2 ?? cur?.reps ?? top?.reps ?? e.reps;
    final step = exerciseByKey(e.key)?.step ?? 2.5;
    // Bodyweight is "KG" (load null); stepping down from the first step reaches it.
    double? down(double? v) => v == null ? null : (v - step <= 0 ? null : v - step);
    double up(double? v) => v == null ? step : v + step;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        GestureDetector(
          onLongPress: () => _removeEx(e),
          child: Row(children: [
            Expanded(child: Text(e.name, style: O.body.copyWith(fontWeight: FontWeight.w600))),
            Text('${done.length}/${e.sets} · ${top == null ? 'neu' : 'zuletzt ${fmtKg(top.loadKg)} × ${top.reps}'}',
                style: O.small),
          ]),
        ),
        const SizedBox(height: 10),
        Row(children: [
          _Stepper(fmtKg(kg),
              onDec: kg == null ? null : () => setState(() => f.draft[e.key] = (down(kg), reps)),
              onInc: () => setState(() => f.draft[e.key] = (up(kg), reps)),
              label: 'Gewicht'),
          const SizedBox(width: 8),
          _Stepper('×$reps',
              onDec: reps <= 1 ? null : () => setState(() => f.draft[e.key] = (kg, reps - 1)),
              onInc: () => setState(() => f.draft[e.key] = (kg, reps + 1)),
              label: 'Wiederholungen'),
          const SizedBox(width: 8),
          Expanded(
              child: OButton('Satz', height: 44, onTap: () {
            Buzz.done();
            f.logSet(app, e.key, kg, reps);
            setState(() => f.draft.remove(e.key));
          })),
        ]),
        if (done.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (var j = 0; j < done.length; j++)
              Row(mainAxisSize: MainAxisSize.min, children: [
                GestureDetector(
                  onTap: () => setState(() => _selSet = _selSet == done[j].$1 ? null : done[j].$1),
                  child: Container(
                    height: 34,
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                        color: _selSet == done[j].$1 ? O.sel : O.pill,
                        borderRadius: BorderRadius.circular(999)),
                    child: Text('${j + 1} · ${fmtKg(done[j].$2.loadKg)} × ${done[j].$2.reps}',
                        style: TextStyle(
                            fontSize: 12,
                            fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback,
                            color: _selSet == done[j].$1 ? O.ink : O.ink2)),
                  ),
                ),
                if (_selSet == done[j].$1) ...[
                  const SizedBox(width: 4),
                  Semantics(
                    button: true,
                    label: 'Satz löschen',
                    child: GestureDetector(
                      onTap: () {
                        f.deleteSet(done[j].$1);
                        setState(() => _selSet = null);
                      },
                      child: Container(
                        width: 34,
                        height: 34,
                        decoration: const BoxDecoration(color: Color(0x33FF453A), shape: BoxShape.circle),
                        child: Icon(Icons.delete_outline, size: 16, color: O.red),
                      ),
                    ),
                  ),
                ],
              ]),
          ]),
        ],
      ]),
    );
  }

  Widget _addField() => Padding(
        padding: const EdgeInsets.all(10),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: _newEx,
              focusNode: _exFocus,
              maxLength: 30,
              style: TextStyle(color: O.ink, fontSize: 15),
              cursorColor: O.ink,
              textInputAction: TextInputAction.done,
              onSubmitted: (v) => _add(v),
              decoration: InputDecoration(
                counterText: '',
                isDense: true,
                hintText: 'Übung hinzufügen',
                hintStyle: TextStyle(color: O.ink3, fontSize: 15),
                filled: true,
                fillColor: O.well,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(width: 44, child: OButton('+', height: 44, onTap: () => _add(_newEx.text), semanticLabel: 'Übung hinzufügen')),
        ]),
      );

  void _add(String v, {String? key}) {
    f.addExercise(v, key: key);
    _newEx.clear();
    _exFocus.unfocus();
  }

  Widget _suggestions(FitTemplate t) {
    final q = _newEx.text.trim().toLowerCase();
    final inT = {for (final e in t.ex) e.key};
    // Exercises used before first, then the catalogue (German names).
    final used = <String>{
      for (final x in f.templates) for (final e in x.ex) e.key,
      for (final s in f.recent) for (final x in s.sets) x.exerciseKey,
    };
    final out = <(String, String)>[];
    for (final k in used) {
      if (inT.contains(k)) continue;
      final n = exName(k);
      if (q.isEmpty || n.toLowerCase().contains(q)) out.add((k, n));
    }
    if (q.isNotEmpty) {
      // Paket 9: suggestions from Notion "Übungen" (OpenStrap's catalogue
      // only while "Übungen" is still empty).
      final ex = NotionStore.instance.mEx.rows;
      if (ex.isNotEmpty) {
        for (final r in ex) {
          if (out.length >= 8) break;
          final k = r.s('Schlüssel'), nm = r.s('Name');
          if (k == null || nm == null || inT.contains(k) || used.contains(k)) continue;
          if (nm.toLowerCase().contains(q)) out.add((k, nm));
        }
      } else {
        for (final e in exerciseLibrary) {
          if (out.length >= 8) break;
          if (inT.contains(e.key) || used.contains(e.key)) continue;
          if (e.matches(q, 'de')) out.add((e.key, e.labelFor('de')));
        }
      }
    }
    if (out.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(q.isEmpty ? 'ZULETZT BENUTZT' : 'VORSCHLÄGE', style: O.label),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final s in out.take(8))
            GestureDetector(
              onTap: () => _add(s.$2, key: s.$1),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                decoration: BoxDecoration(color: O.pill, borderRadius: BorderRadius.circular(999)),
                child: Text('+ ${s.$2}${f.lastOf(s.$1) == null ? '' : ' · ${fmtSet(f.lastOf(s.$1)!)}'}',
                    style: TextStyle(fontSize: 12, color: O.ink2)),
              ),
            ),
        ]),
      ]),
    );
  }

  Future<void> _removeEx(FitEx e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: O.tile,
        title: Text('„${e.name}“ entfernen?', style: TextStyle(fontSize: 17, color: O.ink)),
        content: Text('Nur aus dieser Einheit. Gespeicherte Sätze bleiben.',
            style: TextStyle(color: O.ink2)),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(d).pop(false),
              child: Text('Abbrechen', style: TextStyle(color: O.ink3))),
          TextButton(
              onPressed: () => Navigator.of(d).pop(true),
              child: Text('Entfernen', style: TextStyle(color: O.red))),
        ],
      ),
    );
    if (ok == true) f.removeExercise(e.key);
  }

  Future<void> _finish(AppState app) async {
    Buzz.done();
    if (f.sets.isEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          backgroundColor: O.tile,
          title: Text('Ohne Sätze beenden?', style: TextStyle(fontSize: 17, color: O.ink)),
          content: Text('Das Training wird mit Zeit und Puls gespeichert.',
              style: TextStyle(color: O.ink2)),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(d).pop(false),
                child: Text('Weitertrainieren', style: TextStyle(color: O.ink3))),
            TextButton(
                onPressed: () => Navigator.of(d).pop(true),
                child: Text('Beenden', style: TextStyle(color: O.ink))),
          ],
        ),
      );
      if (ok != true) return;
    }
    // Paket 10: finish shows "wird gespeichert" with 10 s Rückgängig itself.
    await f.finish(app);
  }

  List<Widget> _tplOverlay(FitTemplate? t) => [
        Positioned.fill(
            child: GestureDetector(
                onTap: () => setState(() => _tplMenu = false), child: Container(color: Colors.transparent))),
        Positioned(
          top: _below(_tplKey, pageTop(context) + 70),
          left: 16,
          right: 16,
          child: Material(
            color: O.pill,
            elevation: 12,
            borderRadius: BorderRadius.circular(14),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final x in f.templates)
                  Press(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () {
                      f.pick(x.id);
                      setState(() => _tplMenu = false);
                    },
                    onLongPress: f.workoutId != null ? null : () => _deleteTpl(x),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                      child: Row(children: [
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(x.name, style: O.body),
                            Text('${x.ex.length} ${x.ex.length == 1 ? 'Übung' : 'Übungen'}', style: O.small),
                          ]),
                        ),
                        if (x.id == t?.id) Icon(Icons.check, size: 16, color: O.ink),
                      ]),
                    ),
                  ),
                if (f.templates.isNotEmpty) Divider(height: 8, color: O.line),
                if (!_creating)
                  Press(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => setState(() => _creating = true),
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 10, vertical: 11),
                      child: Row(children: [
                        Icon(Icons.add, size: 16, color: O.ink),
                        SizedBox(width: 8),
                        Text('Neue Einheit erstellen', style: O.body),
                      ]),
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.all(6),
                    child: Row(children: [
                      Expanded(
                        child: TextField(
                          controller: _newTpl,
                          autofocus: true,
                          maxLength: 30,
                          style: TextStyle(color: O.ink, fontSize: 15),
                          cursorColor: O.ink,
                          onSubmitted: (_) => _createTpl(),
                          decoration: InputDecoration(
                            counterText: '',
                            isDense: true,
                            hintText: 'z. B. Beine',
                            hintStyle: TextStyle(color: O.ink3),
                            filled: true,
                            fillColor: O.well,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                            border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(width: 100, child: OButton('Erstellen', height: 42, onTap: _createTpl)),
                    ]),
                  ),
              ]),
            ),
          ),
        ),
      ];

  void _createTpl() {
    f.createTemplate(_newTpl.text);
    _newTpl.clear();
    setState(() {
      _creating = false;
      _tplMenu = false;
    });
  }

  Future<void> _deleteTpl(FitTemplate x) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: O.tile,
        title: Text('Einheit „${x.name}“ löschen?', style: TextStyle(fontSize: 17, color: O.ink)),
        content: Text('Nur die Vorlage. Gespeicherte Trainings und Sätze bleiben.',
            style: TextStyle(color: O.ink2)),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(d).pop(false),
              child: Text('Abbrechen', style: TextStyle(color: O.ink3))),
          TextButton(
              onPressed: () => Navigator.of(d).pop(true),
              child: Text('Löschen', style: TextStyle(color: O.red))),
        ],
      ),
    );
    if (ok == true) {
      f.deleteTemplate(x.id);
      if (mounted) setState(() => _tplMenu = false);
    }
  }

  List<Widget> _restOverlay() => [
        Positioned.fill(
            child: GestureDetector(
                onTap: () => setState(() => _restMenu = false), child: Container(color: Colors.transparent))),
        Positioned(
          top: _below(_restKey, pageTop(context) + 124),
          right: 28,
          width: 200,
          child: Material(
            color: O.pill,
            elevation: 12,
            borderRadius: BorderRadius.circular(14),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(10, 6, 10, 4),
                  child: Text('PAUSE ZWISCHEN SÄTZEN', style: O.label),
                ),
                for (final v in const [60, 90, 120, 180, 0])
                  Press(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () {
                      f.setRest(v);
                      setState(() => _restMenu = false);
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                      child: Row(children: [
                        Expanded(child: Text(v == 0 ? 'Aus' : _secTxt(v), style: O.body)),
                        if (f.restSel == v) Icon(Icons.check, size: 16, color: O.ink),
                      ]),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      ];
}

class _Mini extends StatelessWidget {
  final String label, value, sub;
  final Color? dot;
  const _Mini(this.label, this.value, this.sub, {this.dot});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
        decoration: tileDeco(),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            if (dot != null) ...[Dot(dot!, size: 6), const SizedBox(width: 6)],
            Text(label, style: O.small),
          ]),
          const SizedBox(height: 4),
          Text(value, style: TextStyle(fontSize: 20, letterSpacing: -0.3, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
          const SizedBox(height: 2),
          Text(sub, style: O.small, maxLines: 1, overflow: TextOverflow.ellipsis),
        ]),
      );
}

class _Stepper extends StatelessWidget {
  final String text, label;
  final VoidCallback? onDec, onInc;
  const _Stepper(this.text, {required this.onDec, required this.onInc, required this.label});
  @override
  Widget build(BuildContext context) => Container(
        height: 44,
        decoration: BoxDecoration(color: O.well, borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          _b(Icons.remove, onDec, '$label weniger'),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 46),
            child: Text(text,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
          ),
          _b(Icons.add, onInc, '$label mehr'),
        ]),
      );

  Widget _b(IconData i, VoidCallback? onTap, String l) => Semantics(
        button: true,
        label: l,
        child: GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: SizedBox(
              width: 32, height: 44, child: Icon(i, size: 14, color: onTap == null ? O.ink3 : O.ink2)),
        ),
      );
}

// ── Woche / Monat ────────────────────────────────────────────────────────────

class FitnessPeriod extends StatelessWidget {
  final int n;
  final OpggDay day;
  const FitnessPeriod({super.key, required this.n, required this.day});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: FitStore.instance,
        builder: (context, _) {
          final f = FitStore.instance;
          final days = lastDays(periodDataDays(n));
          bool same(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
          final per = [for (final d in days) f.recent.where((s) => same(s.start, d)).toList()];
          final all = [for (final l in per) ...l];
          double? sumOr(List<FitSession> l, double? Function(FitSession) v) {
            var t = 0.0;
            var any = false;
            for (final s in l) {
              final x = v(s);
              if (x == null) continue;
              t += x;
              any = true;
            }
            return any ? t : null;
          }

          final vol = [for (final l in per) sumOr(l, (s) => s.volumeKg == null ? null : s.volumeKg! / 1000)];
          final time = [for (final l in per) l.isEmpty ? null : sumOr(l, (s) => s.durMin / 60)];
          final pause = [
            for (final l in per) sumOr(l, (s) => s.hasPause ? s.breakMs / 60000 : null)
          ];
          final strain = [for (final l in per) sumOr(l, (s) => s.strain)];
          final trainDays = per.where((l) => l.isNotEmpty).length;
          final withPause = all.where((s) => s.hasPause).toList();
          final avgPause = withPause.isEmpty
              ? null
              : withPause.fold<int>(0, (a, s) => a + s.breakMs) / withPause.length / 60000;
          final hours = time.whereType<double>().fold<double>(0, (a, b) => a + b);
          return ListView(
            padding: pagePad(context),
            children: [
              PeriodHead(n,
                  hint: '${wdDm(days.first)} – ${wdDm(days.last)}',
                  trailing: n == 7 ? const ReportPen(RKind.fitWeek) : n == 30 ? const ReportPen(RKind.fitMonth) : null),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                    child: SumTile('Trainings', all.isEmpty ? '—' : '${all.length}',
                        all.isEmpty ? 'noch keine Trainings' : 'an $trainDays von ${days.length} Tagen · ${de(hours, 1)} h',
                        height: 118)),
                const SizedBox(width: 8),
                Expanded(
                    child: SumTile('Ø Pause pro Training', avgPause == null ? '—' : '${avgPause.round()} min',
                        avgPause == null ? 'wird ab jetzt erfasst' : '${withPause.length} Trainings mit Pausen',
                        height: 118)),
              ]),
              if (n == 7 || n == 30) ReportPanel(n == 7 ? RKind.fitWeek : RKind.fitMonth),
              const SizedBox(height: 12),
              TrendCard(
                  spec: const TrendSpec('fit_vol', 'Volumen', 't', dec: 1),
                  days: days,
                  values: vol,
                  emptyNote: 'noch keine Sätze mit Gewicht'),
              const SizedBox(height: 12),
              TrendCard(
                  spec: const TrendSpec('fit_time', 'Trainingszeit', 'h', dec: 1),
                  days: days,
                  values: time,
                  emptyNote: 'noch keine Trainings'),
              const SizedBox(height: 12),
              TrendCard(
                  spec: const TrendSpec('fit_pause', 'Pausenzeit', 'min'),
                  days: days,
                  values: pause,
                  emptyNote: 'wird ab jetzt erfasst'),
              const SizedBox(height: 12),
              TrendCard(
                  spec: const TrendSpec('fit_strain', 'Strain im Training', '', dec: 1),
                  days: days,
                  values: strain,
                  emptyNote: 'braucht Puls vom Band'),
              // Paket 22: steps (with the Schrittziel) and kcal burned per day.
              const SizedBox(height: 12),
              TrendCard(
                  spec: TrendSpec('steps', 'Schritte', '',
                      goal: stepGoalOf(context.read<AppState>()).toDouble(), goalLabel: 'Ziel'),
                  days: days,
                  values: [for (final d in days) day.on('steps', d)],
                  emptyNote: 'braucht Daten vom Band'),
              const SizedBox(height: 12),
              TrendCard(
                  spec: const TrendSpec('calories_total', 'Verbrauch (Schätzung)', 'kcal'),
                  days: days,
                  values: [for (final d in days) day.on('calories_total', d)],
                  emptyNote: 'braucht Daten vom Band'),
            ],
          );
        },
      );
}

// ── Übungen (Fortschritt je Übung) ───────────────────────────────────────────

class FitnessExercises extends StatefulWidget {
  const FitnessExercises({super.key});
  @override
  State<FitnessExercises> createState() => _FitnessExercisesState();
}

class _FitnessExercisesState extends State<FitnessExercises> {
  final _open = <String>{};
  final _hist = <String, List<(DateTime, List<LoggedSet>)>>{};

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: FitStore.instance,
        builder: (context, _) {
          final f = FitStore.instance;
          final keys = <String>{
            for (final t in f.templates) for (final e in t.ex) e.key,
            for (final s in f.recent) for (final x in s.sets) x.exerciseKey,
          }.toList();
          return ListView(
            padding: pagePad(context),
            children: [
              // Paket 14: chart title in the tab colour with its symbol.
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(children: [
                  const ChartTitle('Fortschritt je Übung'),
                  const Spacer(),
                  if (keys.isNotEmpty)
                    Text('${keys.length}', style: TextStyle(fontSize: 12, color: O.ink2)),
                ]),
              ),
              const SizedBox(height: 10),
              if (keys.isEmpty)
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: tileDeco(),
                  child: Text('Noch keine Übungen. Leg im Tab „Heute“ eine Einheit an.', style: O.small),
                )
              else
                Container(
                  decoration: tileDeco(),
                  child: Column(children: [
                    for (var i = 0; i < keys.length; i++) ...[
                      if (i > 0) Divider(height: 1, thickness: 1, color: O.line, indent: 14),
                      _row(keys[i]),
                    ],
                  ]),
                ),
            ],
          );
        },
      );

  Future<void> _toggle(String k) async {
    if (_open.remove(k)) {
      setState(() {});
      return;
    }
    _open.add(k);
    setState(() {});
    final h = await FitStore.instance.historyOf(k);
    if (mounted) setState(() => _hist[k] = h);
  }

  Widget _row(String k) {
    final open = _open.contains(k);
    final h = _hist[k];
    // Bodyweight lift: progress in reps; else the heaviest set's kg.
    final bw = h != null && h.isNotEmpty && h.every((x) => x.$2.every((s) => s.loadKg == null));
    double metric(List<LoggedSet> ss) => bw
        ? ss.map((s) => s.reps.toDouble()).reduce(math.max)
        : ss.map((s) => s.loadKg ?? 0).reduce(math.max);
    final vals = h == null ? const <double>[] : [for (final x in h) metric(x.$2)];
    String fm(double v) => bw ? '${v.round()} Wdh.' : '${de(v, v % 1 == 0 ? 0 : 1)} kg';
    String sub;
    if (h == null) {
      sub = open ? 'lädt …' : 'antippen für den Verlauf';
    } else if (h.isEmpty) {
      sub = 'noch keine Daten';
    } else {
      final all = [for (final x in h) ...x.$2];
      final best = all.reduce((a, b) => (b.loadKg ?? -1) > (a.loadKg ?? -1) ||
              ((b.loadKg ?? -1) == (a.loadKg ?? -1) && b.reps > a.reps)
          ? b
          : a);
      sub = bw ? 'Beste Serie ${vals.reduce(math.max).round()} Wdh.' : 'Bestes Gewicht ${fmtSet(best)}';
    }
    final diff = vals.length > 1 ? vals.last - vals.first : null;
    return Column(children: [
      Press(
        onTap: () => _toggle(k),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(exName(k), style: O.body.copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(sub, style: O.small),
              ]),
            ),
            if (diff != null)
              Text('${diff >= 0 ? '+' : '−'}${fm(diff.abs())}',
                  style: TextStyle(fontSize: 12, color: diff > 0 ? O.fitness : O.ink3)),
            const SizedBox(width: 6),
            Icon(open ? Icons.expand_less : Icons.expand_more, size: 18, color: O.ink3),
          ]),
        ),
      ),
      if (open && h != null && h.isNotEmpty) _detail(h, vals, bw, fm),
      if (open && h != null && h.isEmpty)
        Padding(
          padding: EdgeInsets.fromLTRB(14, 0, 14, 14),
          child: Align(
              alignment: Alignment.centerLeft,
              child: Text('Noch keine Sätze – trag beim nächsten Training welche ein.', style: O.small)),
        ),
    ]);
  }

  Widget _detail(List<(DateTime, List<LoggedSet>)> h, List<double> vals, bool bw, String Function(double) fm) {
    final shown = h.length > 12 ? h.sublist(h.length - 12) : h;
    final v = vals.length > 12 ? vals.sublist(vals.length - 12) : vals;
    final hi = v.reduce(math.max);
    final lo = bw ? 0.0 : math.max(0.0, v.reduce(math.min) - 5);
    // Record = higher than everything before it (over the whole history).
    final rec = <bool>[];
    var best = double.negativeInfinity;
    for (var i = 0; i < vals.length; i++) {
      rec.add(i > 0 && vals[i] > best);
      best = math.max(best, vals[i]);
    }
    final recShown = rec.length > 12 ? rec.sublist(rec.length - 12) : rec;
    // F16: always 8+ slots, newest on the right, so one or two trainings
    // give narrow bars instead of bars across the whole card.
    final pad = math.max(0, 8 - v.length);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('${bw ? 'beste Serie in Wdh.' : 'schwerster Satz in kg'}'
            '${h.length > 1 ? ' · seit ${h.first.$1.day}.${h.first.$1.month}.' : ''}', style: O.small),
        const SizedBox(height: 10),
        // Paket 12: a soft curve instead of bars; the value of each training
        // above its point, records as points in the Fitness colour.
        Row(children: [
          for (var i = 0; i < pad; i++) const Expanded(child: SizedBox()),
          for (var i = 0; i < v.length; i++)
            Expanded(
              child: Text(bw ? '${v[i].round()}' : de(v[i], v[i] % 1 == 0 ? 0 : 1),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.visible,
                  style: TextStyle(
                      fontSize: 11,
                      color: recShown[i] ? O.fitness : O.ink3,
                      fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
            ),
        ]),
        const SizedBox(height: 4),
        SizedBox(
          height: 78,
          child: CustomPaint(
            size: Size.infinite,
            painter: CurvePainter(
              values: [for (var i = 0; i < pad; i++) null, ...v],
              lo: lo,
              hi: hi == lo ? lo + 1 : hi,
              accent: O.fitness,
              avg: v.reduce((a, b) => a + b) / v.length,
              dotColors: [
                for (var i = 0; i < pad; i++) null,
                for (var i = 0; i < v.length; i++) recShown[i] ? O.fitness : null,
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        Row(children: [
          for (var i = 0; i < pad; i++) const Expanded(child: SizedBox()),
          for (final x in shown)
            Expanded(
                child: Text('${x.$1.day}.${x.$1.month}.',
                    textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: O.ink3))),
        ]),
        const SizedBox(height: 10),
        for (final x in h.reversed.take(3))
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 74, child: Text(wdDm(x.$1), style: O.small)),
              Expanded(
                  child: Text(
                      x.$2.map((s) => bw ? '${s.reps} Wdh.' : '${de(s.loadKg ?? 0, (s.loadKg ?? 0) % 1 == 0 ? 0 : 1)}×${s.reps}').join(' · '),
                      style: TextStyle(fontSize: 12, color: O.ink2))),
            ]),
          ),
        if (rec.contains(true))
          Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Orange = neuer Rekord', style: TextStyle(fontSize: 11, color: O.fitness)),
          ),
      ]),
    );
  }
}
