// OPGG Paket 30c: Delta's own first start, in place of OpenStrap's welcome,
// pairing and profile screens (mockup: Ausgaben/Design/2026-12-10_Erster-Start
// in the planning folder). Four steps: Begrüßung · Band koppeln · Profil ·
// Notion und KI (both optional). Only a fresh install sees it; lib/app.dart
// shows it instead of OpenStrap's onboarding while Delta is on.
//
// The engine decides as before: "Los geht's" records the new-user choice
// (AppState.chooseNewUser), pairing is PairPanel, the profile goes through
// AppState.updateProfile. [onSkipPairing] and [onDone] are wired by app.dart
// to OpenStrap's onboarding latches, so the gate lets the app through.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../coach/coach_config.dart';
import '../state/app_state.dart';
import 'opgg_ai.dart' show kAiPresets;
import 'opgg_body.dart' show BodyStore;
import 'opgg_pair.dart';
import 'opgg_style.dart';
import 'opgg_sync.dart' show NotionStore;

class OpggWelcome extends StatefulWidget {
  final VoidCallback onSkipPairing;
  final VoidCallback onDone;
  const OpggWelcome({super.key, required this.onSkipPairing, required this.onDone});
  @override
  State<OpggWelcome> createState() => _OpggWelcomeState();
}

class _OpggWelcomeState extends State<OpggWelcome> {
  int _step = 0; // 0 Begrüßung · 1 Band · 2 Profil · 3 Notion und KI

  // Profil
  final _name = TextEditingController();
  final _year = TextEditingController();
  final _height = TextEditingController();
  final _weight = TextEditingController();
  String? _sex;
  bool _saving = false;
  String? _profileErr;

  // Notion und KI
  final _notionKey = TextEditingController();
  bool _notionBusy = false;
  String? _notionMsg;
  bool _notionOk = false;
  int _aiPreset = 0;
  final _aiKey = TextEditingController();
  bool _aiBusy = false;
  String? _aiMsg;
  bool _aiOk = false;

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    // A band paired already (e.g. through a restore): start at the profile.
    if (app.isPaired) _step = 2;
    final u = app.user ?? const {};
    _name.text = '${u['name'] ?? ''}';
    final by = (u['birth_year'] as num?)?.round();
    if (by != null) _year.text = '$by';
    final h = (u['height_cm'] as num?)?.round();
    if (h != null) _height.text = '$h';
    final w = (u['weight_kg'] as num?)?.toDouble();
    if (w != null) _weight.text = de(w, 1);
    _sex = (u['sex'] as String?)?.toLowerCase();
  }

  @override
  void dispose() {
    for (final c in [_name, _year, _height, _weight, _notionKey, _aiKey]) {
      c.dispose();
    }
    super.dispose();
  }

  void _go(int step) {
    Buzz.pick();
    setState(() => _step = step);
  }

  // ── steps ──

  Future<void> _start() async {
    await context.read<AppState>().chooseNewUser();
    if (mounted) _go(context.read<AppState>().isPaired ? 2 : 1);
  }

  void _skipPairing() {
    widget.onSkipPairing();
    _go(2);
  }

  Future<void> _saveProfile() async {
    final now = DateTime.now().year;
    final yRaw = _year.text.trim();
    final hRaw = _height.text.trim();
    final wRaw = _weight.text.trim().replaceAll(',', '.');
    final y = yRaw.isEmpty ? null : int.tryParse(yRaw);
    final h = hRaw.isEmpty ? null : int.tryParse(hRaw);
    final w = wRaw.isEmpty ? null : double.tryParse(wRaw);
    String? err;
    if (yRaw.isNotEmpty && (y == null || y < now - 110 || y > now - 10)) err = 'Geburtsjahr prüfen';
    if (hRaw.isNotEmpty && (h == null || h < 100 || h > 250)) err = 'Größe in cm prüfen (100–250)';
    if (wRaw.isNotEmpty && (w == null || w < 25 || w > 350)) err = 'Gewicht in kg prüfen (25–350)';
    if (err != null) {
      Buzz.error();
      setState(() => _profileErr = err);
      return;
    }
    setState(() {
      _saving = true;
      _profileErr = null;
    });
    try {
      await context.read<AppState>().updateProfile({
        'name': _name.text.trim().isEmpty ? null : _name.text.trim(),
        // OpenStrap reckons in years of age; the birth year is kept beside it.
        // Without the birthday the age can be one year high until then.
        'birth_year': y,
        'age': y == null ? null : now - y,
        'height_cm': h,
        'weight_kg': w == null ? null : (w * 10).round() / 10,
        'sex': _sex,
      });
      if (w != null) BodyStore.instance.adoptProfile(w);
      if (mounted) _go(3);
    } catch (_) {
      if (mounted) setState(() => _profileErr = 'Profil nicht gespeichert. Nochmal versuchen.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _connectNotion() async {
    final key = _notionKey.text.trim();
    if (key.isEmpty) return;
    setState(() {
      _notionBusy = true;
      _notionMsg = null;
    });
    String? e;
    try {
      e = await NotionStore.instance.connect(key);
    } catch (_) {
      e = 'Verbinden fehlgeschlagen. Nochmal versuchen.';
    }
    if (!mounted) return;
    setState(() {
      _notionBusy = false;
      _notionOk = e == null;
      _notionMsg = e ?? 'Verbunden, die Tabellen werden angelegt.';
      if (e == null) _notionKey.clear();
    });
  }

  Future<void> _saveAi() async {
    final key = _aiKey.text.trim();
    if (key.isEmpty) return;
    final p = kAiPresets[_aiPreset];
    setState(() {
      _aiBusy = true;
      _aiMsg = null;
    });
    try {
      await context.read<CoachConfig>().save(
            baseUrl: p.base,
            model: p.model,
            apiKey: key,
            useApple: false,
            useChatGpt: false,
          );
      _aiKey.clear();
      _aiOk = true;
      _aiMsg = p.model.isEmpty
          ? 'Gespeichert. Das Modell danach in den Einstellungen wählen.'
          : 'Gespeichert (${p.model}). Testen geht in den Einstellungen.';
    } catch (_) {
      _aiOk = false;
      _aiMsg = 'Speichern fehlgeschlagen.';
    }
    if (mounted) setState(() => _aiBusy = false);
  }

  // ── layout ──

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.of(context).padding;
    return Scaffold(
      backgroundColor: O.black,
      resizeToAvoidBottomInset: true,
      body: Padding(
        padding: EdgeInsets.fromLTRB(20, pad.top + 14, 20, pad.bottom + 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _Dots(_step),
          const SizedBox(height: 18),
          Expanded(
            child: AnimatedSwitcher(
              duration: reducedMotion(context) ? Duration.zero : const Duration(milliseconds: 260),
              child: KeyedSubtree(key: ValueKey(_step), child: _page()),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _page() => switch (_step) {
        0 => _welcome(),
        1 => _band(),
        2 => _profile(),
        _ => _keys(),
      };

  Widget _title(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(t,
            style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700, letterSpacing: -0.5, color: O.ink)),
      );

  Widget _sub(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: Text(t, style: const TextStyle(fontSize: 15, height: 1.4, color: O.ink2)),
      );

  Widget _link(String t, VoidCallback onTap) => Press(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Center(child: Text(t, style: const TextStyle(fontSize: 15, color: O.ink3))),
        ),
      );

  Widget _welcome() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Spacer(),
        Center(
          child: Image.asset('assets/images/opgg_mark.png', width: 96, height: 96, excludeFromSemantics: true),
        ),
        const SizedBox(height: 26),
        const Text('Willkommen bei Delta',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700, letterSpacing: -0.5, color: O.ink)),
        const SizedBox(height: 8),
        const Text(
            'Deine App für das WHOOP-Band. Ohne Abo; die Daten bleiben auf deinem iPhone und in deinem Notion.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, height: 1.4, color: O.ink2)),
        const SizedBox(height: 22),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: tileDeco(),
          child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('In drei Schritten', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: O.ink)),
            SizedBox(height: 4),
            Text('Band koppeln · Profil · Notion und KI (freiwillig)', style: TextStyle(fontSize: 13, color: O.ink3)),
          ]),
        ),
        const Spacer(),
        OButton("Los geht's", accent: O.blue, onTap: _start),
      ]);

  Widget _band() => ListView(children: [
        _title('Band koppeln'),
        const SizedBox(height: 12),
        PairPanel(onPaired: () {
          Future<void>.delayed(const Duration(milliseconds: 900), () {
            if (mounted && _step == 1) _go(2);
          });
        }),
        _link('Später koppeln', _skipPairing),
      ]);

  Widget _profile() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          child: ListView(children: [
            _title('Über dich'),
            const Text(
                'Für Kalorien, Belastung und Pulszonen. Leer lassen geht, dann steht dort „—“ '
                'und die Werte, die es braucht, fehlen.',
                style: TextStyle(fontSize: 13, height: 1.4, color: O.ink3)),
            const SizedBox(height: 16),
            _field('Name', _name, hint: 'Vorname'),
            _field('Geburtsjahr', _year, hint: '—', number: true, maxLen: 4),
            _field('Größe', _height, hint: '—', unit: 'cm', number: true, maxLen: 3),
            _field('Gewicht', _weight, hint: '—', unit: 'kg', decimal: true, maxLen: 5),
            const SizedBox(height: 6),
            const Text('Geschlecht', style: TextStyle(fontSize: 13, color: O.ink3)),
            const SizedBox(height: 6),
            Row(children: [
              for (final (v, l) in const [('m', 'Mann'), ('f', 'Frau'), ('other', 'Keine Angabe')])
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(right: v == 'other' ? 0 : 6),
                    child: Semantics(
                      selected: _sex == v,
                      button: true,
                      label: l,
                      excludeSemantics: true,
                      child: Press(
                        onTap: () {
                          Buzz.pick();
                          setState(() => _sex = v);
                        },
                        child: Container(
                          height: 40,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                              color: _sex == v ? O.sel : O.tile, borderRadius: BorderRadius.circular(10)),
                          child: Text(l,
                              style: TextStyle(fontSize: 13, color: _sex == v ? O.ink : O.ink2)),
                        ),
                      ),
                    ),
                  ),
                ),
            ]),
            if (_sex == 'other')
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                    'OpenStrap rechnet Kalorien dann mit dem Mittel, die Belastung wie bei einem Mann.',
                    style: TextStyle(fontSize: 12, height: 1.4, color: O.ink3)),
              ),
            if (_profileErr != null) ...[
              const SizedBox(height: 12),
              Text(_profileErr!, style: const TextStyle(fontSize: 13, color: O.red)),
            ],
          ]),
        ),
        const SizedBox(height: 12),
        OButton(_saving ? 'Speichert …' : 'Weiter', accent: O.blue, onTap: _saving ? null : _saveProfile),
      ]);

  Widget _keys() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          child: ListView(children: [
            _title('Notion und KI'),
            _sub('Beides freiwillig und jederzeit in den Einstellungen nachholbar.'),
            _box([
              const Text('Notion', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: O.ink)),
              const SizedBox(height: 4),
              const Text(
                  'Interne Integration „Delta“ anlegen, eine leere Seite „Delta“ mit ihr verbinden, '
                  'dann den Schlüssel hier einfügen.',
                  style: TextStyle(fontSize: 13, height: 1.4, color: O.ink3)),
              const SizedBox(height: 10),
              _keyField(_notionKey, 'ntn_… oder secret_…'),
              if (_notionMsg != null) _msg(_notionMsg!, _notionOk),
              const SizedBox(height: 8),
              OButton(_notionBusy ? 'Verbinde …' : 'Verbinden',
                  primary: false, height: 44, onTap: _notionBusy || _notionOk ? null : _connectNotion),
            ]),
            const SizedBox(height: 12),
            _box([
              const Text('KI-Berichte', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: O.ink)),
              const SizedBox(height: 8),
              Seg(
                  labels: [for (final x in kAiPresets) x.label],
                  index: _aiPreset,
                  height: 36,
                  onPick: (i) => setState(() {
                        _aiPreset = i;
                        _aiMsg = null;
                        _aiOk = false;
                      })),
              const SizedBox(height: 8),
              _keyField(_aiKey, 'API-Schlüssel für ${kAiPresets[_aiPreset].label}'),
              if (_aiMsg != null) _msg(_aiMsg!, _aiOk),
              const SizedBox(height: 8),
              OButton(_aiBusy ? 'Speichert …' : 'Speichern',
                  primary: false, height: 44, onTap: _aiBusy || _aiOk ? null : _saveAi),
            ]),
            const SizedBox(height: 8),
            const Text('Die Schlüssel bleiben im Schlüsselbund dieses iPhones.',
                style: TextStyle(fontSize: 12, color: O.ink3)),
          ]),
        ),
        const SizedBox(height: 12),
        OButton('Fertig', accent: O.blue, onTap: () {
          Buzz.done();
          widget.onDone();
        }),
      ]);

  // ── building blocks ──

  Widget _box(List<Widget> children) => Container(
        padding: const EdgeInsets.all(14),
        decoration: tileDeco(),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
      );

  Widget _msg(String t, bool ok) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(t, style: TextStyle(fontSize: 13, color: ok ? O.green : O.red)),
      );

  InputDecoration _deco(String hint) => InputDecoration(
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        hintText: hint,
        hintStyle: const TextStyle(color: O.ink3, fontSize: 15),
        filled: true,
        fillColor: O.well,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      );

  Widget _keyField(TextEditingController c, String hint) => TextField(
        controller: c,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        style: const TextStyle(color: O.ink, fontSize: 15),
        cursorColor: O.ink,
        decoration: _deco(hint),
      );

  /// One profile row: label left, input right (like the mockup).
  Widget _field(String label, TextEditingController c,
          {String hint = '', String? unit, bool number = false, bool decimal = false, int? maxLen}) =>
      Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.only(left: 14, right: 10),
        height: 50,
        decoration: tileDeco(r: 12),
        child: Row(children: [
          Text(label, style: const TextStyle(fontSize: 15, color: O.ink)),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: c,
              textAlign: TextAlign.right,
              keyboardType: decimal
                  ? const TextInputType.numberWithOptions(decimal: true)
                  : number
                      ? TextInputType.number
                      : TextInputType.name,
              textCapitalization: number || decimal ? TextCapitalization.none : TextCapitalization.words,
              inputFormatters: [
                if (number) FilteringTextInputFormatter.digitsOnly,
                if (decimal) FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                if (maxLen != null) LengthLimitingTextInputFormatter(maxLen),
              ],
              style: const TextStyle(color: O.ink, fontSize: 15),
              cursorColor: O.ink,
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: hint,
                hintStyle: const TextStyle(color: O.ink3, fontSize: 15),
              ),
            ),
          ),
          if (unit != null) ...[
            const SizedBox(width: 6),
            Text(unit, style: const TextStyle(fontSize: 15, color: O.ink3)),
          ],
        ]),
      );
}

/// Step dots: the current one is a short bar (like the mockup).
class _Dots extends StatelessWidget {
  final int step;
  const _Dots(this.step);
  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Schritt ${step + 1} von 4',
        excludeSemantics: true,
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          for (var i = 0; i < 4; i++)
            AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: i == step ? 18 : 6,
              height: 6,
              decoration: BoxDecoration(
                  color: i == step ? O.ink : O.raised, borderRadius: BorderRadius.circular(3)),
            ),
        ]),
      );
}
