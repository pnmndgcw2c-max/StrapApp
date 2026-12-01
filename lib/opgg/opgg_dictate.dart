// OPGG dictation (Paket 7c): the mic button at the bottom left opens a panel
// over the bottom buttons. iOS speech recognition (German) turns speech into
// text; fixed rules map the sentence to one of three actions (new task, a
// set in the training, weight); only when the rules find nothing, the AI with
// the stored key may try. Nothing is saved before a second tap on
// "Speichern", and no number is ever made up: every number the AI returns
// must appear in the spoken text.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../coach/coach_config.dart';
import '../coach/coach_engine.dart';
import '../state/app_state.dart';
import 'opgg_body.dart';
import 'opgg_fitness.dart';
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

// ── AI fallback (only when the rules find nothing) ──────────────────────────

const _kAiSystem = 'Du ordnest einen gesprochenen deutschen Satz genau einer Aktion einer Fitness- und '
    'Aufgaben-App zu. Antworte nur mit einem JSON-Objekt, ohne weiteren Text. Erfinde keine Werte: '
    'übernimm nur Zahlen, die im Satz vorkommen; was nicht gesagt wurde, ist null.';

String _aiPrompt(String text, List<FitEx> ex) => '''
Satz: "$text"

Mögliche Aktionen:
- {"aktion":"aufgabe","titel":"…","faellig":"heute|morgen|übermorgen|null","energie":"niedrig|mittel|hoch|null","aufwand":"kurz|mittel|lang|null","bereich":"Uni|Arbeit|Privat|null"}
- {"aktion":"satz","uebung":"<genau ein Name aus der Liste>","kg":<Zahl oder null für Körpergewicht>,"wiederholungen":<Zahl>}
- {"aktion":"gewicht","kg":<Zahl>}
- {"aktion":"keine"}

Übungen der aktuellen Einheit: ${ex.isEmpty ? '(keine)' : ex.map((e) => e.name).join(', ')}''';

Future<DictIntent?> aiDictation(CoachConfig cfg, String text, List<FitEx> ex) async {
  final raw = await CoachEngine.completeText(
          config: cfg, system: _kAiSystem, user: _aiPrompt(text, ex), temperature: 0)
      .timeout(const Duration(seconds: 25));
  final a = raw.indexOf('{'), b = raw.lastIndexOf('}');
  if (a < 0 || b <= a) return null;
  final j = jsonDecode(raw.substring(a, b + 1));
  if (j is! Map) return null;
  final said = _numbersIn(text);
  bool spoken(num? v) => v == null || said.any((x) => (x - v).abs() < 0.001);
  num? n(Object? v) => v is num ? v : (v is String ? _num(v) : null);
  String? pick(Object? v, List<String> ok) => ok.contains('$v') ? '$v' : null;
  switch (j['aktion']) {
    case 'gewicht':
      final kg = n(j['kg']);
      if (kg == null || !spoken(kg) || kg < 25 || kg > 350) return null;
      return WeightIntent(kg.toDouble());
    case 'satz':
      final e = ex.where((x) => x.name == '${j['uebung']}').firstOrNull;
      final kg = n(j['kg']), reps = n(j['wiederholungen']);
      if (e == null || reps == null || !spoken(kg) || !spoken(reps) || reps < 1 || reps > 200) return null;
      return SetIntent(e, kg?.toDouble(), reps.round());
    case 'aufgabe':
      final title = '${j['titel'] ?? ''}'.trim();
      if (title.isEmpty || title == 'null') return null;
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final due = switch ('${j['faellig']}') {
        'heute' => today,
        'morgen' => today.add(const Duration(days: 1)),
        'übermorgen' => today.add(const Duration(days: 2)),
        _ => null,
      };
      return TaskIntent(title,
          due: due,
          energy: pick(j['energie'], kEnergies),
          effort: pick(j['aufwand'], kEfforts),
          area: pick(j['bereich'], kAreas));
  }
  return null;
}

// ── recognition + flow ───────────────────────────────────────────────────────

enum DictPhase { listening, thinking, confirm, failed, saving }

class DictStore extends ChangeNotifier {
  DictStore._();
  static final instance = DictStore._();

  final _stt = SpeechToText();
  bool _ready = false;

  bool open = false;
  DictPhase phase = DictPhase.listening;
  String text = '';
  String? error; // shown instead of the hint (no permission, no connection …)
  DictIntent? intent;
  bool byAi = false;
  double level = 0; // 0..1, follows the voice

  double _lo = -2, _hi = 10;

  /// The exercises a set can go into: the running or the chosen unit.
  List<FitEx> get exercises => FitStore.instance.tpl?.ex ?? const [];

  Future<void> start() async {
    open = true;
    phase = DictPhase.listening;
    text = '';
    error = null;
    intent = null;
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
      _fail('Spracherkennung nicht verfügbar. Erlaube Mikrofon und Spracherkennung in den iOS-Einstellungen unter OPGG.');
      return;
    }
    try {
      await _stt.listen(
      onResult: _onResult,
      localeId: 'de_DE',
      listenFor: const Duration(seconds: 45),
      pauseFor: const Duration(seconds: 4),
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
      _fail('Nichts gehört. Tipp auf „Nochmal“.');
    } else {
      _fail('Spracherkennung: ${e.errorMsg}');
    }
  }

  void _fail(String msg) {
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

  CoachConfig? cfg; // set by the panel, for the AI fallback

  Future<void> _understand({CoachConfig? cfg}) async {
    if (phase != DictPhase.listening) return;
    level = 0;
    final said = text.trim();
    if (said.isEmpty) {
      _fail('Nichts gehört. Tipp auf „Nochmal“.');
      return;
    }
    intent = parseDictation(said, exercises);
    final c = cfg ?? this.cfg;
    if (intent == null && c != null && c.configured) {
      phase = DictPhase.thinking;
      notifyListeners();
      try {
        intent = await aiDictation(c, said, exercises);
        byAi = intent != null;
      } catch (_) {
        intent = null;
      }
      if (!open) return;
    }
    phase = intent == null ? DictPhase.failed : DictPhase.confirm;
    error = null;
    notifyListeners();
  }

  void close() {
    open = false;
    level = 0;
    if (_stt.isListening) unawaited(_stt.cancel());
    notifyListeners();
  }

  /// Second tap: saves the way the matching button would, with undo.
  Future<void> save(AppState app) async {
    final i = intent;
    if (i == null || phase != DictPhase.confirm) return;
    switch (i) {
      case WeightIntent(:final kg):
        final b = BodyStore.instance;
        final m = b.metrics.firstWhere((x) => x.id == 'w', orElse: () => kBodyDefaults.first);
        final undo = b.saveTo(app, m, kg);
        close();
        OToast.instance.show(
            'Gewicht eingetragen${NotionStore.instance.configured ? ' · an Notion' : ''}', undo: undo);
      case SetIntent(:final ex, :final kg, :final reps):
        final f = FitStore.instance;
        final before = f.sets.length;
        f.logSet(app, ex.key, kg, reps);
        close();
        if (f.sets.length > before) {
          final idx = f.sets.length - 1;
          OToast.instance.show('Satz gespeichert · ${ex.name}', undo: () => f.deleteSet(idx));
        }
      case TaskIntent t:
        phase = DictPhase.saving;
        notifyListeners();
        final r = await NotionStore.instance.createTask(
            name: t.name, energy: t.energy, effort: t.effort, area: t.area, due: t.due);
        final id = r.id;
        if (id == null) {
          phase = DictPhase.confirm;
          error = r.err ?? 'Speichern fehlgeschlagen';
          notifyListeners();
          return;
        }
        close();
        OToast.instance.show('Aufgabe angelegt · in Notion', undo: () => NotionStore.instance.trashTask(id));
    }
    HapticFeedback.mediumImpact();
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

  @override
  Widget build(BuildContext context) {
    final d = DictStore.instance;
    d.cfg = Provider.of<CoachConfig>(context, listen: false);
    return ListenableBuilder(
      listenable: d,
      builder: (context, _) {
        final listening = d.phase == DictPhase.listening;
        final busy = d.phase == DictPhase.thinking || d.phase == DictPhase.saving;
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
          child: Glass(
            radius: 28,
            blur: 30,
            color: const Color(0xCC1E1E22), // rgba(30,30,34,0.8)
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  if (listening || busy) ...[
                    const Dot(O.ink),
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
                      builder: (_, __) => CustomPaint(painter: _WavePainter(_wave.value, d.level)),
                    ),
                  ),
                if (d.text.trim().isNotEmpty) ...[
                  if (listening) const SizedBox(height: 10),
                  Text('„${d.text.trim()}“',
                      style: const TextStyle(fontSize: 15, height: 1.35, color: O.ink)),
                ],
                if (d.phase == DictPhase.confirm || d.phase == DictPhase.saving) ...[
                  const SizedBox(height: 10),
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Padding(
                      padding: EdgeInsets.only(top: 1),
                      child: Icon(Icons.arrow_forward_rounded, size: 16, color: O.ink3),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                        child: Text(d.intent?.label ?? '',
                            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: O.ink))),
                  ]),
                ],
                const SizedBox(height: 10),
                Text(
                  d.error ??
                      switch (d.phase) {
                        DictPhase.listening =>
                          'Sag einfach, was du eintragen willst, zum Beispiel eine neue Aufgabe, einen Satz im Training oder dein Gewicht.',
                        DictPhase.failed =>
                          'Daraus wird nichts gespeichert. Zum Beispiel: „Aufgabe Bericht schreiben morgen“, „Bankdrücken 60 Kilo 8 Wiederholungen“ oder „Gewicht 78,4 Kilo“.',
                        DictPhase.confirm => 'Tipp auf „Speichern“, um es einzutragen.',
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
                      DictPhase.confirm || DictPhase.saving => OButton('Speichern',
                          height: 44, onTap: busy ? null : () => d.save(context.read<AppState>())),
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
}

/// 28 bars like the mockup; their height follows the voice level.
class _WavePainter extends CustomPainter {
  final double t, level;
  _WavePainter(this.t, this.level);
  @override
  void paint(Canvas canvas, Size size) {
    const n = 28, w = 3.0, gap = 3.0;
    final total = n * w + (n - 1) * gap;
    var x = (size.width - total) / 2;
    final p = Paint()..color = O.ink;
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
