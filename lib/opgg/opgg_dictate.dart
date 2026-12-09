// OPGG dictation (Paket 7c, Paket 10): the mic button at the bottom left
// opens a panel over the bottom buttons. iOS speech recognition (German)
// turns speech into text. With an AI key the AI turns it into a list of
// commands (tasks, training, body values, profile, focus, alarm), checked
// by the app; without key or net fixed rules know three actions (new task,
// a set in the training, weight). Missing values are asked in a small
// pop-up. Nothing is saved before a tap on "Speichern", and no number is
// ever made up: every number the AI returns must appear in the spoken text.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../coach/coach_config.dart';
import '../coach/coach_engine.dart';
import '../state/alarm_schedule.dart' show AlarmScheduleEntry;
import '../state/app_state.dart';
import 'opgg_body.dart';
import 'opgg_fitness.dart';
import 'opgg_focus.dart' show FPhase, FocusStore, finishFocus;
import 'opgg_sleep.dart' show applyAlarm;
import 'opgg_style.dart';
import 'opgg_sync.dart';
import 'opgg_toast.dart';

// ── what a sentence turns into ───────────────────────────────────────────────

sealed class DictIntent {
  const DictIntent();

  /// One line for the confirm view, e.g. "Gewicht 78,4 kg".
  String get label;
}

class TaskIntent extends DictIntent {
  final String name;
  final DateTime? due;
  final String? energy, effort, area;
  const TaskIntent(this.name, {this.due, this.energy, this.effort, this.area});
  @override
  String get label => [
        'Neue Aufgabe „$name“',
        if (due != null) 'fällig ${_dueText(due!)}',
        if (energy != null) 'Energie $energy',
        if (effort != null) 'Aufwand $effort',
        if (area != null) area!,
      ].join(' · ');
}

class SetIntent extends DictIntent {
  final FitEx ex;
  final double? kg; // null = Körpergewicht
  final int reps;
  const SetIntent(this.ex, this.kg, this.reps);
  @override
  String get label => 'Satz ${ex.name} · ${fmtKg(kg)} × $reps';
}

class WeightIntent extends DictIntent {
  final double kg;
  const WeightIntent(this.kg);
  @override
  String get label => 'Gewicht ${de(kg, kg % 1 == 0 ? 0 : 1)} kg';
}

String _dueText(DateTime d) {
  final now = DateTime.now();
  final t = DateTime(now.year, now.month, now.day);
  final diff = DateTime(d.year, d.month, d.day).difference(t).inDays;
  if (diff == 0) return 'heute';
  if (diff == 1) return 'morgen';
  if (diff == 2) return 'übermorgen';
  return '${kWeekdays[d.weekday - 1]} ${d.day}.${d.month}.';
}

const kWeekdays = ['Mo', 'Di', 'Mi', 'Do', 'Fr', 'Sa', 'So'];

// ── rules ────────────────────────────────────────────────────────────────────

/// Lower case, umlauts spelled out, only letters/digits/spaces – for matching.
String _norm(String s) => s
    .toLowerCase()
    .replaceAll('ä', 'ae')
    .replaceAll('ö', 'oe')
    .replaceAll('ü', 'ue')
    .replaceAll('ß', 'ss')
    .replaceAll(RegExp(r'\([^)]*\)'), ' ')
    .replaceAll(RegExp(r'[^a-z0-9,.\s]'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

const _numWords = {
  'null': 0, 'eins': 1, 'zwei': 2, 'drei': 3, 'vier': 4, 'fuenf': 5,
  'sechs': 6, 'sieben': 7, 'acht': 8, 'neun': 9, 'zehn': 10, 'elf': 11, 'zwoelf': 12, 'dreizehn': 13,
  'vierzehn': 14, 'fuenfzehn': 15, 'sechzehn': 16, 'siebzehn': 17, 'achtzehn': 18, 'neunzehn': 19,
  'zwanzig': 20, 'fuenfundzwanzig': 25, 'dreissig': 30,
};

/// Spoken number words → digits, "78 komma 4" → "78,4".
String _digits(String n) {
  var s = n;
  _numWords.forEach((w, v) => s = s.replaceAll(RegExp('\\b$w\\b'), '$v'));
  s = s.replaceAllMapped(RegExp(r'(\d+)\s*(?:komma|punkt)\s*(\d+)'), (m) => '${m[1]},${m[2]}');
  return s;
}

double? _num(String s) => double.tryParse(s.replaceAll(',', '.'));

/// Every number in the text (for the AI check: nothing made up).
Set<double> _numbersIn(String text) => {
      for (final m in RegExp(r'\d+(?:[.,]\d+)?').allMatches(_digits(_norm(text)))) _num(m[0]!)!,
    };

/// Maps [text] to an action with fixed rules, null when nothing fits.
/// [exercises] are the exercises of the running or chosen unit.
DictIntent? parseDictation(String text, List<FitEx> exercises, {DateTime? now}) {
  final s = _digits(_norm(text));
  if (s.isEmpty) return null;
  return _task(text, s, now ?? DateTime.now()) ?? _set(s, exercises) ?? _weight(s);
}

DictIntent? _weight(String s) {
  final unit = RegExp(r'(\d+(?:[.,]\d+)?)\s*(?:kg|kilo(?:gramm)?)\b').firstMatch(s);
  final keyword = RegExp(r'\b(?:gewicht|wiege|wiegt|waage|gewogen)\b').hasMatch(s);
  final only = RegExp(r'^(?:\d+(?:[.,]\d+)?)\s*(?:kg|kilo(?:gramm)?)$').hasMatch(s);
  double? v;
  if (unit != null && (keyword || only)) {
    v = _num(unit[1]!);
  } else if (keyword) {
    final m = RegExp(r'\d+(?:[.,]\d+)?').allMatches(s).toList();
    if (m.length == 1) v = _num(m.first[0]!);
  }
  if (v == null || v < 25 || v > 350) return null;
  return WeightIntent((v * 10).round() / 10);
}

DictIntent? _set(String s, List<FitEx> exercises) {
  FitEx? ex;
  var best = 0;
  for (final e in exercises) {
    final n = _norm(e.name);
    if (n.isEmpty) continue;
    final words = [for (final w in n.split(' ')) if (w.length >= 4) w];
    final hit = s.contains(n) || (words.isNotEmpty && words.every(s.contains));
    if (hit && n.length > best) {
      ex = e;
      best = n.length;
    }
  }
  if (ex == null) return null;
  var rest = s.replaceAll(_norm(ex.name), ' ');
  final bw = RegExp(r'\b(?:koerpergewicht|eigengewicht|ohne gewicht)\b').hasMatch(rest);
  rest = rest.replaceAll(RegExp(r'\b(?:koerpergewicht|eigengewicht|ohne gewicht)\b'), ' ');
  double? kg;
  int? reps;
  final k = RegExp(r'(\d+(?:[.,]\d+)?)\s*(?:kg|kilo(?:gramm)?)\b').firstMatch(rest);
  if (k != null) {
    kg = _num(k[1]!);
    rest = rest.replaceRange(k.start, k.end, ' ');
  }
  final r = RegExp(r'(\d+)\s*(?:wiederholungen|wiederholung|wdh|mal|x|stueck)\b').firstMatch(rest) ??
      RegExp(r'\b(?:x|mal)\s*(\d+)\b').firstMatch(rest);
  if (r != null) {
    reps = int.tryParse(r[1]!);
    rest = rest.replaceRange(r.start, r.end, ' ');
  }
  final left = [for (final m in RegExp(r'\d+(?:[.,]\d+)?').allMatches(rest)) m[0]!];
  // "8 mal 60": the number left over is the weight, if none was said with kg.
  if (kg == null && !bw && left.length == 1 && reps != null) kg = _num(left.first);
  if (reps == null || reps < 1 || reps > 200) return null;
  if (kg != null && (kg <= 0 || kg > 500)) return null;
  return SetIntent(ex, bw ? null : kg, reps);
}

// Word boundaries that know umlauts (RegExp's \b does not).
const _B = r'(?<![A-Za-zÄÖÜäöüß])', _E = r'(?![A-Za-zÄÖÜäöüß])';
RegExp _re(String p) => RegExp(p.replaceAll('<', _B).replaceAll('>', _E), caseSensitive: false);

DictIntent? _task(String raw, String s, DateTime now) {
  final start = RegExp(
          r'^(?:(?:eine )?neue aufgabe|aufgabe|to ?do|erinnere mich(?: daran)?|ich muss|notiere)\b[\s,:]*')
      .firstMatch(s);
  if (start == null) return null;
  // Work on the original words (keeps umlauts and capitals for the title).
  var t = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  t = t.replaceFirst(_re(r'^(?:(?:eine )?neue Aufgabe|Aufgabe|To ?do|Erinnere mich(?: daran)?|Ich muss|Notiere)>[\s,:]*'), '');
  String? energy, effort, area;
  DateTime? due;
  void cut(String p, void Function(RegExpMatch m) take) {
    final m = _re(p).firstMatch(t);
    if (m == null) return;
    take(m);
    t = t.replaceRange(m.start, m.end, ' ');
  }

  const lvl = {'niedrig': 'niedrig', 'niedrige': 'niedrig', 'mittel': 'mittel', 'mittlere': 'mittel',
      'hoch': 'hoch', 'hohe': 'hoch'};
  cut(r'<(?:mit\s+)?Energie(?:level)?\s+(niedrig|mittel|hoch)>', (m) => energy = lvl[m[1]!.toLowerCase()]);
  cut(r'<(?:mit\s+)?(niedrige|mittlere|hohe)[rn]?\s+Energie>', (m) => energy ??= lvl[m[1]!.toLowerCase()]);
  cut(r'<(?:mit\s+)?Aufwand\s+(kurz|mittel|lang)>', (m) => effort = m[1]!.toLowerCase());
  cut(r'<(?:mit\s+)?(kurz|mittler|lang)e[rnm]?\s+Aufwand>',
      (m) => effort ??= {'kurz': 'kurz', 'mittler': 'mittel', 'lang': 'lang'}[m[1]!.toLowerCase()]);
  cut(r'<(?:im\s+)?Bereich\s+(Uni|Universität|Arbeit|Privat)>', (m) => area = _area(m[1]!));
  cut(r'<für\s+(?:die\s+)?(Uni|Universität|Arbeit)>|<(privat)\s*$', (m) => area ??= _area(m[1] ?? m[2]!));
  final today = DateTime(now.year, now.month, now.day);
  cut(r'<(?:fällig\s+|bis\s+)?(übermorgen|morgen|heute)>', (m) {
    final w = m[1]!.toLowerCase();
    due = today.add(Duration(days: w == 'heute' ? 0 : (w == 'morgen' ? 1 : 2)));
  });
  const days = ['montag', 'dienstag', 'mittwoch', 'donnerstag', 'freitag', 'samstag', 'sonntag'];
  cut(r'<(?:fällig\s+)?(?:am\s+|bis\s+)?(Montag|Dienstag|Mittwoch|Donnerstag|Freitag|Samstag|Sonntag)>', (m) {
    final wd = days.indexOf(m[1]!.toLowerCase()) + 1;
    var d = (wd - today.weekday + 7) % 7;
    if (d == 0) d = 7;
    due ??= today.add(Duration(days: d));
  });
  var name = t
      .replaceAll(_re(r'<(?:bitte|und)\s*$'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'^[\s,.:;-]+|[\s,.:;-]+$'), '')
      .trim();
  if (name.isEmpty) return null;
  name = name[0].toUpperCase() + name.substring(1);
  return TaskIntent(name, due: due, energy: energy, effort: effort, area: area);
}

String _area(String w) {
  final l = w.toLowerCase();
  if (l.startsWith('uni')) return 'Uni';
  return l == 'arbeit' ? 'Arbeit' : 'Privat';
}

// ── commands (Paket 10) ──────────────────────────────────────────────────────
//
// With an AI key the sentence goes to the AI first; it answers with a list of
// commands (JSON). Every command is checked here: known kind, the target
// exists (task, unit, exercise, metric), every number was said. What is
// missing or did not check out stays empty ("—") and is asked in a small
// pop-up before anything is saved. Without key or net: the rules above.

enum FKind { text, choice, number, time }

/// One value of a command, as the pop-up asks it.
class DField {
  final String key, label;
  final FKind kind;
  final List<(String, String)> options; // (value, label) for a choice
  final bool required;
  const DField(this.key, this.label, this.kind, {this.options = const [], this.required = true});
}

/// What the app knows right now: names for the AI, choices for the pop-up.
class DictCtx {
  final List<(String, String)> tasks; // open tasks (id, name)
  final List<(String, String)> units; // Einheiten (id, name)
  final Map<String, List<String>> unitEx; // Einheit → its exercises (for the AI)
  final List<FitEx> curEx; // exercises of the running or chosen unit (Satz)
  final String? curUnit;
  final List<String> exercises; // Notion "Übungen"
  final List<(String, String)> metrics; // (id, "Gewicht (kg)")
  final bool training, focus;
  final ({int h, int m, int win, Set<int> days})? alarm;
  final DateTime now;
  const DictCtx({
    this.tasks = const [],
    this.units = const [],
    this.unitEx = const {},
    this.curEx = const [],
    this.curUnit,
    this.exercises = const [],
    this.metrics = const [],
    this.training = false,
    this.focus = false,
    this.alarm,
    required this.now,
  });
}

DictCtx dictCtx(AppState? app) {
  final n = NotionStore.instance, f = FitStore.instance, b = BodyStore.instance;
  final on = [for (final e in app?.alarmSchedule ?? const <AlarmScheduleEntry>[]) if (e.enabled) e];
  final ts = f.templates;
  return DictCtx(
    tasks: [for (final t in n.tasks) (t.id, t.name)],
    units: [for (final t in ts) (t.id, t.name)],
    unitEx: {for (final t in ts) t.name: [for (final e in t.ex) e.name]},
    curEx: f.tpl?.ex ?? const [],
    curUnit: f.tpl?.name,
    exercises: [for (final r in n.mEx.rows) if (r.s('Name') != null) r.s('Name')!],
    metrics: [for (final m in b.metrics) (m.id, '${m.name} (${m.unit})')],
    training: f.workoutId != null,
    focus: FocusStore.instance.phase != FPhase.idle,
    alarm: on.isEmpty
        ? null
        : (h: on.first.hour, m: on.first.minute, win: on.first.smartWindowMinutes, days: {for (final e in on) e.weekday}),
    now: DateTime.now(),
  );
}

const kCmdKinds = [
  'aufgabe', 'erledigt', 'satz', 'training_start', 'training_ende', 'einheit_neu', 'uebung_zu_einheit',
  'uebung_neu', 'koerperwert', 'messwert_neu', 'profil', 'fokus_start', 'fokus_ende', 'wecker',
];

const _sexes = [('m', 'männlich'), ('f', 'weiblich'), ('other', 'keine Angabe')];

String _iso(DateTime d) => '${d.year}-${pad2(d.month)}-${pad2(d.day)}';

List<(String, String)> _dueOptions(DateTime now) {
  final t = DateTime(now.year, now.month, now.day);
  return [
    (_iso(t), 'heute'),
    (_iso(t.add(const Duration(days: 1))), 'morgen'),
    (_iso(t.add(const Duration(days: 2))), 'übermorgen'),
    ('', 'ohne'),
  ];
}

/// Value of a choice or null when [x] is none of [options] (value or label).
String? pickOption(Object? x, List<(String, String)> options) {
  if (x == null) return null;
  final q = _norm('$x');
  if (q.isEmpty || q == 'null') return null;
  for (final o in options) {
    if (o.$1 == '$x' || _norm(o.$2) == q || _norm(o.$1) == q) return o.$1;
  }
  return null;
}

class DictCmd {
  final String kind;
  final Map<String, Object?> v;
  DictCmd(this.kind, [Map<String, Object?>? v]) : v = {...?v};

  List<DField> fields(DictCtx c) => switch (kind) {
        'aufgabe' => [
            const DField('titel', 'Titel', FKind.text),
            DField('energie', 'Energie', FKind.choice, options: [for (final e in kEnergies) (e, e)]),
            DField('aufwand', 'Aufwand', FKind.choice, options: [for (final e in kEfforts) (e, e)]),
            DField('faellig', 'Fällig', FKind.choice, required: false, options: _dueOptions(c.now)),
            DField('bereich', 'Bereich', FKind.choice, required: false, options: [for (final a in kAreas) (a, a)]),
          ],
        'erledigt' => [DField('aufgabe', 'Aufgabe', FKind.choice, options: c.tasks)],
        'satz' => [
            DField('uebung', 'Übung', FKind.choice, options: [for (final e in c.curEx) (e.key, e.name)]),
            const DField('wdh', 'Wiederholungen', FKind.number),
            const DField('kg', 'kg (leer = Körpergewicht)', FKind.number, required: false),
          ],
        'training_start' => [DField('einheit', 'Einheit', FKind.choice, options: c.units)],
        'einheit_neu' => const [DField('name', 'Name der Einheit', FKind.text)],
        'uebung_zu_einheit' => [
            const DField('uebung', 'Übung', FKind.text),
            DField('einheit', 'Einheit', FKind.choice, options: c.units),
          ],
        'uebung_neu' => const [
            DField('name', 'Name der Übung', FKind.text),
            DField('art', 'Art', FKind.choice, options: [('gewicht', 'mit Gewicht'), ('kg', 'Körpergewicht')]),
          ],
        'koerperwert' => [
            DField('messwert', 'Messwert', FKind.choice, options: c.metrics),
            const DField('wert', 'Wert', FKind.number),
          ],
        'messwert_neu' => const [
            DField('name', 'Name des Messwerts', FKind.text),
            DField('einheit', 'Einheit', FKind.choice, options: [('cm', 'cm'), ('kg', 'kg'), ('%', '%')]),
          ],
        'profil' => const [
            DField('name', 'Name', FKind.text, required: false),
            DField('alter', 'Alter', FKind.number, required: false),
            DField('groesse', 'Größe (cm)', FKind.number, required: false),
            DField('geschlecht', 'Geschlecht', FKind.choice, required: false, options: _sexes),
            DField('tpw', 'Trainings pro Woche', FKind.number, required: false),
          ],
        'fokus_start' => [
            DField('aufgabe', 'Aufgabe', FKind.choice, required: false, options: [('', 'ohne Aufgabe'), ...c.tasks]),
          ],
        'wecker' => [
            const DField('uhrzeit', 'Uhrzeit (z. B. 06:30)', FKind.time),
            const DField('art', 'Art', FKind.choice, options: [('fest', 'Fest'), ('smart', 'Smart')]),
            if (v['art'] == 'smart')
              const DField('fenster', 'Smart: bis zu … früher', FKind.choice,
                  options: [('15', '15 min'), ('30', '30 min'), ('45', '45 min')]),
          ],
        _ => const [],
      };

  /// Required values still empty.
  List<DField> missing(DictCtx c) => [for (final f in fields(c)) if (f.required && _empty(v[f.key])) f];

  /// What the pop-up shows: the missing values, for a new task also Fällig
  /// and Bereich, for a focus the task (Jonas 02.12.).
  List<DField> ask(DictCtx c) => [
        for (final f in fields(c))
          if (v[f.key] == null && (f.required || kind == 'aufgabe' || kind == 'fokus_start')) f
      ];

  static bool _empty(Object? x) => x == null || (x is String && x.trim().isEmpty);

  /// Wecker "ändern": what was not said stays as the alarm is now.
  void completeFrom(DictCtx c) {
    if (kind != 'wecker') return;
    final a = c.alarm;
    if (a == null) return;
    v['uhrzeit'] ??= '${pad2(a.h)}:${pad2(a.m)}';
    v['art'] ??= a.win > 0 ? 'smart' : 'fest';
    if (v['art'] == 'smart') v['fenster'] ??= a.win > 0 ? '${a.win}' : null;
    v['tage'] ??= a.days.toList()..sort();
  }

  String label(DictCtx c) {
    String? nameOf(List<(String, String)> o, Object? id) => o.where((x) => x.$1 == id).firstOrNull?.$2;
    String n(Object? x) => x is num ? de(x, x % 1 == 0 ? 0 : 1) : (x == null ? '—' : '$x');
    final f = v;
    switch (kind) {
      case 'aufgabe':
        final due = f['faellig'];
        return [
          'Neue Aufgabe „${f['titel'] ?? '—'}“',
          if (due is String && due.isNotEmpty) 'fällig ${_dueText(DateTime.parse(due))}',
          if (f['energie'] != null) 'Energie ${f['energie']}',
          if (f['aufwand'] != null) 'Aufwand ${f['aufwand']}',
          if (f['bereich'] != null) '${f['bereich']}',
        ].join(' · ');
      case 'erledigt':
        return 'Erledigt: ${nameOf(c.tasks, f['aufgabe']) ?? '—'}';
      case 'satz':
        final ex = nameOf([for (final e in c.curEx) (e.key, e.name)], f['uebung']) ?? '—';
        return 'Satz $ex · ${fmtKg((f['kg'] as num?)?.toDouble())} × ${n(f['wdh'])}';
      case 'training_start':
        return 'Training starten · ${nameOf(c.units, f['einheit']) ?? 'Einheit —'}';
      case 'training_ende':
        return 'Training beenden';
      case 'einheit_neu':
        return 'Neue Einheit „${f['name'] ?? '—'}“';
      case 'uebung_zu_einheit':
        return '${f['uebung'] ?? 'Übung —'} → Einheit ${nameOf(c.units, f['einheit']) ?? '—'}';
      case 'uebung_neu':
        return 'Neue Übung „${f['name'] ?? '—'}“'
            '${f['art'] == 'kg' ? ' · Körpergewicht' : f['art'] == 'gewicht' ? ' · mit Gewicht' : ''}';
      case 'koerperwert':
        return '${nameOf(c.metrics, f['messwert']) ?? 'Messwert —'}: ${n(f['wert'])}';
      case 'messwert_neu':
        return 'Neuer Messwert „${f['name'] ?? '—'}“ (${f['einheit'] ?? '—'})';
      case 'profil':
        return 'Profil: ${[
          if (f['name'] != null) 'Name ${f['name']}',
          if (f['alter'] != null) 'Alter ${n(f['alter'])}',
          if (f['groesse'] != null) 'Größe ${n(f['groesse'])} cm',
          if (f['geschlecht'] != null) nameOf(_sexes, f['geschlecht']) ?? '—',
          if (f['tpw'] != null) 'Trainings pro Woche ${n(f['tpw'])}',
        ].join(' · ')}';
      case 'fokus_start':
        final t = nameOf(c.tasks, f['aufgabe']);
        return 'Fokus starten${t == null ? '' : ' · $t'}';
      case 'fokus_ende':
        return 'Fokus beenden';
      case 'wecker':
        final days = f['tage'];
        return [
          'Wecker ${f['uhrzeit'] ?? '—'}',
          f['art'] == 'smart'
              ? 'Smart, bis ${f['fenster'] ?? '—'} min früher'
              : (f['art'] == 'fest' ? 'Fest' : 'Fest/Smart —'),
          if (days is List && days.isNotEmpty) [for (final d in days) kWeekdays[(d as int).clamp(0, 6)]].join(', '),
        ].join(' · ');
    }
    return kind;
  }
}

/// "HH:MM" → (h, m), null when it is no time.
(int, int)? parseTime(Object? x) {
  final m = RegExp(r'^\s*(\d{1,2})[:.](\d{2})\s*$').firstMatch('${x ?? ''}');
  if (m == null) return null;
  final h = int.parse(m[1]!), mi = int.parse(m[2]!);
  if (h > 23 || mi > 59) return null;
  return (h, mi);
}

/// Checks the AI's answer. Unknown commands are dropped; values that were not
/// said or whose target does not exist stay empty and are asked later.
List<DictCmd> commandsFromAi(Object? j, String said, DictCtx c) {
  final list = j is Map ? j['befehle'] : j;
  if (list is! List) return const [];
  final heard = _numbersIn(said);
  bool spoken(num v) => heard.any((x) => (x - v).abs() < 0.001);
  num? numIn(Object? x, num lo, num hi) {
    final v = x is num ? x : (x is String ? _num(x) : null);
    if (v == null || v < lo || v > hi || !spoken(v)) return null;
    return v;
  }

  String? text(Object? x) {
    final s = '${x ?? ''}'.trim();
    return s.isEmpty || s == 'null' ? null : s;
  }

  final out = <DictCmd>[];
  for (final m in list) {
    if (m is! Map) continue;
    final kind = '${m['befehl'] ?? m['aktion']}';
    if (!kCmdKinds.contains(kind)) continue;
    final d = DictCmd(kind);
    final v = d.v;
    switch (kind) {
      case 'aufgabe':
        v['titel'] = text(m['titel']);
        v['energie'] = pickOption(m['energie'], [for (final e in kEnergies) (e, e)]);
        v['aufwand'] = pickOption(m['aufwand'], [for (final e in kEfforts) (e, e)]);
        v['bereich'] = pickOption(m['bereich'], [for (final a in kAreas) (a, a)]);
        v['faellig'] = _dueFromAi(m['faellig'], c.now, heard);
      case 'erledigt':
        v['aufgabe'] = pickOption(m['aufgabe'], c.tasks);
      case 'satz':
        v['uebung'] = pickOption(m['uebung'], [for (final e in c.curEx) (e.key, e.name)]);
        v['wdh'] = numIn(m['wiederholungen'], 1, 200)?.round();
        v['kg'] = numIn(m['kg'], 0.5, 500)?.toDouble();
      case 'training_start':
        v['einheit'] = pickOption(m['einheit'], c.units);
      case 'einheit_neu':
        v['name'] = text(m['name']);
      case 'uebung_zu_einheit':
        v['uebung'] = text(m['uebung']);
        v['einheit'] = pickOption(m['einheit'], c.units);
      case 'uebung_neu':
        v['name'] = text(m['name']);
        final bw = m['koerpergewicht'];
        v['art'] = bw == true ? 'kg' : (bw == false ? 'gewicht' : null);
      case 'koerperwert':
        v['messwert'] = pickOption(m['messwert'], c.metrics);
        v['wert'] = numIn(m['wert'], 0.01, 1000)?.toDouble();
      case 'messwert_neu':
        v['name'] = text(m['name']);
        v['einheit'] = text(m['einheit']);
      case 'profil':
        v['name'] = text(m['name']);
        v['alter'] = numIn(m['alter'], 10, 100)?.round();
        v['groesse'] = numIn(m['groesse_cm'] ?? m['groesse'], 120, 230)?.round();
        v['geschlecht'] = pickOption(m['geschlecht'], _sexes);
        v['tpw'] = numIn(m['trainings_pro_woche'] ?? m['tpw'], 0, 14)?.round();
        v.removeWhere((_, x) => x == null);
        if (v.isEmpty) continue; // nothing usable was said
      case 'fokus_start':
        v['aufgabe'] = pickOption(m['aufgabe'], c.tasks);
      case 'wecker':
        final t = parseTime(m['uhrzeit']);
        // "halb sieben" = 06:30: the hour, the next hour or the minutes must
        // have been said.
        if (t != null &&
            (spoken(t.$1) || spoken(t.$1 % 12) || spoken(t.$1 % 12 + 1) || (t.$2 > 0 && spoken(t.$2)))) {
          v['uhrzeit'] = '${pad2(t.$1)}:${pad2(t.$2)}';
        }
        v['art'] = pickOption(m['art'], const [('fest', 'Fest'), ('smart', 'Smart')]);
        final w = numIn(m['fenster_min'] ?? m['fenster'], 5, 90)?.round();
        if (w != null) {
          v['fenster'] = '$w';
          v['art'] ??= 'smart';
        }
        final days = m['tage'];
        if (days is List) {
          final ds = <int>{
            for (final x in days)
              if (_dayIndex('$x') != null) _dayIndex('$x')!
          }.toList()
            ..sort();
          if (ds.isNotEmpty) v['tage'] = ds;
        }
    }
    v.removeWhere((_, x) => x == null);
    d.completeFrom(c);
    out.add(d);
  }
  return out;
}

int? _dayIndex(String s) {
  final q = _norm(s);
  if (q.length < 2) return null;
  const k = ['mo', 'di', 'mi', 'do', 'fr', 'sa', 'so'];
  final i = k.indexOf(q.substring(0, 2));
  return i < 0 ? null : i;
}

/// The AI's "fällig": a date in the next two weeks (said as a day word) or
/// one whose day number was said; "" when none.
String? _dueFromAi(Object? x, DateTime now, Set<double> heard) {
  final s = '${x ?? ''}'.trim();
  if (s.isEmpty || s == 'null') return null;
  final today = DateTime(now.year, now.month, now.day);
  final word = {'heute': 0, 'morgen': 1, 'übermorgen': 2}[s.toLowerCase()];
  if (word != null) return _iso(today.add(Duration(days: word)));
  final d = DateTime.tryParse(s);
  if (d == null) return null;
  final diff = DateTime(d.year, d.month, d.day).difference(today).inDays;
  if (diff < 0) return null;
  if (diff <= 13 || heard.contains(d.day.toDouble())) return _iso(d);
  return null;
}

/// The rules of b35 as commands (no key or no net).
List<DictCmd> ruleCommands(String text, DictCtx c) {
  final i = parseDictation(text, c.curEx, now: c.now);
  final d = switch (i) {
    null => null,
    TaskIntent t => DictCmd('aufgabe', {
        'titel': t.name,
        'energie': t.energy,
        'aufwand': t.effort,
        'bereich': t.area,
        'faellig': t.due == null ? null : _iso(t.due!),
      }),
    SetIntent s => DictCmd('satz', {'uebung': s.ex.key, 'kg': s.kg, 'wdh': s.reps}),
    WeightIntent w => DictCmd('koerperwert', {
        'messwert': c.metrics.where((m) => m.$1 == 'w').firstOrNull?.$1 ?? 'w',
        'wert': w.kg,
      }),
  };
  if (d == null) return const [];
  d.v.removeWhere((_, x) => x == null);
  return [d];
}

const _kAiSystem = 'Du übersetzt einen gesprochenen deutschen Satz in Befehle für eine Fitness- und '
    'Aufgaben-App. Antworte nur mit JSON der Form {"befehle":[…]}, ohne weiteren Text. Ein Satz kann '
    'mehrere Befehle enthalten; behalte die gesagte Reihenfolge. Erfinde nichts: Zahlen nur, wenn sie im '
    'Satz vorkommen; Namen von Aufgaben, Einheiten, Übungen und Messwerten genau wie in den Listen unten; '
    'was nicht gesagt wurde, ist null. Löschen und Einstellungen gibt es nicht. Passt nichts, antworte '
    '{"befehle":[]}.';

String _aiPrompt(String text, DictCtx c) {
  const wd = ['Montag', 'Dienstag', 'Mittwoch', 'Donnerstag', 'Freitag', 'Samstag', 'Sonntag'];
  String list(Iterable<String> xs, int max) {
    final l = xs.take(max).toList();
    return l.isEmpty ? '(keine)' : l.join('; ');
  }

  return '''
Heute: ${wd[c.now.weekday - 1]}, ${_iso(c.now)}, ${hhmm(c.now)}
Satz: "$text"

Befehle:
- {"befehl":"aufgabe","titel":"…","faellig":"JJJJ-MM-TT|null","energie":"niedrig|mittel|hoch|null","aufwand":"kurz|mittel|lang|null","bereich":"Uni|Arbeit|Privat|null"}
- {"befehl":"erledigt","aufgabe":"<offene Aufgabe>"}
- {"befehl":"satz","uebung":"<Übung der aktuellen Einheit>","kg":<Zahl oder null für Körpergewicht>,"wiederholungen":<Zahl>}
- {"befehl":"training_start","einheit":"<Einheit oder null>"}
- {"befehl":"training_ende"}
- {"befehl":"einheit_neu","name":"…"}
- {"befehl":"uebung_zu_einheit","uebung":"…","einheit":"<Einheit oder null>"}
- {"befehl":"uebung_neu","name":"…","koerpergewicht":true|false|null}
- {"befehl":"koerperwert","messwert":"<Messwert>","wert":<Zahl>}
- {"befehl":"messwert_neu","name":"…","einheit":"cm|kg|%|null"}
- {"befehl":"profil","name":"…","alter":<Zahl>,"groesse_cm":<Zahl>,"geschlecht":"m|f|other","trainings_pro_woche":<Zahl>} (nur Gesagtes)
- {"befehl":"fokus_start","aufgabe":"<offene Aufgabe oder null>"}
- {"befehl":"fokus_ende"}
- {"befehl":"wecker","uhrzeit":"HH:MM|null","art":"fest|smart|null","fenster_min":<Zahl oder null>,"tage":["Mo","Di",…]|null}

Offene Aufgaben: ${list(c.tasks.map((t) => t.$2), 80)}
Einheiten: ${list(c.unitEx.entries.map((e) => '${e.key} (${e.value.join(', ')})'), 30)}
Aktuelle Einheit: ${c.curUnit ?? '(keine)'}
Übungen: ${list(c.exercises, 150)}
Messwerte: ${list(c.metrics.map((m) => m.$2), 30)}
Training läuft: ${c.training ? 'ja' : 'nein'} · Fokus läuft: ${c.focus ? 'ja' : 'nein'}''';
}

Future<List<DictCmd>> aiCommands(CoachConfig cfg, String text, DictCtx c) async {
  final raw = await CoachEngine.completeText(config: cfg, system: _kAiSystem, user: _aiPrompt(text, c), temperature: 0)
      .timeout(const Duration(seconds: 25));
  final a = raw.indexOf('{'), b = raw.lastIndexOf('}');
  if (a < 0 || b <= a) return const [];
  return commandsFromAi(jsonDecode(raw.substring(a, b + 1)), text, c);
}

// ── recognition + flow ───────────────────────────────────────────────────────

enum DictPhase { listening, thinking, confirm, failed, saving }

class DictStore extends ChangeNotifier {
  DictStore._();
  static final instance = DictStore._();

  final _stt = SpeechToText();
  bool _ready = false;

  bool open = false;
  /// Paket 13: the mic is held down — listening without the panel; letting
  /// go shows the panel with what was heard.
  bool holding = false;
  DictPhase phase = DictPhase.listening;
  String text = '';
  String? error; // shown instead of the hint (no permission, no connection …)
  List<DictCmd> cmds = [];
  DictCtx ctx = DictCtx(now: DateTime.now());
  bool byAi = false;
  double level = 0; // 0..1, follows the voice

  double _lo = -2, _hi = 10;

  CoachConfig? cfg; // set by the panel, for the AI
  AppState? app; // set by the panel, for the alarm

  bool get complete => cmds.isNotEmpty && cmds.every((c) => c.missing(ctx).isEmpty);

  Future<void> start({bool hold = false}) async {
    open = true;
    holding = hold;
    phase = DictPhase.listening;
    text = '';
    error = null;
    cmds = [];
    byAi = false;
    level = 0;
    notifyListeners();
    try {
      if (!_ready) {
        _ready = await _stt.initialize(onStatus: _onStatus, onError: _onError);
      }
    } catch (_) {
      _ready = false;
    }
    if (!_ready) {
      _fail('Spracherkennung nicht verfügbar. Erlaube Mikrofon und Spracherkennung in den iOS-Einstellungen unter Delta.');
      return;
    }
    try {
      await _stt.listen(
        onResult: _onResult,
        localeId: 'de_DE',
        listenFor: Duration(seconds: hold ? 60 : 45),
        // While held, a pause does not end it; letting go does.
        pauseFor: Duration(seconds: hold ? 30 : 4),
        onSoundLevelChange: _onLevel,
        listenOptions: SpeechListenOptions(
          partialResults: true,
          cancelOnError: true,
          listenMode: ListenMode.dictation,
          autoPunctuation: false,
        ),
      );
    } catch (e) {
      _fail('Spracherkennung konnte nicht starten.');
    }
  }

  void _onResult(SpeechRecognitionResult r) {
    if (!open || phase != DictPhase.listening) return;
    text = r.recognizedWords;
    notifyListeners();
    if (r.finalResult && text.trim().isNotEmpty) unawaited(_understand());
  }

  void _onLevel(double v) {
    // iOS reports roughly dB; follow the speaker's own range.
    _lo = math.min(_lo, v);
    _hi = math.max(_hi, v);
    final x = ((v - _lo) / (_hi - _lo)).clamp(0.0, 1.0);
    level = level * 0.5 + x * 0.5;
    notifyListeners();
  }

  void _onStatus(String s) {
    // Recognition stopped by itself (pause): go on like "Fertig".
    if ((s == 'done' || s == 'notListening') && open && phase == DictPhase.listening) {
      if (text.trim().isNotEmpty) unawaited(_understand());
    }
  }

  void _onError(SpeechRecognitionError e) {
    if (!open || phase != DictPhase.listening) return;
    if (text.trim().isNotEmpty) {
      unawaited(_understand());
    } else if (e.errorMsg == 'error_no_match' || e.errorMsg == 'error_speech_timeout') {
      _fail('Nichts gehört. Halte das Mikrofon beim Sprechen gedrückt oder tipp auf „Nochmal“.');
    } else {
      _fail('Spracherkennung: ${e.errorMsg}');
    }
  }

  /// Paket 13: the mic was let go — stop listening, then show the panel
  /// with what was heard. The last words arrive a moment after stopping.
  Future<void> release() async {
    if (!holding) return;
    holding = false;
    notifyListeners();
    if (phase != DictPhase.listening) return;
    try {
      await _stt.stop();
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (open && phase == DictPhase.listening) await _understand();
  }

  void _fail(String msg) {
    holding = false;
    phase = DictPhase.failed;
    error = msg;
    level = 0;
    notifyListeners();
  }

  /// "Fertig": stop listening and show what the sentence becomes.
  Future<void> finish(CoachConfig cfg) async {
    if (phase != DictPhase.listening) return;
    await _stt.stop();
    await _understand(cfg: cfg);
  }

  Future<void> _understand({CoachConfig? cfg}) async {
    if (phase != DictPhase.listening) return;
    holding = false;
    level = 0;
    final said = text.trim();
    if (said.isEmpty) {
      _fail('Nichts gehört. Halte das Mikrofon beim Sprechen gedrückt oder tipp auf „Nochmal“.');
      return;
    }
    ctx = dictCtx(app);
    cmds = [];
    byAi = false;
    final c = cfg ?? this.cfg;
    // Paket 10: with a key the AI goes first; without key or net the rules.
    if (c != null && c.configured) {
      phase = DictPhase.thinking;
      notifyListeners();
      try {
        cmds = await aiCommands(c, said, ctx);
        byAi = cmds.isNotEmpty;
      } catch (_) {
        cmds = [];
      }
      if (!open) return;
    }
    if (cmds.isEmpty) cmds = ruleCommands(said, ctx);
    phase = cmds.isEmpty ? DictPhase.failed : DictPhase.confirm;
    error = null;
    notifyListeners();
  }

  void remove(DictCmd c) {
    cmds = [for (final x in cmds) if (!identical(x, c)) x];
    if (cmds.isEmpty) phase = DictPhase.failed;
    notifyListeners();
  }

  void changed() => notifyListeners();

  void close() {
    open = false;
    holding = false;
    level = 0;
    if (_stt.isListening) unawaited(_stt.cancel());
    notifyListeners();
  }

  /// Runs every command the way its button would; one capsule with one
  /// Rückgängig for all of them (Paket 10).
  Future<void> save(AppState app, BuildContext context) async {
    if (phase != DictPhase.confirm || !complete) return;
    phase = DictPhase.saving;
    error = null;
    notifyListeners();
    final toast = OToast.instance;
    final got = <(String, VoidCallback?)>[];
    final errs = <String>[];
    toast.collect = got;
    try {
      for (final c in [...cmds]) {
        try {
          final e = await _run(c, app, context);
          if (e != null) errs.add(e);
        } catch (_) {
          errs.add('${c.label(ctx)}: fehlgeschlagen');
        }
      }
    } finally {
      toast.collect = null;
    }
    close();
    final undos = [for (final g in got) if (g.$2 != null) g.$2!];
    if (got.isEmpty && errs.isEmpty) return;
    final notion = got.any((g) => g.$1.contains('Notion'));
    final msg = got.length == 1
        ? got.first.$1
        : got.isEmpty
            ? ''
            : '${got.length} Einträge gespeichert${notion ? ' · an Notion' : ''}';
    toast.show([if (msg.isNotEmpty) msg, ...errs].join(' · '),
        undo: undos.isEmpty
            ? null
            : () {
                for (final u in undos.reversed) {
                  u();
                }
              });
    // Paket 29d: nothing saved but errors → the error pattern.
    if (got.isEmpty && errs.isNotEmpty) {
      unawaited(Buzz.error());
    } else {
      Buzz.done();
    }
  }

  /// One command; an error text when it could not run.
  Future<String?> _run(DictCmd c, AppState app, BuildContext context) async {
    final v = c.v;
    final t = OToast.instance, n = NotionStore.instance, f = FitStore.instance;
    final to = n.configured ? ' · an Notion' : '';
    switch (c.kind) {
      case 'aufgabe':
        final due = v['faellig'];
        final r = await n.createTask(
            name: '${v['titel']}'.trim(),
            energy: v['energie'] as String?,
            effort: v['aufwand'] as String?,
            area: v['bereich'] as String?,
            due: due is String && due.isNotEmpty ? DateTime.parse(due) : null);
        final id = r.id;
        if (id == null) return r.err ?? 'Aufgabe nicht gespeichert';
        t.show('Aufgabe angelegt · in Notion', undo: () => n.trashTask(id));
      case 'erledigt':
        final task = n.tasks.where((x) => x.id == v['aufgabe']).firstOrNull;
        if (task == null) return 'Aufgabe nicht gefunden';
        final lists = n.snapshot();
        final uid = n.completeTask(task);
        t.show('In Notion abgehakt', undo: () => n.undo(uid, lists));
      case 'satz':
        final key = '${v['uebung']}';
        final before = f.sets.length;
        f.logSet(app, key, (v['kg'] as num?)?.toDouble(), (v['wdh'] as num).round());
        if (f.sets.length == before) return 'Satz nicht gespeichert';
        final idx = f.sets.length - 1;
        t.show('Satz gespeichert · ${exName(key)}', undo: () => f.deleteSet(idx));
      case 'training_start':
        if (f.workoutId != null) return 'Es läuft schon ein Training';
        f.pick('${v['einheit']}');
        if (f.start(app)) t.show('Training gestartet · ${f.runTemplate ?? 'Einheit'}');
      case 'training_ende':
        if (f.workoutId == null) return 'Kein Training läuft';
        await f.finish(app);
      case 'einheit_neu':
        f.createTemplate('${v['name']}');
      case 'uebung_zu_einheit':
        final name = '${v['uebung']}'.trim();
        f.pick('${v['einheit']}');
        final k = exerciseKeyFor(name);
        if (f.tpl?.ex.any((e) => e.key == k) ?? false) return '„$name“ ist schon in der Einheit';
        f.addExercise(name);
      case 'uebung_neu':
        final name = '${v['name']}'.trim();
        final k = exerciseKeyFor(name);
        final low = name.toLowerCase();
        if (n.mEx.rows.any((r) => r.s('Schlüssel') == k || (r.s('Name') ?? '').toLowerCase() == low)) {
          return '„$name“ gibt es schon';
        }
        final h = n.queueExercise(k, name, v['art'] == 'kg');
        if (h == null) return '„$name“ wartet schon auf Notion';
        t.show('Übung „$name“ angelegt$to', undo: () => n.undoHeld([h]));
      case 'koerperwert':
        final b = BodyStore.instance;
        final m = b.metrics.where((x) => x.id == v['messwert']).firstOrNull ??
            (v['messwert'] == 'w' ? kBodyDefaults.first : null);
        if (m == null) return 'Messwert nicht gefunden';
        final undo = b.saveTo(app, m, (v['wert'] as num).toDouble());
        t.show('${m.name} eingetragen$to', undo: undo);
      case 'messwert_neu':
        final name = '${v['name']}'.trim();
        if (!BodyStore.instance.addMetric(name, '${v['einheit'] ?? ''}')) return '„$name“ gibt es schon';
      case 'profil':
        final u = app.user ?? const <String, dynamic>{};
        final fields = <String, dynamic>{
          if (v['name'] != null) 'name': '${v['name']}',
          if (v['alter'] != null) 'age': (v['alter'] as num).round(),
          if (v['groesse'] != null) 'height_cm': (v['groesse'] as num).round(),
          if (v['geschlecht'] != null) 'sex': '${v['geschlecht']}',
        };
        final old = {for (final k in fields.keys) k: u[k]};
        if (fields.isNotEmpty) await app.updateProfile(fields);
        final undoTpw = v['tpw'] == null ? null : n.setTrainingsPerWeek(v['tpw'] as num);
        t.show('Profil gespeichert$to', undo: () {
          undoTpw?.call();
          if (old.isNotEmpty) app.updateProfile(old).catchError((_) => <String, dynamic>{});
        });
      case 'fokus_start':
        final fs = FocusStore.instance;
        if (fs.phase != FPhase.idle) return 'Fokus läuft schon';
        final task = n.tasks.where((x) => x.id == v['aufgabe']).firstOrNull;
        if (task != null) {
          fs.startTask(task.id, task.name);
        } else {
          fs.primary();
        }
        t.show('Fokus gestartet${task == null ? '' : ' · ${task.name}'}');
      case 'fokus_ende':
        if (FocusStore.instance.phase == FPhase.idle) return 'Kein Fokus läuft';
        if (!context.mounted) return 'Fokus nicht beendet';
        await finishFocus(context);
      case 'wecker':
        final tm = parseTime(v['uhrzeit']);
        if (tm == null) return 'Uhrzeit fehlt';
        final win = v['art'] == 'smart' ? int.tryParse('${v['fenster']}') ?? 30 : 0;
        final said = v['tage'];
        final days = said is List && said.isNotEmpty
            ? {for (final d in said) d as int}
            : (ctx.alarm?.days.isNotEmpty ?? false)
                ? ctx.alarm!.days
                : {_nextDay(tm.$1, tm.$2)};
        final old = [...app.alarmSchedule];
        final onBand = await applyAlarm(app, tm.$1, tm.$2, days, win);
        t.show('Wecker ${v['uhrzeit']} · ${win > 0 ? 'Smart' : 'Fest'}${onBand ? '' : ' · geht ans Band, sobald verbunden'}',
            undo: () => unawaited(_restoreAlarm(app, old)));
    }
    return null;
  }

  /// Weekday (0 = Mo) on which [h]:[m] comes next.
  static int _nextDay(int h, int m) {
    final now = DateTime.now();
    var t = DateTime(now.year, now.month, now.day, h, m);
    if (!t.isAfter(now)) t = t.add(const Duration(days: 1));
    return t.weekday - 1;
  }

  static Future<void> _restoreAlarm(AppState app, List<AlarmScheduleEntry> old) async {
    final on = [for (final e in old) if (e.enabled) e];
    final first = on.firstOrNull ?? old.firstOrNull;
    final now = app.alarmSchedule.firstOrNull;
    await applyAlarm(app, first?.hour ?? now?.hour ?? 7, first?.minute ?? now?.minute ?? 0,
        {for (final e in on) e.weekday}, on.firstOrNull?.smartWindowMinutes ?? 0);
  }
}

// ── panel ────────────────────────────────────────────────────────────────────

class DictPanel extends StatefulWidget {
  const DictPanel({super.key});
  @override
  State<DictPanel> createState() => _DictPanelState();
}

class _DictPanelState extends State<DictPanel> with SingleTickerProviderStateMixin {
  late final AnimationController _wave =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat();

  @override
  void dispose() {
    _wave.dispose();
    super.dispose();
  }

  /// "Ergänzen": the pop-up for what is missing; saves on "Eintragen".
  Future<void> _fill(AppState app) async {
    final d = DictStore.instance;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: O.tile,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (_) => _FillSheet(cmds: d.cmds, ctx: d.ctx),
    );
    d.changed();
    if (ok == true && mounted) await d.save(app, context);
  }

  @override
  Widget build(BuildContext context) {
    final d = DictStore.instance;
    d.cfg = Provider.of<CoachConfig>(context, listen: false);
    d.app = Provider.of<AppState>(context, listen: false);
    return ListenableBuilder(
      listenable: d,
      builder: (context, _) {
        final listening = d.phase == DictPhase.listening;
        final busy = d.phase == DictPhase.thinking || d.phase == DictPhase.saving;
        final showCmds = d.phase == DictPhase.confirm || d.phase == DictPhase.saving;
        final head = switch (d.phase) {
          DictPhase.listening => 'Ich höre zu …',
          DictPhase.thinking => 'Ich ordne zu …',
          DictPhase.saving => 'Speichere …',
          DictPhase.confirm => d.byAi ? 'Erkannt (mit KI)' : 'Erkannt',
          DictPhase.failed => d.error != null && d.text.trim().isEmpty ? 'Diktat' : 'Nicht verstanden',
        };
        return Semantics(
          container: true,
          label: 'Diktat',
          // Paket 13: solid like the cards, no glass.
          child: Container(
            decoration: BoxDecoration(
              color: O.gray6,
              borderRadius: BorderRadius.circular(28),
              boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 24, offset: Offset(0, 8))],
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  if (listening || busy) ...[
                    Dot(O.tone(TabAccent.of(context))),
                    const SizedBox(width: 8),
                  ],
                  Text(head, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: O.ink)),
                ]),
                const SizedBox(height: 14),
                if (listening)
                  SizedBox(
                    height: 44,
                    child: AnimatedBuilder(
                      animation: _wave,
                      builder: (_, __) => CustomPaint(painter: _WavePainter(_wave.value, d.level, O.tone(TabAccent.of(context)))),
                    ),
                  ),
                if (d.text.trim().isNotEmpty) ...[
                  if (listening) const SizedBox(height: 10),
                  Text('„${d.text.trim()}“', style: const TextStyle(fontSize: 15, height: 1.35, color: O.ink)),
                ],
                if (showCmds)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 220),
                    child: SingleChildScrollView(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        for (final c in d.cmds) _cmdRow(d, c, busy),
                      ]),
                    ),
                  ),
                const SizedBox(height: 10),
                Text(
                  d.error ??
                      switch (d.phase) {
                        DictPhase.listening =>
                          'Sag, was du eintragen oder starten willst: eine Aufgabe, einen Satz, einen Körperwert, '
                              'das Training, den Fokus oder den Wecker. Mehreres auf einmal geht auch.',
                        DictPhase.failed =>
                          'Daraus wird nichts gespeichert. Zum Beispiel: „Aufgabe Bericht schreiben morgen“, „Bankdrücken 60 Kilo 8 Wiederholungen“ oder „Gewicht 78,4 Kilo“.',
                        DictPhase.confirm => d.complete
                            ? 'Tipp auf „Speichern“, um es einzutragen.'
                            : 'Es fehlen noch Angaben – tipp auf „Ergänzen“.',
                        _ => '',
                      },
                  style: TextStyle(fontSize: 13, height: 1.45, color: d.error != null ? O.orange : O.ink3),
                ),
                const SizedBox(height: 14),
                Row(children: [
                  Expanded(
                    child: OButton('Abbrechen', primary: false, height: 44, onTap: busy ? null : d.close),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: switch (d.phase) {
                      DictPhase.listening =>
                        OButton('Fertig', height: 44, onTap: () => d.finish(context.read<CoachConfig>())),
                      DictPhase.confirm || DictPhase.saving => d.complete || busy
                          ? OButton('Speichern',
                              height: 44, onTap: busy ? null : () => d.save(context.read<AppState>(), context))
                          : OButton('Ergänzen', height: 44, onTap: () => _fill(context.read<AppState>())),
                      DictPhase.failed => OButton('Nochmal', height: 44, onTap: d.start),
                      DictPhase.thinking => const OButton('Fertig', height: 44),
                    },
                  ),
                ]),
              ]),
            ),
          ),
        );
      },
    );
  }

  Widget _cmdRow(DictStore d, DictCmd c, bool busy) {
    final miss = c.missing(d.ctx);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Padding(
          padding: EdgeInsets.only(top: 1),
          child: Icon(Icons.arrow_forward_rounded, size: 16, color: O.ink3),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(c.label(d.ctx), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: O.ink)),
            if (miss.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text('fehlt: ${miss.map((f) => f.label).join(', ')}',
                    style: const TextStyle(fontSize: 12, color: O.orange)),
              ),
          ]),
        ),
        if (d.cmds.length > 1 && !busy)
          Semantics(
            button: true,
            label: 'Befehl entfernen', // Paket 29c
            child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => d.remove(c),
            child: const Padding(
              padding: EdgeInsets.only(left: 8),
              child: Icon(Icons.close, size: 16, color: O.ink3),
            ),
          ),
          ),
      ]),
    );
  }
}

/// The small pop-up: what each command still needs (what was said is set).
class _FillSheet extends StatefulWidget {
  final List<DictCmd> cmds;
  final DictCtx ctx;
  const _FillSheet({required this.cmds, required this.ctx});
  @override
  State<_FillSheet> createState() => _FillSheetState();
}

class _FillSheetState extends State<_FillSheet> {
  // The fields asked, fixed when the sheet opens (a value set here must not
  // make its field vanish).
  late final Map<DictCmd, Set<String>> _asked = {
    for (final c in widget.cmds) c: {for (final f in c.ask(widget.ctx)) f.key},
  };

  bool get _ok => widget.cmds.every((c) => c.missing(widget.ctx).isEmpty);

  @override
  Widget build(BuildContext context) {
    final ctx = widget.ctx;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.75),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('Ergänzen', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: O.ink)),
              const SizedBox(height: 4),
              const Text('Was du gesagt hast, ist schon eingetragen.', style: O.small),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    for (final c in widget.cmds)
                      if (_asked[c]!.isNotEmpty || c.missing(ctx).isNotEmpty) ...[
                        const SizedBox(height: 16),
                        Text(c.label(ctx),
                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: O.ink)),
                        for (final f in c.fields(ctx))
                          if (_asked[c]!.contains(f.key) || (f.required && DictCmd._empty(c.v[f.key])))
                            _field(c, f),
                      ],
                  ]),
                ),
              ),
              const SizedBox(height: 16),
              OButton('Eintragen', height: 46, onTap: _ok ? () => Navigator.of(context).pop(true) : null),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _field(DictCmd c, DField f) {
    final cur = c.v[f.key];
    Widget input;
    switch (f.kind) {
      case FKind.choice:
        input = f.options.isEmpty
            ? const Text('— (nichts zur Auswahl)', style: O.small)
            : Wrap(spacing: 6, runSpacing: 6, children: [
                for (final o in f.options)
                  GestureDetector(
                    onTap: () => setState(() => c.v[f.key] = cur == o.$1 ? null : o.$1),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                      decoration: BoxDecoration(
                        color: cur == o.$1 ? O.sel : O.pill,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Text(o.$2,
                          style: TextStyle(fontSize: 13, color: cur == o.$1 ? O.ink : O.ink, fontWeight: FontWeight.w500)),
                    ),
                  ),
              ]);
      case FKind.text:
      case FKind.number:
      case FKind.time:
        input = TextFormField(
          initialValue: cur == null ? '' : (cur is num ? de(cur, cur % 1 == 0 ? 0 : 1) : '$cur'),
          keyboardType: switch (f.kind) {
            FKind.number => const TextInputType.numberWithOptions(decimal: true),
            FKind.time => TextInputType.datetime,
            _ => TextInputType.text,
          },
          style: const TextStyle(fontSize: 15, color: O.ink),
          decoration: InputDecoration(
            isDense: true,
            hintText: f.kind == FKind.time ? '06:30' : null,
            hintStyle: const TextStyle(color: O.ink3),
            filled: true,
            fillColor: O.pill,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
          ),
          onChanged: (s) => setState(() {
            final x = s.trim();
            c.v[f.key] = switch (f.kind) {
              FKind.number => f.key == 'wdh' ? _num(x)?.round() : _num(x),
              FKind.time => parseTime(x) == null ? null : '${pad2(parseTime(x)!.$1)}:${pad2(parseTime(x)!.$2)}',
              _ => x.isEmpty ? null : x,
            };
          }),
        );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(f.label.toUpperCase(), style: O.label),
        const SizedBox(height: 6),
        input,
      ]),
    );
  }
}

/// 28 bars like the mockup; their height follows the voice level.
class _WavePainter extends CustomPainter {
  final double t, level;
  final Color color; // Paket 14: tab colour, not white
  _WavePainter(this.t, this.level, this.color);
  @override
  void paint(Canvas canvas, Size size) {
    const n = 28, w = 3.0, gap = 3.0;
    final total = n * w + (n - 1) * gap;
    var x = (size.width - total) / 2;
    final p = Paint()..color = color;
    for (var i = 0; i < n; i++) {
      final base = 14 + (math.sin(i * 1.7).abs() * 26);
      final phase = (t + (i * 0.13) % 1.1 / 1.1) % 1.0;
      final wobble = 0.55 + 0.45 * math.sin(phase * 2 * math.pi).abs();
      final h = math.max(4.0, base * (0.18 + 0.82 * level) * wobble);
      final r = RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x + w / 2, size.height / 2), width: w, height: h),
          const Radius.circular(2));
      canvas.drawRRect(r, p);
      x += w + gap;
    }
  }

  @override
  bool shouldRepaint(_WavePainter o) => o.t != t || o.level != level;
}
