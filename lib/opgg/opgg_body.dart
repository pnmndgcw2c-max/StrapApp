// Körper (Paket 5b): Wert-Chips, Eintragen mit − / +, eigene Werte,
// Werte-Liste mit Veränderung, Woche/Monat.
//
// OpenStrap keeps no history of typed body values (only the profile weight
// and imported scale weighings), so the entries live here (Prefs) with a copy
// in Notion ("Körperwerte", one row per entry — Jonas, 30.11.). A weight
// entry also becomes OpenStrap's profile weight (Jonas, 30.11.), the same
// `updateProfile({'weight_kg': …})` OpenStrap's own profile screen uses.

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../state/app_state.dart';
import '../state/prefs.dart';
import 'opgg_charts.dart';
import 'opgg_data.dart';
import 'opgg_style.dart';
import 'opgg_sync.dart';
import 'opgg_toast.dart';

class BodyMetric {
  final String id, name, unit;
  final double step;
  const BodyMetric(this.id, this.name, this.unit, this.step);
  int get dec => step < 1 ? 1 : 0;
  Map<String, Object?> toJson() => {'id': id, 'n': name, 'u': unit, 's': step};
  static BodyMetric fromJson(Map j) =>
      BodyMetric('${j['id']}', '${j['n']}', '${j['u']}', (j['s'] as num?)?.toDouble() ?? 0.1);
}

class BodyEntry {
  final String id;
  final double v;
  final int t;
  const BodyEntry(this.id, this.v, this.t);
  DateTime get at => DateTime.fromMillisecondsSinceEpoch(t);
  Map<String, Object?> toJson() => {'id': id, 'v': v, 't': t};
  static BodyEntry fromJson(Map j) =>
      BodyEntry('${j['id']}', (j['v'] as num).toDouble(), (j['t'] as num).toInt());
}

/// Gewicht, Körperfett, Taille as in the mockup; more can be added.
const kBodyDefaults = [
  BodyMetric('w', 'Gewicht', 'kg', 0.1),
  BodyMetric('kfa', 'Körperfett', '%', 0.1),
  BodyMetric('waist', 'Taille', 'cm', 0.5),
];

bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

class BodyStore extends ChangeNotifier {
  BodyStore._() {
    _load();
  }
  static final BodyStore instance = BodyStore._();

  static const _kMetrics = 'opgg_body_metrics', _kEntries = 'opgg_body_entries', _kSel = 'opgg_body_sel',
      _kProfileSeen = 'opgg_body_profile_kg';

  List<BodyMetric> metrics = [...kBodyDefaults];
  Map<String, List<BodyEntry>> entries = {}; // metric id → oldest first
  String sel = 'w';
  final Map<String, double> draft = {};

  void _load() {
    try {
      final m = jsonDecode(Prefs.getString(_kMetrics, ''));
      if (m is List && m.isNotEmpty) metrics = [for (final x in m) if (x is Map) BodyMetric.fromJson(x)];
    } catch (_) {}
    try {
      final e = jsonDecode(Prefs.getString(_kEntries, '{}')) as Map;
      entries = {
        for (final kv in e.entries)
          '${kv.key}': [for (final x in (kv.value as List)) if (x is Map) BodyEntry.fromJson(x)]
      };
    } catch (_) {}
    sel = Prefs.getString(_kSel, 'w');
    if (!metrics.any((m) => m.id == sel)) sel = metrics.first.id;
  }

  void _save() {
    Prefs.setString(_kMetrics, jsonEncode([for (final m in metrics) m.toJson()]));
    Prefs.setString(_kEntries,
        jsonEncode({for (final kv in entries.entries) kv.key: [for (final e in kv.value) e.toJson()]}));
    Prefs.setString(_kSel, sel);
  }

  BodyMetric get cur => metrics.firstWhere((m) => m.id == sel, orElse: () => metrics.first);
  BodyEntry? lastOf(String id) => entries[id]?.lastOrNull;

  /// The newest entry at least 6 days older than the last one ("zur Vorwoche").
  BodyEntry? weekBefore(String id) {
    final l = entries[id];
    final last = l?.lastOrNull;
    if (l == null || last == null) return null;
    final limit = last.t - const Duration(days: 6).inMilliseconds;
    for (final e in l.reversed) {
      if (e.t <= limit) return e;
    }
    return null;
  }

  /// Value of the last entry on [day], or null.
  double? onDay(String id, DateTime day) {
    for (final e in (entries[id] ?? const <BodyEntry>[]).reversed) {
      if (_sameDay(e.at, day)) return e.v;
    }
    return null;
  }

  void pick(String id) {
    sel = id;
    _save();
    notifyListeners();
  }

  void setDraft(double v) {
    draft[sel] = v;
    notifyListeners();
  }

  /// The OpenStrap profile weight OPGG last saw or wrote ("" = never).
  double? get _profileSeen => double.tryParse(Prefs.getString(_kProfileSeen, ''));
  set _profileSeen(double? v) => Prefs.setString(_kProfileSeen, v == null ? '' : '$v');

  /// F18: the profile weight changed outside the Körper tab (OpenStrap's
  /// profile form, later the OPGG profile page) → it becomes today's
  /// Gewicht entry, so both show the same value. Only real profile values
  /// (25–350 kg); nothing happens when the profile is empty or unchanged.
  void adoptProfile(num? kg) {
    if (kg == null || kg < 25 || kg > 350) return;
    final v = (kg * 10).round() / 10;
    final seen = _profileSeen;
    if (seen != null && (seen - v).abs() < 0.05) return;
    _profileSeen = v;
    final last = lastOf('w')?.v;
    if (last != null && (last - v).abs() < 0.05) return;
    // First run without a stored profile value and no own entries: the
    // Körper tab already starts at the profile weight, nothing to add.
    if (seen == null && last == null) return;
    final m = metrics.firstWhere((x) => x.id == 'w', orElse: () => kBodyDefaults.first);
    _record(m, v);
    notifyListeners();
  }

  /// Puts [v] in as today's entry of [m] (replacing one from today) and
  /// queues it for Notion. Returns the entry, the replaced one and the queue id.
  ({BodyEntry e, BodyEntry? today, String? uid}) _record(BodyMetric m, double v) {
    final list = [...?entries[m.id]];
    final today = list.isNotEmpty && _sameDay(list.last.at, DateTime.now()) ? list.last : null;
    final e = BodyEntry(today?.id ?? 'b${DateTime.now().microsecondsSinceEpoch}', v,
        DateTime.now().millisecondsSinceEpoch);
    if (today != null) list.removeLast();
    list.add(e);
    entries = {...entries, m.id: list};
    draft.remove(m.id);
    _save();
    final uid = NotionStore.instance.queueBody(entryId: e.id, metric: m.name, value: v, unit: m.unit, at: e.at);
    return (e: e, today: today, uid: uid);
  }

  /// F19: entries Notion has not got yet (saved without a connection, or a
  /// write that never went out), as queue ops — the sync sends them along.
  /// Last 62 days; values hidden from the list have no name and stay out.
  List<Map<String, dynamic>> forNotion() {
    final since = DateTime.now().subtract(const Duration(days: 62)).millisecondsSinceEpoch;
    return [
      for (final m in metrics)
        for (final e in entries[m.id] ?? const <BodyEntry>[])
          if (e.t >= since)
            {'op': 'body', 'eid': e.id, 'm': m.name, 'v': e.v, 'u': m.unit, 't': e.t},
    ];
  }

  /// Saves [v] for the selected value. An entry from today is replaced
  /// ("Eintrag aktualisieren", as in the mockup). Returns an undo callback.
  VoidCallback save(AppState app, double v) {
    final m = cur;
    final rec = _record(m, v);
    final e = rec.e, today = rec.today, uid = rec.uid;
    notifyListeners();
    // Gewicht → OpenStrap profile weight (Jonas, 30.11.), only in a range a
    // person can weigh; the previous value comes back on "Rückgängig".
    final prevKg = app.user?['weight_kg'] as num?;
    final setsProfile = m.id == 'w' && m.unit == 'kg' && v >= 25 && v <= 350;
    if (setsProfile) {
      _profileSeen = v;
      app.updateProfile({'weight_kg': v}).catchError((_) => <String, dynamic>{});
    }
    return () {
      final l = [...?entries[m.id]]..removeWhere((x) => x.id == e.id);
      if (today != null) l.add(today);
      entries = {...entries, m.id: l};
      _save();
      if (uid != null) NotionStore.instance.dropOp(uid);
      if (setsProfile) {
        _profileSeen = prevKg?.toDouble();
        app.updateProfile({'weight_kg': prevKg}).catchError((_) => <String, dynamic>{});
      }
      notifyListeners();
    };
  }

  bool addMetric(String name, String unit) {
    final n = name.trim();
    if (n.isEmpty || metrics.any((m) => m.name.toLowerCase() == n.toLowerCase())) return false;
    final u = unit.trim().isEmpty ? 'cm' : unit.trim();
    final m = BodyMetric('k${DateTime.now().millisecondsSinceEpoch}', n, u, u == 'cm' ? 0.5 : 0.1);
    metrics = [...metrics, m];
    sel = m.id;
    _save();
    notifyListeners();
    return true;
  }

  /// Hides a value from the list. Its entries (and the Notion rows) stay.
  void removeMetric(String id) {
    if (id == 'w') return;
    metrics = [for (final m in metrics) if (m.id != id) m];
    if (sel == id) sel = metrics.first.id;
    _save();
    notifyListeners();
  }
}

String _fmt(double v, BodyMetric m) => de(v, m.dec);

String _when(BodyEntry? e) {
  if (e == null) return 'noch kein Eintrag';
  final now = DateTime.now();
  final d = DateTime(now.year, now.month, now.day).difference(DateTime(e.at.year, e.at.month, e.at.day)).inDays;
  return d == 0 ? 'heute ${hhmm(e.at)}' : d == 1 ? 'gestern' : 'vor $d Tagen';
}

// ── Heute ────────────────────────────────────────────────────────────────────

class BodyToday extends StatefulWidget {
  const BodyToday({super.key});
  @override
  State<BodyToday> createState() => _BodyTodayState();
}

class _BodyTodayState extends State<BodyToday> {
  final _name = TextEditingController();
  final _unit = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _unit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    return ListenableBuilder(
      listenable: Listenable.merge([BodyStore.instance, NotionStore.instance]),
      builder: (context, _) {
        final b = BodyStore.instance;
        final m = b.cur;
        final last = b.lastOf(m.id);
        // Start value: draft, else last entry; a value never entered starts
        // at the profile weight for Gewicht, else empty ("—") until + / −.
        final profileKg = (app.user?['weight_kg'] as num?)?.toDouble();
        final draft = b.draft[m.id] ?? last?.v ?? (m.id == 'w' ? profileKg : null);
        final delta = draft == null || last == null ? null : draft - last.v;
        final sub = last == null
            ? 'Erster Eintrag'
            : delta!.abs() < 1e-9
                ? 'Wie zuletzt (${_when(last)})'
                : '${delta > 0 ? '+' : '−'}${de(delta.abs(), m.dec)} ${m.unit} zum letzten Eintrag';
        final todayEntry = last != null && _sameDay(last.at, DateTime.now());
        double round(double v) => (v / m.step).round() * m.step;
        return ListView(
          padding: pagePad(context),
          children: [
            // Chips
            SizedBox(
              height: 36,
              child: ListView(scrollDirection: Axis.horizontal, children: [
                for (final x in b.metrics)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: GestureDetector(
                      onTap: () => b.pick(x.id),
                      onLongPress: x.id == 'w' ? null : () => _remove(x),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                            color: x.id == m.id ? O.ink : O.pill, borderRadius: BorderRadius.circular(999)),
                        child: Text(x.name,
                            style: TextStyle(fontSize: 13, color: x.id == m.id ? O.bg : O.ink2)),
                      ),
                    ),
                  ),
              ]),
            ),
            const SizedBox(height: 10),
            // Eintragen
            Container(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              decoration: wellDeco(),
              child: Column(children: [
                Text(m.name.toUpperCase(), style: O.label),
                const SizedBox(height: 12),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  _RoundBtn(Icons.remove, '${m.name} weniger',
                      draft == null || draft - m.step < 0 ? null : () => b.setDraft(round(draft - m.step))),
                  const SizedBox(width: 18),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 130),
                    child: Text.rich(
                      TextSpan(children: [
                        TextSpan(
                            text: draft == null ? '—' : _fmt(draft, m),
                            style: const TextStyle(
                                fontSize: 48, fontWeight: FontWeight.w200, color: O.ink, fontFeatures: O.tabular)),
                        TextSpan(text: ' ${m.unit}', style: const TextStyle(fontSize: 16, color: O.ink3)),
                      ]),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  const SizedBox(width: 18),
                  _RoundBtn(Icons.add, '${m.name} mehr', () => b.setDraft(round((draft ?? 0) + m.step))),
                ]),
                const SizedBox(height: 8),
                Text(sub, style: O.small),
                const SizedBox(height: 14),
                OButton(todayEntry ? 'Eintrag aktualisieren' : 'Eintragen',
                    height: 50,
                    onTap: draft == null
                        ? null
                        : () {
                            HapticFeedback.mediumImpact();
                            final undo = b.save(app, draft);
                            OToast.instance.show(
                                '${m.name} eingetragen${NotionStore.instance.configured ? ' · an Notion' : ''}',
                                undo: undo);
                          }),
              ]),
            ),
            const SizedBox(height: 24),
            const SectionHead('Werte'),
            const SizedBox(height: 10),
            Container(
              decoration: tileDeco(),
              child: Column(children: [
                for (var i = 0; i < b.metrics.length; i++) ...[
                  if (i > 0) const Divider(height: 1, thickness: 1, color: O.line, indent: 14),
                  _row(b, b.metrics[i]),
                ],
                const Divider(height: 1, thickness: 1, color: O.line),
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Row(children: [
                    Expanded(child: _field(_name, 'Neuer Wert, z. B. Oberarm', 24)),
                    const SizedBox(width: 6),
                    SizedBox(width: 64, child: _field(_unit, 'cm', 6)),
                    const SizedBox(width: 6),
                    SizedBox(width: 44, child: OButton('+', primary: false, height: 44, onTap: _add)),
                  ]),
                ),
              ]),
            ),
          ],
        );
      },
    );
  }

  Widget _row(BodyStore b, BodyMetric m) {
    final last = b.lastOf(m.id);
    final wk = b.weekBefore(m.id);
    final d = last == null || wk == null ? null : last.v - wk.v;
    final url = last == null ? null : NotionStore.instance.sessionUrl('body:${last.id}');
    return InkWell(
      onTap: () async {
        if (url != null) {
          await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
        } else {
          b.pick(m.id);
        }
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 11, 12, 11),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(m.name, style: O.body),
              const SizedBox(height: 2),
              Text(_when(last), style: O.small),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(last == null ? '—' : '${_fmt(last.v, m)} ${m.unit}',
                style: const TextStyle(fontSize: 15, color: O.ink, fontFeatures: O.tabular)),
            if (d != null) ...[
              const SizedBox(height: 2),
              Text('${d >= 0 ? '+' : '−'}${de(d.abs(), m.dec)} ${m.unit} · 7 Tage',
                  style: const TextStyle(fontSize: 11, color: O.ink3)),
            ],
          ]),
          const SizedBox(width: 8),
          Icon(url != null ? Icons.north_east : Icons.chevron_right, size: 14, color: O.ink3),
        ]),
      ),
    );
  }

  Widget _field(TextEditingController c, String hint, int max) => TextField(
        controller: c,
        maxLength: max,
        style: const TextStyle(color: O.ink, fontSize: 14),
        cursorColor: O.ink,
        onSubmitted: (_) => _add(),
        decoration: InputDecoration(
          counterText: '',
          isDense: true,
          hintText: hint,
          hintStyle: const TextStyle(color: O.ink3, fontSize: 13),
          filled: true,
          fillColor: O.well,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
        ),
      );

  void _add() {
    if (BodyStore.instance.addMetric(_name.text, _unit.text)) {
      _name.clear();
      _unit.clear();
      FocusScope.of(context).unfocus();
    }
  }

  Future<void> _remove(BodyMetric m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: O.tile,
        title: Text('„${m.name}“ ausblenden?', style: const TextStyle(fontSize: 16, color: O.ink)),
        content: const Text('Der Wert verschwindet aus der Liste. Eingetragene Werte bleiben gespeichert, auch in Notion.',
            style: TextStyle(color: O.ink2)),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(d).pop(false),
              child: const Text('Abbrechen', style: TextStyle(color: O.ink3))),
          TextButton(
              onPressed: () => Navigator.of(d).pop(true),
              child: const Text('Ausblenden', style: TextStyle(color: O.red))),
        ],
      ),
    );
    if (ok == true) BodyStore.instance.removeMetric(m.id);
  }
}

class _RoundBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  const _RoundBtn(this.icon, this.label, this.onTap);
  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            width: 48,
            height: 48,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                  begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [O.raised, O.raised2]),
            ),
            child: Icon(icon, size: 18, color: onTap == null ? O.ink3 : O.ink),
          ),
        ),
      );
}

// ── Woche / Monat ────────────────────────────────────────────────────────────

class BodyPeriod extends StatelessWidget {
  final int n;
  final OpggDay day;
  const BodyPeriod({super.key, required this.n, required this.day});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: BodyStore.instance,
        builder: (context, _) {
          final b = BodyStore.instance;
          final days = lastDays(n);
          List<double?> vals(String id) => [for (final d in days) b.onDay(id, d)];
          final w = vals('w');
          final wv = w.whereType<double>().toList();
          final ch = wv.length > 1 ? wv.last - wv.first : null;
          final shown = [
            for (final m in b.metrics)
              if (m.id == 'w' || vals(m.id).any((v) => v != null)) m
          ];
          TrendSpec spec(BodyMetric m, List<double?> v) {
            final xs = v.whereType<double>();
            // Bars start just below the lowest value, so small changes show.
            final lo = xs.isEmpty ? null : math.max(0.0, xs.reduce(math.min) - m.step * 10);
            return TrendSpec('body_${m.id}', m.name, m.unit, dec: m.dec, min: lo);
          }

          return ListView(
            padding: pagePad(context),
            children: [
              SectionHead(n == 7 ? 'Letzte 7 Tage' : 'Letzte 30 Tage',
                  hint: '${wdDm(days.first)} – ${wdDm(days.last)}'),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                    child: SumTile(
                        'Gewicht',
                        ch == null ? '--' : '${ch >= 0 ? '+' : '−'}${de(ch.abs(), 1)} kg',
                        ch == null ? 'braucht zwei Einträge' : 'im Zeitraum',
                        height: 118)),
                const SizedBox(width: 8),
                Expanded(
                    child: SumTile('Gewogen', '${wv.length} / ${days.length}', 'Tage mit Eintrag',
                        bar: wv.length / days.length, height: 118)),
              ]),
              for (final m in shown) ...[
                const SizedBox(height: 12),
                TrendCard(spec: spec(m, vals(m.id)), days: days, values: vals(m.id), emptyNote: 'noch keine Einträge'),
              ],
              const SizedBox(height: 12),
              TrendCard(
                  spec: const TrendSpec('resting_hr', 'Ruhepuls', 'bpm', min: 35),
                  days: days,
                  values: valuesFor(day, const TrendSpec('resting_hr', 'Ruhepuls', 'bpm'), days),
                  emptyNote: 'kommt vom Band, sobald Nächte ausgewertet sind'),
            ],
          );
        },
      );
}
