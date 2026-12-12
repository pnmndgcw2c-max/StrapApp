// Fokus: learn/work sessions with pause tracking and a pause reminder that
// buzzes the band. The running session is persisted on every change so an
// iOS kill/relaunch resumes it; all times are wall-clock timestamps, never
// tick counts. Finished sessions go to a local log (Notion sync: Etappe 2b).
//
// Average HR of a session is read afterwards from the band's own 1 Hz data
// (LocalDb.hrSamplesInRange) once it has synced — until then "wartet auf Band".

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/db.dart' show LocalDb;
import '../state/app_state.dart';
import '../state/prefs.dart';
import 'opgg_charts.dart';
import 'opgg_style.dart';
import 'opgg_mirror.dart' show bareId;
import 'opgg_sync.dart' show NotionStore;
import 'opgg_toast.dart';

// ── model ────────────────────────────────────────────────────────────────────

enum FPhase { idle, running, paused }

class FocusSession {
  final String id;
  final String type; // 'learn' | 'work'
  final String? title;
  final String? taskId;
  final int start, end; // epoch ms
  final int studiedMs, breakMs, breaks;
  final int? progress; // % reported for a linked task
  const FocusSession({
    required this.id,
    required this.type,
    this.title,
    this.taskId,
    required this.start,
    required this.end,
    required this.studiedMs,
    required this.breakMs,
    required this.breaks,
    this.progress,
  });

  Map<String, Object?> toJson() => {
        'id': id,
        'type': type,
        'title': title,
        'taskId': taskId,
        'start': start,
        'end': end,
        'studiedMs': studiedMs,
        'breakMs': breakMs,
        'breaks': breaks,
        'progress': progress,
      };

  static FocusSession? fromJson(Object? j) {
    if (j is! Map) return null;
    int i(String k) => (j[k] as num?)?.toInt() ?? 0;
    return FocusSession(
      id: j['id']?.toString() ?? '${i('start')}',
      type: j['type'] == 'work' ? 'work' : 'learn',
      title: j['title'] as String?,
      taskId: j['taskId'] as String?,
      start: i('start'),
      end: i('end'),
      studiedMs: i('studiedMs'),
      breakMs: i('breakMs'),
      breaks: i('breaks'),
      progress: (j['progress'] as num?)?.toInt(),
    );
  }

  String get label => title ?? 'Fokus';
}

/// Process-wide focus state (one running session at most).
class FocusStore extends ChangeNotifier {
  FocusStore._() {
    _load();
  }
  static final FocusStore instance = FocusStore._();

  static const _kRun = 'opgg_focus_run';
  static const _kLog = 'opgg_focus_log';
  static const _kType = 'opgg_focus_type';
  static const _kRemind = 'opgg_focus_remind'; // -1 auto, 0 off, else minutes
  static const _kWiped = 'opgg_p9_focus_wiped';

  FPhase phase = FPhase.idle;
  String type = 'learn';
  int startedAt = 0, lastResume = 0, studyMs = 0, breakMs = 0, breaks = 0;
  int? pauseStart;
  String? taskId, taskTitle;
  int remind = -1;
  int _buzzedBlock = 0; // reminder blocks already buzzed since lastResume

  /// Paket 9: only sessions that are not in Notion yet ("wartet auf Sync").
  /// Everything else comes from the Notion table "Sessions" ([all]).
  List<FocusSession> log = [];

  /// Every session: Notion's "Sessions" (mirror) plus the ones still waiting.
  List<FocusSession> get all {
    final n = NotionStore.instance;
    final key = '${n.mirrorStamp}:${log.length}:${n.configured}';
    if (key == _allKey) return _all;
    final out = <FocusSession>[];
    if (n.configured) {
      for (final r in n.mSessions.rows) {
        final a = r.start('Zeit');
        if (a == null) continue;
        final b = r.end('Zeit') ?? a;
        final min = r.n('Dauer (min)') ?? b.difference(a).inMinutes;
        final p = r.n('Fortschritt');
        final hr = r.n('Ø Puls');
        if (hr != null) _hr[r.id] = hr.round();
        out.add(FocusSession(
          id: r.id,
          type: 'learn',
          title: r.s('Name'),
          taskId: r.rel('Aufgabe').firstOrNull,
          start: a.millisecondsSinceEpoch,
          end: b.millisecondsSinceEpoch,
          studiedMs: (min * 60000).round(),
          breakMs: ((r.n('Pausen (min)') ?? 0) * 60000).round(),
          breaks: 0,
          progress: p == null ? null : (p * 100).round(),
        ));
      }
    }
    final seen = {for (final x in out) bareId(x.id)};
    _all = [...out, for (final x in log) if (!seen.contains(bareId(x.id))) x]
      ..sort((x, y) => x.start.compareTo(y.start));
    _allKey = key;
    return _all;
  }

  List<FocusSession> _all = const [];
  String _allKey = '';

  /// The queued session reached Notion: it now comes from the mirror.
  void uploaded(String id) {
    log = [for (final x in log) if (x.id != id) x];
    _saveLog();
    notifyListeners();
  }

  /// Set by the shell: buzzes the band (best-effort, never throws).
  Future<void> Function()? buzz;
  Timer? _watch;

  void _load() {
    type = Prefs.getString(_kType, 'learn') == 'work' ? 'work' : 'learn';
    remind = Prefs.getInt(_kRemind, -1);
    // Paket 9 (Jonas): the old local list is deleted, not copied to Notion.
    if (!Prefs.getBool(_kWiped, false)) {
      Prefs.setString(_kLog, '[]');
      Prefs.setBool(_kWiped, true);
    }
    try {
      final raw = jsonDecode(Prefs.getString(_kLog, '[]'));
      log = [
        if (raw is List)
          for (final e in raw)
            if (FocusSession.fromJson(e) case final s?) s,
      ];
    } catch (_) {
      log = [];
    }
    try {
      final r = Prefs.getString(_kRun, '');
      if (r.isNotEmpty) _applyRun(jsonDecode(r) as Map);
    } catch (_) {
      phase = FPhase.idle;
    }
    try {
      final h = jsonDecode(Prefs.getString(_kHr, '{}'));
      if (h is Map) _hr.addAll({for (final e in h.entries) '${e.key}': (e.value as num).toInt()});
    } catch (_) {}
    _arm();
  }

  void _applyRun(Map j) {
    phase = j['phase'] == 'paused' ? FPhase.paused : FPhase.running;
    type = j['type'] == 'work' ? 'work' : 'learn';
    startedAt = (j['startedAt'] as num).toInt();
    lastResume = (j['lastResume'] as num).toInt();
    studyMs = (j['studyMs'] as num).toInt();
    breakMs = (j['breakMs'] as num).toInt();
    breaks = (j['breaks'] as num).toInt();
    pauseStart = (j['pauseStart'] as num?)?.toInt();
    taskId = j['taskId'] as String?;
    taskTitle = j['taskTitle'] as String?;
    _buzzedBlock = (j['buzzed'] as num?)?.toInt() ?? 0;
  }

  Map<String, Object?> _runJson() => {
        'phase': phase.name,
        'type': type,
        'startedAt': startedAt,
        'lastResume': lastResume,
        'studyMs': studyMs,
        'breakMs': breakMs,
        'breaks': breaks,
        'pauseStart': pauseStart,
        'taskId': taskId,
        'taskTitle': taskTitle,
        'buzzed': _buzzedBlock,
      };

  /// The running session as it is now — what "Rückgängig" brings back.
  Map<String, Object?>? snapshotRun() => phase == FPhase.idle ? null : _runJson();

  /// Undo of [finish]: the session runs on (or stays paused) and its log
  /// entry is removed again.
  void restore(Map<String, Object?>? run, String? loggedId) {
    if (loggedId != null) {
      log = [for (final x in log) if (x.id != loggedId) x];
      _saveLog();
    }
    if (run != null) _applyRun(run);
    _saveRun();
    _arm();
    notifyListeners();
  }

  // ── average HR of a session, from the band's synced 1 Hz data ──
  static const _kHr = 'opgg_focus_hr';
  final _hr = <String, int>{};

  /// Null until the band has synced at least a minute of the session.
  Future<int?> avgHr(FocusSession s) async {
    final c = _hr[s.id];
    if (c != null) return c;
    try {
      final rows = await LocalDb.hrSamplesInRange(s.start ~/ 1000, s.end ~/ 1000);
      if (rows.length < 60) return null;
      final sum = rows.fold<num>(0, (a, r) => a + ((r['hr'] as num?) ?? 0));
      final v = (sum / rows.length).round();
      _hr[s.id] = v;
      Prefs.setString(_kHr, jsonEncode(_hr));
      return v;
    } catch (_) {
      return null;
    }
  }

  void _saveRun() {
    Prefs.setString(_kRun, phase == FPhase.idle ? '' : jsonEncode(_runJson()));
  }

  void _saveLog() {
    Prefs.setString(_kLog, jsonEncode([for (final s in log) s.toJson()]));
  }

  int get _now => DateTime.now().millisecondsSinceEpoch;
  int get studied => studyMs + (phase == FPhase.running ? _now - lastResume : 0);
  int get curBreak => phase == FPhase.paused && pauseStart != null ? _now - pauseStart! : 0;
  int get sinceResume => phase == FPhase.running ? _now - lastResume : 0;

  /// Starts a session linked to a Notion task. False when one is running.
  bool startTask(String id, String title) {
    if (phase != FPhase.idle) return false;
    taskId = id;
    taskTitle = title;
    primary();
    return true;
  }

  /// Name a free (not task-linked) session; empty clears it.
  void setTitle(String t) {
    if (taskId != null) return;
    final v = t.trim();
    taskTitle = v.isEmpty ? null : v;
    _saveRun();
    notifyListeners();
  }

  void setType(String t) {
    if (phase != FPhase.idle) return; // a running session keeps its type
    type = t;
    Prefs.setString(_kType, t);
    notifyListeners();
  }

  void setRemind(int v) {
    remind = v;
    Prefs.setInt(_kRemind, v);
    // Blocks already past under the new interval count as handled — changing
    // the setting must not fire a burst of buzzes.
    final m = remindMin(energy);
    _buzzedBlock = m <= 0 ? 0 : sinceResume ~/ (m * 60000);
    _saveRun();
    notifyListeners();
  }

  /// Reminder interval in minutes (0 = off). Auto follows today's energy;
  /// without an energy value it uses the classic 50 min.
  int remindMin(double? energy) {
    if (remind >= 0) return remind;
    return autoBlock(energy);
  }

  static int autoBlock(double? energy) => energy == null
      ? 45
      : energy >= 70
          ? 60
          : energy >= 45
              ? 45
              : 30;

  double? energy; // set by the screen from today's triangle

  void primary() {
    final t = _now;
    switch (phase) {
      case FPhase.idle:
        phase = FPhase.running;
        startedAt = t;
        lastResume = t;
        studyMs = 0;
        breakMs = 0;
        breaks = 0;
        pauseStart = null;
        _buzzedBlock = 0;
      case FPhase.running:
        phase = FPhase.paused;
        studyMs += t - lastResume;
        pauseStart = t;
        breaks++;
      case FPhase.paused:
        phase = FPhase.running;
        breakMs += t - (pauseStart ?? t);
        pauseStart = null;
        lastResume = t;
        _buzzedBlock = 0;
    }
    _saveRun();
    _arm();
    notifyListeners();
  }

  /// Ends the session and logs it. Returns the logged session.
  FocusSession? finish({int? progress}) {
    if (phase == FPhase.idle) return null;
    final t = _now;
    final s = FocusSession(
      id: '$startedAt',
      type: type,
      title: taskTitle,
      taskId: taskId,
      start: startedAt,
      end: t,
      studiedMs: studied,
      breakMs: breakMs + curBreak,
      breaks: breaks,
      progress: progress,
    );
    // Under a minute is a mis-tap, not a session.
    if (s.studiedMs >= 60000) {
      log = [...log, s];
      _saveLog();
    }
    phase = FPhase.idle;
    taskId = null;
    taskTitle = null;
    pauseStart = null;
    _saveRun();
    _arm();
    notifyListeners();
    return s;
  }

  // ── pause reminder ──
  // A light watchdog while running: buzz the band once per reminder block.
  // It runs as long as iOS keeps the app alive (the band link usually does);
  // when the app was suspended the buzz comes on the next wake-up.
  void _arm() {
    _watch?.cancel();
    _watch = null;
    if (phase != FPhase.running) return;
    _watch = Timer.periodic(const Duration(seconds: 15), (_) => check());
    check();
  }

  /// Block number now due (0 = none yet).
  int get dueBlock {
    final m = remindMin(energy);
    if (m <= 0 || phase != FPhase.running) return 0;
    return sinceResume ~/ (m * 60000);
  }

  bool get reminderDue => dueBlock > 0 && !_dismissed.contains('$lastResume:$dueBlock');
  final _dismissed = <String>{};

  void dismissReminder() {
    _dismissed.add('$lastResume:$dueBlock');
    notifyListeners();
  }

  void check() {
    final b = dueBlock;
    if (b > _buzzedBlock) {
      _buzzedBlock = b;
      _saveRun();
      unawaited(buzz?.call());
      Buzz.alert();
      notifyListeners();
    }
  }

  // ── stats ──
  List<FocusSession> onDay(DateTime day) => [
        for (final s in all)
          if (_sameDay(DateTime.fromMillisecondsSinceEpoch(s.start), day)) s,
      ];

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;
}

String _clock(int ms) {
  final s = ms ~/ 1000;
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  return h > 0 ? '$h:${pad2(m)}:${pad2(sec)}' : '${pad2(m)}:${pad2(sec)}';
}

String _dur(int ms) => hMin(ms / 60000);

// ── Heute ────────────────────────────────────────────────────────────────────

class FocusToday extends StatefulWidget {
  final double? energy;
  const FocusToday({super.key, this.energy});
  @override
  State<FocusToday> createState() => _FocusTodayState();
}

class _FocusTodayState extends State<FocusToday> {
  final f = FocusStore.instance;
  Timer? _tick;
  AppState? _app;
  bool _menu = false;

  @override
  void initState() {
    super.initState();
    _app = context.read<AppState>();
    _app!.retainLiveHrView();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && f.phase != FPhase.idle) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _app?.releaseLiveHrView();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    return ListenableBuilder(
      listenable: f,
      builder: (context, _) {
        f.energy = widget.energy;
        final rm = f.remindMin(widget.energy);
        final since = f.sinceResume;
        final left = rm > 0 ? rm * 60000 - since : null;
        final rState = rm == 0 || f.phase != FPhase.running
            ? 'idle'
            : left! <= 0
                ? 'due'
                : left <= 5 * 60000
                    ? 'soon'
                    : 'ok';
        final rColor = switch (rState) {
          'ok' => O.green,
          'soon' => O.orange,
          'due' => O.red,
          _ => O.grey,
        };
        final rLabel = rm == 0
            ? 'Erinnerung aus'
            : rState == 'due'
                ? 'Pause fällig'
                : rState == 'idle'
                    ? 'Pause nach $rm min'
                    : 'Pause in ${(left! / 60000).ceil()} min';
        final sub = switch (f.phase) {
          FPhase.running => rm == 0
              ? 'Ohne Pausen-Erinnerung'
              : left! <= 0
                  ? 'Zeit für eine Pause · ${_dur(since)} am Stück'
                  : 'Pause in ${_dur(left)}',
          FPhase.paused => 'Pause seit ${_dur(f.curBreak)}',
          FPhase.idle => widget.energy == null
              ? 'Pausen-Erinnerung nach ${FocusStore.autoBlock(null)} min'
              : 'Empfohlen heute: ${FocusStore.autoBlock(widget.energy)}-min-Blöcke '
                  '(Energie ${widget.energy!.round()})',
        };
        final hr = f.phase != FPhase.idle && app.isConnected ? app.liveHr : null;
        final today = f.onDay(DateTime.now()).reversed.toList();
        final todayMs =
            today.fold<int>(0, (a, s) => a + s.studiedMs) + (f.phase == FPhase.idle ? 0 : f.studied);

        return Stack(children: [
          ListView(
            padding: pagePad(context),
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                decoration: wellDeco(),
                child: Column(children: [
                  Row(children: [
                    Dot(switch (f.phase) {
                      FPhase.running => O.green,
                      FPhase.paused => O.orange,
                      FPhase.idle => O.grey,
                    }),
                    const SizedBox(width: 7),
                    Text(
                        switch (f.phase) {
                          FPhase.running => 'Fokus',
                          FPhase.paused => 'Pause',
                          FPhase.idle => 'Bereit',
                        },
                        style: O.body),
                    const Spacer(),
                    GestureDetector(
                      onTap: () => setState(() => _menu = !_menu),
                      child: Container(
                        height: 30,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                            color: O.pill, borderRadius: BorderRadius.circular(999)),
                        child: Row(children: [
                          Dot(rColor, size: 6),
                          const SizedBox(width: 6),
                          Text(rLabel,
                              style: TextStyle(
                                  fontSize: 12, color: O.ink2, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
                          const SizedBox(width: 4),
                          Icon(_menu ? Icons.expand_less : Icons.expand_more,
                              size: 14, color: O.ink3),
                        ]),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 10),
                  GestureDetector(
                    onTap: f.taskId != null ? null : () => _rename(context),
                    child: Text(
                        f.taskTitle ?? 'Titel hinzufügen',
                        style: f.taskTitle == null
                            ? O.small
                            : O.body.copyWith(color: O.ink2)),
                  ),
                  const SizedBox(height: 18),
                  Text(_clock(f.studied),
                      style: TextStyle(
                          fontSize: 64, letterSpacing: -1.3,
                          fontWeight: FontWeight.w200,
                          height: 1,
                          fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback,
                          color: switch (f.phase) {
                            FPhase.running => O.ink,
                            FPhase.paused => O.muted,
                            FPhase.idle => O.dim,
                          })),
                  const SizedBox(height: 8),
                  Text(sub, style: O.small, textAlign: TextAlign.center),
                ]),
              ),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                    child: _Mini('Pausen',
                        '${f.breaks} · ${_dur(f.breakMs + f.curBreak)}')),
                const SizedBox(width: 8),
                Expanded(
                    child: _Mini('Puls jetzt', hr == null ? '—' : '$hr bpm',
                        dot: hr == null ? O.grey : O.green)),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  flex: 3,
                  child: OButton(
                    switch (f.phase) {
                      FPhase.idle => 'Start',
                      FPhase.running => 'Pause',
                      FPhase.paused => 'Weiter',
                    },
                    onTap: () {
                      Buzz.done();
                      f.primary();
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
                      onTap: f.phase == FPhase.idle ? null : () => _finish(context)),
                ),
              ]),
              const SizedBox(height: 24),
              SectionHead('Heute', hint: '${_dur(todayMs)} fokussiert'),
              const SizedBox(height: 10),
              if (today.isEmpty)
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: tileDeco(),
                  child: Text('Noch keine Session heute.', style: O.small),
                )
              else
                Container(
                  decoration: tileDeco(),
                  child: Column(children: [
                    for (var i = 0; i < today.length; i++) ...[
                      if (i > 0) Divider(height: 1, thickness: 1, color: O.line, indent: 14),
                      _SessionRow(today[i]),
                    ],
                  ]),
                ),
            ],
          ),
          if (_menu) ...[
            Positioned.fill(
                child: GestureDetector(
                    onTap: () => setState(() => _menu = false),
                    child: Container(color: Colors.transparent))),
            Positioned(
              top: pageTop(context) + 62,
              right: 28,
              width: 230,
              child: Material(
                color: O.pill,
                elevation: 12,
                borderRadius: BorderRadius.circular(14),
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: EdgeInsets.fromLTRB(10, 6, 10, 4),
                          child: Text('PAUSE ERINNERN NACH', style: O.label),
                        ),
                        for (final o in [
                          (-1, 'Automatisch',
                              '${FocusStore.autoBlock(widget.energy)} min · ${widget.energy == null ? 'Standard' : 'nach Energie'}'),
                          (15, '15 min', 'sehr kurz'),
                          (30, '30 min', 'kurze Blöcke'),
                          (45, '45 min', 'mittel'),
                          (60, '60 min', 'lange Blöcke'),
                          (0, 'Aus', 'keine Erinnerung'),
                        ])
                          Press(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () {
                              f.setRemind(o.$1);
                              setState(() => _menu = false);
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              child: Row(children: [
                                Expanded(
                                  child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(o.$2, style: O.body),
                                        Text(o.$3, style: O.small),
                                      ]),
                                ),
                                if (f.remind == o.$1)
                                  Icon(Icons.check, size: 16, color: O.ink),
                              ]),
                            ),
                          ),
                      ]),
                ),
              ),
            ),
          ],
        ]);
      },
    );
  }

  Future<void> _rename(BuildContext context) async {
    final c = TextEditingController(text: f.taskTitle ?? '');
    final t = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: O.tile,
        title: Text('Woran arbeitest du?', style: TextStyle(fontSize: 17, color: O.ink)),
        content: TextField(
          controller: c,
          autofocus: true,
          style: TextStyle(color: O.ink),
          cursorColor: O.ink,
          decoration: InputDecoration(
              hintText: 'z. B. Entwerfen I', hintStyle: TextStyle(color: O.ink3)),
          onSubmitted: (v) => Navigator.of(d).pop(v),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(d).pop(),
              child: Text('Abbrechen', style: TextStyle(color: O.ink3))),
          TextButton(
              onPressed: () => Navigator.of(d).pop(c.text),
              child: Text('OK', style: TextStyle(color: O.ink))),
        ],
      ),
    );
    c.dispose();
    if (t != null) f.setTitle(t);
  }

  Future<void> _finish(BuildContext context) => finishFocus(context);
}

/// Ends the running session (from Fokus or the Aufgaben card): a linked task
/// asks for its progress, then the session is logged with a Rückgängig toast.
Future<void> finishFocus(BuildContext context) async {
    final f = FocusStore.instance;
    if (f.phase == FPhase.idle) return;
    Buzz.done();
    final n = NotionStore.instance;
    final task = f.taskId == null ? null : n.tasks.where((t) => t.id == f.taskId).firstOrNull;
    // A linked task asks for its progress first.
    int? progress;
    if (f.taskId != null) {
      progress = await showFinishSheet(context,
          title: f.taskTitle ?? 'Aufgabe',
          sessionMs: f.studied,
          totalMin: (task?.focusMin ?? 0) + f.studied ~/ 60000,
          before: task?.progress);
      if (progress == null) return; // "Weiterarbeiten"
    }
    final run = f.snapshotRun();
    final lists = n.snapshot();
    final s = f.finish(progress: progress);
    if (s == null) return;
    final to = n.configured ? ' · an Notion' : '';
    String done(int p) => p >= 100 ? 'Aufgabe abgeschlossen$to' : 'Stand $p %$to';
    if (s.studiedMs >= 60000) {
      final uid = n.enqueueSession(s);
      OToast.instance.show(progress == null ? 'Session gespeichert$to' : done(progress),
          undo: () {
        n.undo(uid, lists);
        f.restore(run, s.id);
      });
      return;
    }
    // Under a minute: no session — but a changed progress still counts.
    final uid = s.taskId == null || progress == null ? null : n.setProgress(s.taskId!, progress);
    if (uid != null) {
      OToast.instance.show(done(progress!), undo: () {
        n.undo(uid, lists);
        f.restore(run, null);
      });
    } else {
      OToast.instance.show('Unter 1 Minute – nicht gespeichert');
    }
}

/// Session end (mockup): progress slider in 5 % steps, quick chips, the
/// previous state; "Weiterarbeiten" returns null.
Future<int?> showFinishSheet(BuildContext context,
        {required String title, required int sessionMs, required int totalMin, int? before}) =>
    showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: O.tile,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      // Paket 14: the sheet keeps the tab colour (slider, buttons).
      builder: (c) => TabAccent(
          color: TabAccent.of(context),
          tab: TabAccent.tabOf(context),
          child: _FinishSheet(
              title: title, sessionMs: sessionMs, totalMin: totalMin, before: before)),
    );

class _FinishSheet extends StatefulWidget {
  final String title;
  final int sessionMs, totalMin;
  final int? before;
  const _FinishSheet(
      {required this.title, required this.sessionMs, required this.totalMin, this.before});
  @override
  State<_FinishSheet> createState() => _FinishSheetState();
}

class _FinishSheetState extends State<_FinishSheet> {
  late int _p = ((widget.before ?? 0) + 25).clamp(0, 100);

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Center(
              child: Container(
                  width: 36,
                  height: 4,
                  decoration:
                      BoxDecoration(color: O.raised, borderRadius: BorderRadius.circular(2))),
            ),
            const SizedBox(height: 14),
            Text('SESSION BEENDEN', style: O.label),
            const SizedBox(height: 4),
            Text('Wie weit bist du?',
                style: TextStyle(fontSize: 20, letterSpacing: -0.3, fontWeight: FontWeight.w600, color: O.ink)),
            const SizedBox(height: 2),
            Text(widget.title, style: O.small),
            const SizedBox(height: 16),
            Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text.rich(TextSpan(children: [
                TextSpan(
                    text: '$_p',
                    style: TextStyle(
                        fontSize: 56, letterSpacing: -1.1,
                        fontWeight: FontWeight.w300,
                        height: 1,
                        color: O.ink,
                        fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
                TextSpan(text: ' %', style: TextStyle(fontSize: 20, letterSpacing: -0.3, color: O.ink3)),
              ])),
              const Spacer(),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text('Session ${_dur(widget.sessionMs)} · gesamt ${hMin(widget.totalMin)}',
                    style: O.small),
                Text(widget.before == null || widget.before == 0
                    ? 'noch kein Stand'
                    : 'vorher ${widget.before} %', style: O.small),
              ]),
            ]),
            const SizedBox(height: 6),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                // Paket 14: tab colour instead of white
                activeTrackColor: O.tone(TabAccent.of(context)),
                inactiveTrackColor: O.raised,
                thumbColor: O.tone(TabAccent.of(context)),
                overlayColor: O.tone(TabAccent.of(context)).withValues(alpha: .12),
                trackHeight: 4,
              ),
              child: Slider(
                value: _p.toDouble(),
                min: 0,
                max: 100,
                divisions: 20,
                onChanged: (v) {
                  if (v.round() != _p) Buzz.pick();
                  setState(() => _p = v.round());
                },
              ),
            ),
            Row(children: [
              for (final v in const [25, 50, 75, 100]) ...[
                if (v != 25) const SizedBox(width: 8),
                Expanded(
                  child: GestureDetector(
                    onTap: () => setState(() => _p = v),
                    child: Container(
                      height: 36,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _p == v ? O.sel : O.pill,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(v == 100 ? 'Fertig' : '$v %',
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: _p == v ? O.ink : O.ink2)),
                    ),
                  ),
                ),
              ],
            ]),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(
                  child: OButton('Weiterarbeiten',
                      primary: false, height: 52, onTap: () => Navigator.of(context).pop())),
              const SizedBox(width: 8),
              Expanded(
                  child: OButton(_p >= 100 ? 'Aufgabe abschließen' : 'Stand speichern',
                      height: 52, onTap: () => Navigator.of(context).pop(_p))),
            ]),
          ]),
        ),
      );
}

/// Global pause banner (shown by the shell in every tab).
class PauseNudge extends StatelessWidget {
  final String text;
  final VoidCallback onPause, onDismiss;
  const PauseNudge({super.key, required this.text, required this.onPause, required this.onDismiss});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        // Paket 14: solid grey card instead of a white one; "Pause" tinted
        // in the Fokus colour.
        decoration: BoxDecoration(
          color: O.gray5,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [BoxShadow(color: O.shadow, blurRadius: 20, offset: const Offset(0, 6))],
        ),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Zeit für eine Pause',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: O.ink)),
              Text('$text · das Band hat vibriert',
                  style: TextStyle(fontSize: 12, color: O.ink3)),
            ]),
          ),
          TextButton(
            onPressed: onPause,
            style: TextButton.styleFrom(
                backgroundColor: O.blue.withValues(alpha: .2),
                foregroundColor: O.blue,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
            child: const Text('Pause'),
          ),
          IconButton(
              tooltip: 'Erinnerung ausblenden', // Paket 29c
              onPressed: onDismiss,
              icon: Icon(Icons.close, size: 16, color: O.ink3)),
        ]),
      );
}

class _Mini extends StatelessWidget {
  final String label, value;
  final Color? dot;
  const _Mini(this.label, this.value, {this.dot});
  @override
  Widget build(BuildContext context) => Container(
        height: 46,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: tileDeco(r: 14),
        child: Row(children: [
          if (dot != null) ...[Dot(dot!, size: 6), const SizedBox(width: 6)],
          Text(label, style: O.small),
          const Spacer(),
          Text(value,
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w600, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
        ]),
      );
}

/// One logged session; its average HR comes from the band's synced 1 Hz data.
class _SessionRow extends StatelessWidget {
  final FocusSession s;
  const _SessionRow(this.s);

  Future<void> _open() async {
    final n = NotionStore.instance;
    final url = n.sessionUrl(s.id);
    if (url != null) {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } else {
      OToast.instance.show(n.configured
          ? 'Noch nicht in Notion – kommt mit dem nächsten Sync'
          : 'Notion ist nicht verbunden');
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = DateTime.fromMillisecondsSinceEpoch(s.start);
    final b = DateTime.fromMillisecondsSinceEpoch(s.end);
    return Press(
      onTap: _open,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.label, style: O.body),
              const SizedBox(height: 2),
              Text(
                  '${hhmm(a)} – ${hhmm(b)}'
                  '${s.progress == null ? '' : ' · ${s.progress} %'}',
                  style: O.small),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(_dur(s.studiedMs),
                style: TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w600, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
            const SizedBox(height: 2),
            if (NotionStore.instance.sessionPending(s.id))
              Text('wartet auf Sync', style: O.small)
            else
              FutureBuilder<int?>(
                future: FocusStore.instance.avgHr(s),
                builder: (c, snap) => Text(snap.data == null ? 'Ø —' : 'Ø ${snap.data} bpm', style: O.small),
              ),
          ]),
        ]),
      ),
    );
  }
}

// ── Woche / Monat ─────────────────────────────────────────────────────────────

class FocusPeriod extends StatelessWidget {
  final int n;
  const FocusPeriod({super.key, required this.n});

  @override
  Widget build(BuildContext context) {
    final f = FocusStore.instance;
    return ListenableBuilder(
      listenable: f,
      builder: (context, _) {
        final days = lastDays(periodDataDays(n));
        final perDay = [for (final d in days) f.onDay(d)];
        final sessions = [for (final l in perDay) ...l];
        return FutureBuilder<Map<String, int?>>(
          // Average HR per session from the band's 1 Hz data (cached).
          future: () async {
            final m = <String, int?>{};
            for (final s in sessions) {
              m[s.id] = await f.avgHr(s);
            }
            return m;
          }(),
          builder: (context, snap) {
            final hr = snap.data ?? const <String, int?>{};
            final focusH = [
              for (final l in perDay)
                () {
                  final ms = l.fold<int>(0, (a, s) => a + s.studiedMs);
                  return ms == 0 ? null : ms / 3600000;
                }(),
            ];
            // Puls im Fokus: time-weighted average of the sessions with HR.
            final pulse = [
              for (final l in perDay)
                () {
                  var w = 0, sum = 0.0;
                  for (final s in l) {
                    final h = hr[s.id];
                    if (h == null) continue;
                    w += s.studiedMs;
                    sum += h * s.studiedMs;
                  }
                  return w == 0 ? null : sum / w;
                }(),
            ];
            // Pausen pro Stunde: break minutes per focused hour.
            final breaksPerH = [
              for (final l in perDay)
                () {
                  final st = l.fold<int>(0, (a, s) => a + s.studiedMs);
                  final br = l.fold<int>(0, (a, s) => a + s.breakMs);
                  return st < 10 * 60000 ? null : (br / 60000) / (st / 3600000);
                }(),
            ];
            final total = focusH.whereType<double>().fold<double>(0, (a, b) => a + b);
            final calm = _calmest(sessions, hr);
            return ListView(
              padding: pagePad(context),
              children: [
                PeriodHead(n,
                    hint: '${wdDm(days.first)} – ${wdDm(days.last)}'),
                const SizedBox(height: 10),
                Row(children: [
                  Expanded(
                      child: SumTile('Fokuszeit', sessions.isEmpty ? '—' : '${de(total, 1)} h',
                          sessions.isEmpty ? 'noch keine Sessions' : '${sessions.length} Sessions',
                          height: 118)),
                  const SizedBox(width: 8),
                  Expanded(
                      child: SumTile('Ruhigster Fokus', calm ?? '—',
                          calm == null ? 'braucht ein paar Sessions mit Puls' : 'niedrigster Puls',
                          height: 118)),
                ]),
                const SizedBox(height: 12),
                TrendCard(
                    spec: const TrendSpec('focus', 'Fokuszeit', 'h', dec: 1),
                    days: days,
                    values: focusH,
                    emptyNote: 'noch keine Sessions'),
                const SizedBox(height: 12),
                TrendCard(
                    spec: const TrendSpec('focushr', 'Puls im Fokus', 'bpm'),
                    days: days,
                    values: pulse,
                    emptyNote: 'kommt mit dem Band-Sync'),
                const SizedBox(height: 12),
                TrendCard(
                    spec: const TrendSpec('breaks', 'Pausen pro Stunde', 'min'),
                    days: days,
                    values: breaksPerH,
                    emptyNote: 'ab 10 min Fokus am Tag'),
              ],
            );
          },
        );
      },
    );
  }

  /// Two-hour window (by session start) with the lowest time-weighted HR,
  /// e.g. "9–11 Uhr". Needs at least 3 sessions with HR.
  static String? _calmest(List<FocusSession> sessions, Map<String, int?> hr) {
    final w = <int, int>{}, sum = <int, double>{}, count = <int, int>{};
    var withHr = 0;
    for (final s in sessions) {
      final h = hr[s.id];
      if (h == null) continue;
      withHr++;
      final slot = DateTime.fromMillisecondsSinceEpoch(s.start).hour ~/ 2 * 2;
      w[slot] = (w[slot] ?? 0) + s.studiedMs;
      sum[slot] = (sum[slot] ?? 0) + h * s.studiedMs;
      count[slot] = (count[slot] ?? 0) + 1;
    }
    if (withHr < 3) return null;
    int? best;
    double? bestV;
    for (final k in w.keys) {
      final v = sum[k]! / w[k]!;
      if (bestV == null || v < bestV) {
        bestV = v;
        best = k;
      }
    }
    return best == null ? null : '$best–${best + 2} Uhr';
  }
}
