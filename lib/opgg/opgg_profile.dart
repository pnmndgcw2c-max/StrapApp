// OPGG profile page (Paket 7b): opens from the round profile button at the
// top left, full screen on Milchglas. Shows OpenStrap's own profile (name,
// age, height, weight, sex — the one source calories and strain use too),
// when the band was first seen, and how far the learning is (sleep need,
// recovery baseline). "Profil bearbeiten" writes back through
// AppState.updateProfile. Missing values stay "—".

import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../data/db.dart' show LocalDb;
import '../models/metric.dart' show baselineCountsFromNote;
import '../state/app_state.dart';
import 'opgg_body.dart';
import 'opgg_data.dart';
import 'opgg_style.dart';
import 'opgg_sync.dart' show NotionStore;
import 'opgg_toast.dart';

class ProfilePage extends StatefulWidget {
  final OpggDay? day;
  final VoidCallback onClose;
  const ProfilePage({super.key, required this.day, required this.onClose});
  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  bool _edit = false;
  DateTime? _since; // band first seen (OpenStrap's device table)

  // edit drafts
  final _name = TextEditingController();
  int? _age;
  int? _height;
  double? _weight;
  String? _sex;
  int? _tpw;

  @override
  void initState() {
    super.initState();
    LocalDb.deviceRow().then((r) {
      final s = (r?['first_seen'] as num?)?.toInt();
      if (mounted && s != null && s > 0) {
        setState(() => _since = DateTime.fromMillisecondsSinceEpoch(s * 1000));
      }
    }).catchError((_) {});
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  /// Weight shown: the Körper tab's newest Gewicht (it and the profile are
  /// kept in step), else the profile value.
  double? _kg(AppState app) =>
      BodyStore.instance.lastOf('w')?.v ?? (app.user?['weight_kg'] as num?)?.toDouble();

  void _startEdit(AppState app) {
    final u = app.user ?? const {};
    _name.text = '${u['name'] ?? ''}';
    _age = (u['age'] as num?)?.round();
    _height = (u['height_cm'] as num?)?.round();
    final w = _kg(app);
    _weight = w == null ? null : (w * 10).round() / 10;
    _sex = (u['sex'] as String?)?.toLowerCase();
    _tpw = NotionStore.instance.trainingsPerWeek?.round();
    setState(() => _edit = true);
  }

  Future<void> _saveEdit(AppState app) async {
    final fields = <String, dynamic>{
      'name': _name.text.trim().isEmpty ? null : _name.text.trim(),
      'age': _age,
      'height_cm': _height,
      'weight_kg': _weight,
      'sex': _sex,
    };
    final u = app.user ?? const <String, dynamic>{};
    final old = <String, dynamic>{
      'name': u['name'], 'age': u['age'], 'height_cm': u['height_cm'], 'weight_kg': u['weight_kg'], 'sex': u['sex'],
    };
    final n = NotionStore.instance;
    try {
      await app.updateProfile(fields);
      // The weight becomes today's Gewicht entry (same as F18).
      final undoKg = BodyStore.instance.adoptProfile(_weight);
      // Paket 10: "Trainings pro Woche" goes to Notion "Profil" too.
      final undoTpw = _tpw == n.trainingsPerWeek?.round() ? null : n.setTrainingsPerWeek(_tpw);
      if (!mounted) return;
      setState(() => _edit = false);
      // Paket 10: like every write – "wird gespeichert", 10 s Rückgängig.
      OToast.instance.show('Profil gespeichert${n.configured ? ' · an Notion' : ''}', undo: () {
        undoKg?.call();
        undoTpw?.call();
        BodyStore.instance.expectProfileWeight(old['weight_kg'] as num?);
        // The shell sees the old profile again; its held change replaces the
        // one waiting, so Notion keeps the values it had.
        app.updateProfile(old).catchError((_) => <String, dynamic>{});
      });
    } catch (_) {
      OToast.instance.show('Profil nicht gespeichert');
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final top = MediaQuery.of(context).padding.top;
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: ColoredBox(
          color: const Color(0xC7161619), // rgba(22,22,25,0.78)
          child: ListView(
            padding: EdgeInsets.fromLTRB(16, top + 8, 16, 40),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 0, 4, 18),
                child: Row(children: [
                  Expanded(
                    child: Text(_edit ? 'Profil bearbeiten' : 'Profil',
                        style: const TextStyle(
                            fontSize: 34, fontWeight: FontWeight.w700, letterSpacing: -0.5, color: O.ink)),
                  ),
                  _pill(_edit ? 'Abbrechen' : 'Fertig',
                      _edit ? () => setState(() => _edit = false) : widget.onClose),
                ]),
              ),
              ...(_edit ? _editor(app) : _view(app)),
            ],
          ),
        ),
      ),
    );
  }

  // ── view ────────────────────────────────────────────────────────────────

  List<Widget> _view(AppState app) {
    final u = app.user ?? const {};
    final name = '${u['name'] ?? ''}'.trim();
    final age = (u['age'] as num?)?.round();
    final height = (u['height_cm'] as num?)?.round();
    final kg = _kg(app);
    final d = widget.day;
    final band = !app.isPaired
        ? 'Kein Band gekoppelt'
        : 'WHOOP 4.0 · seit ${_since == null ? '—' : '${_since!.day}.${_since!.month}.${_since!.year}'} gekoppelt';
    return [
      _card(
        padding: const EdgeInsets.fromLTRB(18, 16, 14, 16),
        child: Row(children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: const Color(0x1AFFFFFF),
              border: Border.all(color: const Color(0x1FFFFFFF)),
            ),
            alignment: Alignment.center,
            child: name.isEmpty
                ? const Icon(Icons.person_outline_rounded, size: 24, color: O.ink)
                : Text(name.characters.first.toUpperCase(),
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: O.ink)),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name.isEmpty ? '—' : name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600, color: O.ink)),
              const SizedBox(height: 3),
              Text(band, style: const TextStyle(fontSize: 13, color: Color(0xFFA1A1A6))),
            ]),
          ),
          Semantics(
            button: true,
            label: 'Profil bearbeiten',
            child: GestureDetector(
              onTap: () => _startEdit(app),
              child: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0x14FFFFFF),
                  border: Border.all(color: const Color(0x17FFFFFF)),
                ),
                child: const Icon(Icons.edit_outlined, size: 17, color: O.ink),
              ),
            ),
          ),
        ]),
      ),
      _head('KÖRPERDATEN'),
      Row(children: [
        Expanded(child: _tile('Alter', age?.toString(), null)),
        const SizedBox(width: 12),
        Expanded(child: _tile('Größe', height?.toString(), 'cm')),
        const SizedBox(width: 12),
        Expanded(child: _tile('Gewicht', kg == null ? null : de(kg, 1), 'kg')),
      ]),
      _head('ZIELE & LERNSTAND'),
      _card(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 2),
        child: Column(children: [
          _line('Schlafziel', _sleepGoal(d), first: true),
          _line('Trainings pro Woche', NotionStore.instance.trainingsPerWeek == null ? '—' : de(NotionStore.instance.trainingsPerWeek!, 0)),
          _line('Recovery', _recovery(d)),
        ]),
      ),
    ];
  }

  /// "8 h · bis Bedarf gelernt" until OpenStrap has learned the sleep need.
  static String _sleepGoal(OpggDay? d) {
    if (d == null) return '—';
    final need = d.today.sleepNeed.value?.toDouble();
    return need == null ? '8 h · bis Bedarf gelernt' : '${hMin(need)} · gelernt';
  }

  /// Recovery needs about 14 nights of baseline (OpenStrap readiness).
  static String _recovery(OpggDay? d) {
    if (d == null) return '—';
    final c = baselineCountsFromNote(d.today.readiness.note);
    if (c != null) return 'lernt noch · ${c.have}/${c.need} Nächte';
    if (d.today.readiness.value != null || d.recent('recovery', maxAgeDays: 7) != null) return 'gelernt';
    return '—';
  }

  // ── edit ────────────────────────────────────────────────────────────────

  List<Widget> _editor(AppState app) => [
        _head('NAME'),
        _card(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: TextField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            style: const TextStyle(fontSize: 16, color: O.ink),
            cursorColor: O.ink,
            decoration: const InputDecoration(
                border: InputBorder.none,
                hintText: 'Name',
                hintStyle: TextStyle(color: O.ink3)),
          ),
        ),
        _head('KÖRPERDATEN'),
        _stepper('Alter', _age?.toDouble(), 'Jahre', 1, 10, 100, 30,
            (v) => setState(() => _age = v.round())),
        const SizedBox(height: 10),
        _stepper('Größe', _height?.toDouble(), 'cm', 1, 120, 230, 175,
            (v) => setState(() => _height = v.round())),
        const SizedBox(height: 10),
        _stepper('Gewicht', _weight, 'kg', 0.1, 25, 350, 70,
            (v) => setState(() => _weight = (v * 10).round() / 10)),
        // Paket 10: "Trainings pro Woche" (Notion "Profil"), 0–14.
        _head('ZIELE'),
        _stepper('Trainings pro Woche', _tpw?.toDouble(), 'pro Woche', 1, 0, 14, 3,
            (v) => setState(() => _tpw = v.round())),
        _head('GESCHLECHT'),
        Row(children: [
          for (final (key, label) in const [('m', 'männlich'), ('f', 'weiblich'), ('other', 'keine Angabe')]) ...[
            if (key != 'm') const SizedBox(width: 8),
            Expanded(
              child: GestureDetector(
                onTap: () => setState(() => _sex = key),
                child: Container(
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _sex == key ? O.ink : const Color(0x0DFFFFFF),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: _sex == key ? O.ink : const Color(0x14FFFFFF)),
                  ),
                  child: Text(label,
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: _sex == key ? O.bg : O.ink)),
                ),
              ),
            ),
          ],
        ]),
        const SizedBox(height: 24),
        OButton('Speichern', onTap: () => _saveEdit(app), height: 50),
        const SizedBox(height: 8),
        const Text('Alter, Größe, Gewicht und Geschlecht nutzt OpenStrap auch für Kalorien und Belastung. '
            'Das Gewicht wird zusätzlich als heutiger Eintrag im Körper-Tab gespeichert.',
            style: O.small),
      ];

  /// − value + (as in the Körper tab). Empty values show "—"; the first
  /// tap starts at [start], so nothing is filled in before you touch it.
  Widget _stepper(String label, double? v, String unit, double step, double min, double max, double start,
      ValueChanged<double> on) {
    final dec = step < 1 ? 1 : 0;
    void bump(int dir) {
      HapticFeedback.selectionClick();
      final base = v ?? start;
      on((v == null ? base : base + dir * step).clamp(min, max).toDouble());
    }

    return _card(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      child: Row(children: [
        Expanded(child: Text(label, style: const TextStyle(fontSize: 14, color: O.ink2))),
        _round(Icons.remove_rounded, () => bump(-1)),
        SizedBox(
          width: 96,
          child: Text.rich(
              TextSpan(children: [
                TextSpan(text: v == null ? '—' : de(v, dec)),
                TextSpan(text: ' $unit', style: const TextStyle(fontSize: 12, color: O.ink3)),
              ]),
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 20, fontWeight: FontWeight.w500, color: O.ink, fontFeatures: O.tabular)),
        ),
        _round(Icons.add_rounded, () => bump(1)),
      ]),
    );
  }

  // ── pieces ──────────────────────────────────────────────────────────────

  Widget _round(IconData i, VoidCallback on) => GestureDetector(
        onTap: on,
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0x14FFFFFF),
            border: Border.all(color: const Color(0x17FFFFFF)),
          ),
          child: Icon(i, size: 20, color: O.ink),
        ),
      );

  Widget _pill(String label, VoidCallback on) => GestureDetector(
        onTap: on,
        child: Glass(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Center(
            widthFactor: 1,
            child: Text(label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: O.ink)),
          ),
        ),
      );

  Widget _head(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(6, 20, 6, 10),
        child: Text(t,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 1.2, color: O.ink3)),
      );

  Widget _card({required Widget child, EdgeInsets padding = EdgeInsets.zero}) => Container(
        padding: padding,
        decoration: BoxDecoration(
          color: const Color(0x0DFFFFFF),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: const Color(0x14FFFFFF)),
        ),
        child: child,
      );

  Widget _tile(String label, String? v, String? unit) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0x0DFFFFFF),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0x14FFFFFF)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(fontSize: 11, color: O.ink3)),
          const SizedBox(height: 8),
          Text.rich(
              TextSpan(children: [
                TextSpan(text: v ?? '—'),
                if (unit != null) TextSpan(text: ' $unit', style: const TextStyle(fontSize: 11, color: O.ink3)),
              ]),
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w500, color: O.ink)),
        ]),
      );

  Widget _line(String l, String v, {bool first = false}) => Container(
        constraints: const BoxConstraints(minHeight: 50),
        decoration: first
            ? null
            : const BoxDecoration(border: Border(top: BorderSide(color: Color(0x14FFFFFF)))),
        child: Row(children: [
          Text(l, style: const TextStyle(fontSize: 14, color: O.ink2)),
          const SizedBox(width: 12),
          Expanded(
              child: Text(v,
                  textAlign: TextAlign.right, style: const TextStyle(fontSize: 14, color: O.ink))),
        ]),
      );
}
