// Körper (Paket 5b): Wert-Chips, Eintragen mit − / +, eigene Werte,
// Werte-Liste mit Veränderung, Woche/Monat.
//
// OpenStrap keeps no history of typed body values (only the profile weight
// and imported scale weighings), so the entries live here (Prefs) with a copy
// in Notion ("Körperwerte", one row per entry — Jonas, 30.11.). A weight
// entry also becomes OpenStrap's profile weight (Jonas, 30.11.), the same
// `updateProfile({'weight_kg': …})` OpenStrap's own profile screen uses.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../state/app_state.dart';
import '../state/prefs.dart';
import 'opgg_charts.dart';
import 'opgg_data.dart';
import 'opgg_overview.dart' show VitalsToday;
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
    final n = NotionStore.instance;
    // F21: always Gewicht, Körperfett, Taille and every own value that has
    // entries – never just the chips shown right now.
    n.metricsSeed = () {
      final out = <MetricSeed>[];
      for (final m in [...kBodyDefaults, ...metrics.where((m) => entries[m.id]?.isNotEmpty ?? false)]) {
        if (out.any((x) => x.name.toLowerCase() == m.name.toLowerCase())) continue;
        out.add((name: m.name, unit: m.unit, step: m.step));
      }
      return out;
    };
    n.addListener(_syncChips);
  }

  int _chipStamp = -1;

  /// Paket 9: the chips come from Notion "Messwerte" (order by "Reihenfolge"),
  /// plus own values that wait for the sync. Entries keep their metric id,
  /// found by name; without "Messwerte" the app's own list stays.
  void _syncChips() {
    final n = NotionStore.instance;
    final pend = [for (final o in n.pendingOps('metric_add')) o];
    final stamp = n.mirrorStamp * 1000 + pend.length;
    if (stamp == _chipStamp) return;
    _chipStamp = stamp;
    // F21: follow "Messwerte" only once the app's own values are all there;
    // before that the half-copied table would shrink the chips (b36: only
    // Gewicht was left, and only Gewicht was copied).
    if (!n.configured || !n.metricsSeeded) return;
    // F21: an empty "Messwerte" (read whole at least once) means no chips –
    // Notion wins. Values entered stay stored.
    final empty = n.mMetrics.rows.isEmpty && pend.isEmpty;
    if (empty != none && (n.mMetrics.lastFull > 0 || !empty)) {
      none = empty;
      notifyListeners();
    }
    if (n.mMetrics.rows.isEmpty) return;
    final rows = [...n.mMetrics.rows]
      ..sort((a, b) => (a.n('Reihenfolge') ?? 999).compareTo(b.n('Reihenfolge') ?? 999));
    final out = <BodyMetric>[];
    BodyMetric? byName(String name) {
      for (final m in [...metrics, ...kBodyDefaults]) {
        if (m.name.toLowerCase() == name.toLowerCase()) return m;
      }
      return null;
    }

    for (final r in rows) {
      final name = r.s('Name');
      if (name == null || out.any((m) => m.name.toLowerCase() == name.toLowerCase())) continue;
      final old = byName(name);
      final unit = r.s('Einheit') ?? old?.unit ?? '';
      final step = r.n('Schrittweite')?.toDouble() ?? old?.step ?? (unit == 'cm' ? 0.5 : 0.1);
      out.add(BodyMetric(old?.id ?? 'm${r.id.replaceAll('-', '')}', name, unit, step <= 0 ? 0.1 : step));
    }
    for (final o in pend) {
      final name = '${o['name']}';
      if (out.any((m) => m.name.toLowerCase() == name.toLowerCase())) continue;
      final old = byName(name);
      out.add(old ?? BodyMetric('k${name.hashCode.abs()}', name, '${o['unit']}', (o['step'] as num?)?.toDouble() ?? 0.1));
    }
    if (out.isEmpty) return;
    if (jsonEncode([for (final m in out) m.toJson()]) == jsonEncode([for (final m in metrics) m.toJson()])) return;
    metrics = out;
    if (!metrics.any((m) => m.id == sel)) sel = metrics.first.id;
    _save();
    notifyListeners();
  }
  static final BodyStore instance = BodyStore._();

  static const _kMetrics = 'opgg_body_metrics', _kEntries = 'opgg_body_entries', _kSel = 'opgg_body_sel',
      _kProfileSeen = 'opgg_body_profile_kg';

  List<BodyMetric> metrics = [...kBodyDefaults];

  /// F21: "Messwerte" in Notion is empty → the Körper tab shows no chips.
  bool none = false;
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
    // Paket 8a: hiding is gone — default values hidden earlier come back.
    for (final d in kBodyDefaults) {
      if (!metrics.any((m) => m.id == d.id)) metrics = [...metrics, d];
    }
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
  /// Returns an undo (Paket 10) when an entry was made, else null.
  VoidCallback? adoptProfile(num? kg) {
    if (kg == null || kg < 25 || kg > 350) return null;
    final v = (kg * 10).round() / 10;
    final seen = _profileSeen;
    if (seen != null && (seen - v).abs() < 0.05) return null;
    _profileSeen = v;
    final last = lastOf('w')?.v;
    if (last != null && (last - v).abs() < 0.05) return null;
    // First run without a stored profile value and no own entries: the
    // Körper tab already starts at the profile weight, nothing to add.
    if (seen == null && last == null) return null;
    final m = metrics.firstWhere((x) => x.id == 'w', orElse: () => kBodyDefaults.first);
    final rec = _record(m, v);
    notifyListeners();
    return () {
      final l = [...?entries[m.id]]..removeWhere((x) => x.id == rec.e.id);
      if (rec.today != null) l.add(rec.today!);
      entries = {...entries, m.id: l};
      _profileSeen = seen;
      _save();
      if (rec.uid != null) NotionStore.instance.dropOp(rec.uid!);
      notifyListeners();
    };
  }

  /// Paket 10: an undo puts the profile weight back; it must not become a
  /// new Gewicht entry.
  void expectProfileWeight(num? kg) => _profileSeen = kg == null ? null : (kg * 10).round() / 10;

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

  /// Paket 8b: Notion is the source. [rows] are all Körperwerte rows; entries
  /// in [keep] are still on their way to Notion and stay. Everything else in
  /// the app that Notion no longer has goes (deleted there = deleted here).
  /// Values Notion knows that the app does not (new name) become own values;
  /// an own value whose rows were all deleted in Notion goes too.
  void applyNotion(List<BodyRow> rows, Set<String> keep) {
    var ms = [...metrics];
    var n = 0;
    BodyMetric metricFor(String name, String unit) {
      for (final m in ms) {
        if (m.name.toLowerCase() == name.toLowerCase()) return m;
      }
      final u = unit.isEmpty ? 'cm' : unit;
      final m = BodyMetric('k${DateTime.now().microsecondsSinceEpoch}${n++}', name, u, u == 'cm' ? 0.5 : 0.1);
      ms = [...ms, m];
      return m;
    }

    final next = <String, List<BodyEntry>>{};
    for (final r in rows) {
      (next[metricFor(r.metric, r.unit).id] ??= []).add(BodyEntry(r.eid, r.v, r.t));
    }
    for (final kv in entries.entries) {
      for (final e in kv.value) {
        if (keep.contains(e.id) && !(next[kv.key]?.any((x) => x.id == e.id) ?? false)) {
          (next[kv.key] ??= []).add(e);
        }
      }
    }
    for (final l in next.values) {
      l.sort((a, b) => a.t.compareTo(b.t));
    }
    ms = [
      for (final m in ms)
        if (kBodyDefaults.any((d) => d.id == m.id) ||
            (next[m.id]?.isNotEmpty ?? false) ||
            (entries[m.id]?.isEmpty ?? true))
          m
    ];
    String sig(List<BodyMetric> a, Map<String, List<BodyEntry>> b) => jsonEncode([
          [for (final m in a) m.toJson()],
          {for (final kv in b.entries) if (kv.value.isNotEmpty) kv.key: [for (final e in kv.value) e.toJson()]},
        ]);
    if (sig(ms, next) == sig(metrics, entries)) return;
    metrics = ms;
    entries = next;
    if (!metrics.any((m) => m.id == sel)) sel = metrics.first.id;
    _save();
    _chipStamp = -1;
    _syncChips(); // chips only from "Messwerte" (Paket 9)
    notifyListeners();
  }

  /// Paket 8b: the profile weight is the newest Gewicht from Notion.
  void weightToProfile(AppState app) {
    final w = lastOf('w')?.v;
    if (w == null || w < 25 || w > 350) return;
    final cur = (app.user?['weight_kg'] as num?)?.toDouble();
    if (cur != null && (cur - w).abs() < 0.05) return;
    _profileSeen = w; // so adoptProfile does not make an entry of it
    app.updateProfile({'weight_kg': w}).catchError((_) => <String, dynamic>{});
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
  VoidCallback save(AppState app, double v) => saveTo(app, cur, v);

  /// Like the "Eintragen" button, for any value (Diktat, Paket 7c).
  VoidCallback saveTo(AppState app, BodyMetric m, double v) {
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
    final old = metrics.where((m) => m.name.toLowerCase() == n.toLowerCase()).firstOrNull;
    // F21: with "Messwerte" empty the old chip names may come back.
    if (n.isEmpty || (old != null && !none)) return false;
    final u = unit.trim().isEmpty ? (old?.unit ?? 'cm') : unit.trim();
    final m = old ?? BodyMetric('k${n.hashCode.abs()}', n, u, u == 'cm' ? 0.5 : 0.1);
    final before = [...metrics], selBefore = sel;
    if (old == null) metrics = [...metrics, m];
    // Paket 9: a new chip goes to Notion "Messwerte" – Paket 10: held 10 s.
    final h = NotionStore.instance.queueMetric(n, u, m.step, metrics.length);
    sel = m.id;
    _save();
    notifyListeners();
    OToast.instance.show('Messwert „$n“ angelegt${NotionStore.instance.configured ? ' · an Notion' : ''}', undo: () {
      NotionStore.instance.undoHeld([h]);
      metrics = before;
      sel = selBefore;
      _chipStamp = -1;
      _save();
      _syncChips();
      notifyListeners();
    });
    return true;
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

/// Paket 26: whether "Wert eintragen" is open. Static so the Übersicht pin
/// can open it; closes again after saving.
final bodyEntryOpen = ValueNotifier<bool>(false);

class BodyToday extends StatefulWidget {
  final OpggDay day;
  const BodyToday({super.key, required this.day});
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
      listenable: Listenable.merge([BodyStore.instance, NotionStore.instance, bodyEntryOpen]),
      builder: (context, _) {
        final b = BodyStore.instance;
        final open = bodyEntryOpen.value;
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
        // One step from the current value (read fresh, so holding works).
        void stepBy(int dir) {
          final cur = b.draft[m.id] ?? b.lastOf(m.id)?.v ?? (m.id == 'w' ? profileKg : null) ?? 0;
          final nv = round(cur + dir * m.step);
          if (nv < 0) return;
          b.setDraft(nv);
        }
        // F21: "Messwerte" is empty in Notion → no chips, only a hint and
        // the field for a new value.
        if (b.none) {
          return ListView(padding: pagePad(context), children: [
            VitalsToday(day: widget.day),
            const SizedBox(height: 24),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: wellDeco(),
              child: Text(
                  'Keine Messwerte in Notion. Lege in Notion „Messwerte“ Zeilen an oder trag unten einen neuen Wert ein.',
                  style: O.small),
            ),
            const SizedBox(height: 14),
            Container(
              decoration: tileDeco(),
              padding: const EdgeInsets.all(10),
              child: Row(children: [
                Expanded(child: _field(_name, 'Neuer Wert, z. B. Gewicht', 24)),
                const SizedBox(width: 6),
                SizedBox(width: 64, child: _field(_unit, 'kg', 6)),
                const SizedBox(width: 6),
                SizedBox(width: 44, child: OButton('+', height: 44, onTap: _add, semanticLabel: 'Hinzufügen')),
              ]),
            ),
          ]);
        }
        // Paket 26: the newest entry of any value, for the folded card.
        BodyEntry? newest;
        BodyMetric? newestM;
        for (final x in b.metrics) {
          final l = b.lastOf(x.id);
          if (l != null && (newest == null || l.at.isAfter(newest.at))) {
            newest = l;
            newestM = x;
          }
        }
        return ListView(
          padding: pagePad(context),
          children: [
            // Paket 26: Energie, Bericht, Biomarker, Puls heute (from the Übersicht).
            VitalsToday(day: widget.day),
            const SizedBox(height: 24),
            const SectionHead('Werte'),
            const SizedBox(height: 10),
            if (!open)
              // Paket 26: folded like Training and Wecker.
              Container(
                padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                decoration: wellDeco(),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('zuletzt', style: O.small),
                      const SizedBox(height: 2),
                      Text(
                          newest == null
                              ? '—'
                              : '${newestM!.name} ${_fmt(newest.v, newestM)} ${newestM.unit} · ${_when(newest)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: O.body),
                    ]),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 150,
                    child: OButton('+ Wert eintragen', height: 40, onTap: () => bodyEntryOpen.value = true),
                  ),
                ]),
              ),
            if (open) ...[
            Row(children: [
              Expanded(child: Text('Wert eintragen', style: O.body)),
              Semantics(
                button: true,
                label: 'Einklappen',
                child: GestureDetector(
                  onTap: () => bodyEntryOpen.value = false,
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(color: O.pill, shape: BoxShape.circle),
                    child: Icon(Icons.keyboard_arrow_up, size: 20, color: O.ink2),
                  ),
                ),
              ),
            ]),
            const SizedBox(height: 10),
            // Chips
            SizedBox(
              height: 36,
              child: ListView(scrollDirection: Axis.horizontal, children: [
                for (final x in b.metrics)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: GestureDetector(
                      onTap: () => b.pick(x.id),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                            color: x.id == m.id ? O.sel : O.pill, borderRadius: BorderRadius.circular(999)),
                        child: Text(x.name,
                            style: TextStyle(fontSize: 13, color: x.id == m.id ? O.ink : O.ink2)),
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
                      draft == null || draft - m.step < 0 ? null : () => stepBy(-1)),
                  const SizedBox(width: 18),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 130),
                    child: Text.rich(
                      TextSpan(children: [
                        TextSpan(
                            text: draft == null ? '—' : _fmt(draft, m),
                            style: TextStyle(
                                fontSize: 48, letterSpacing: -1.0, height: 1.05, fontWeight: FontWeight.w200, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
                        TextSpan(text: ' ${m.unit}', style: TextStyle(fontSize: 17, color: O.ink3)),
                      ]),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  const SizedBox(width: 18),
                  _RoundBtn(Icons.add, '${m.name} mehr', () => stepBy(1)),
                ]),
                const SizedBox(height: 8),
                Text(sub, style: O.small),
                const SizedBox(height: 14),
                OButton(todayEntry ? 'Eintrag aktualisieren' : 'Eintragen',
                    height: 50,
                    onTap: draft == null
                        ? null
                        : () {
                            Buzz.done();
                            final undo = b.save(app, draft);
                            OToast.instance.show(
                                '${m.name} eingetragen${NotionStore.instance.configured ? ' · an Notion' : ''}',
                                undo: undo);
                            bodyEntryOpen.value = false; // Paket 26: folds again
                          }),
              ]),
            ),
            ],
            const SizedBox(height: 10),
            Container(
              decoration: tileDeco(),
              child: Column(children: [
                for (var i = 0; i < b.metrics.length; i++) ...[
                  if (i > 0) Divider(height: 1, thickness: 1, color: O.line, indent: 14),
                  _row(b, b.metrics[i]),
                ],
                Divider(height: 1, thickness: 1, color: O.line),
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Row(children: [
                    Expanded(child: _field(_name, 'Neuer Wert, z. B. Oberarm', 24)),
                    const SizedBox(width: 6),
                    SizedBox(width: 64, child: _field(_unit, 'cm', 6)),
                    const SizedBox(width: 6),
                    SizedBox(width: 44, child: OButton('+', height: 44, onTap: _add, semanticLabel: 'Hinzufügen')),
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
    return Press(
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
              Text(
                  '${_when(last)}${last != null && NotionStore.instance.pendingOps('body').any((o) => o['eid'] == last.id) ? ' · wartet auf Sync' : ''}',
                  style: O.small),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(last == null ? '—' : '${_fmt(last.v, m)} ${m.unit}',
                style: TextStyle(fontSize: 15, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
            if (d != null) ...[
              const SizedBox(height: 2),
              Text('${d >= 0 ? '+' : '−'}${de(d.abs(), m.dec)} ${m.unit} · 7 Tage',
                  style: TextStyle(fontSize: 11, color: O.ink3)),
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
        style: TextStyle(color: O.ink, fontSize: 15),
        cursorColor: O.ink,
        onSubmitted: (_) => _add(),
        decoration: InputDecoration(
          counterText: '',
          isDense: true,
          hintText: hint,
          hintStyle: TextStyle(color: O.ink3, fontSize: 13),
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
}

/// − / + button: a tap is one step; holding repeats, after a few steps
/// faster; letting go stops (Paket 8a).
class _RoundBtn extends StatefulWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  const _RoundBtn(this.icon, this.label, this.onTap);
  @override
  State<_RoundBtn> createState() => _RoundBtnState();
}

class _RoundBtnState extends State<_RoundBtn> {
  Timer? _t;
  int _n = 0;

  void _tick() {
    final f = widget.onTap;
    if (f == null) return _stop();
    f();
    _n++;
    _t = Timer(Duration(milliseconds: _n < 6 ? 160 : _n < 20 ? 80 : 40), _tick);
  }

  void _stop() {
    _t?.cancel();
    _t = null;
    _n = 0;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icon = widget.icon, onTap = widget.onTap;
    return Semantics(
        button: true,
        label: widget.label,
        child: GestureDetector(
          onTap: onTap,
          onLongPressStart: onTap == null
              ? null
              : (_) {
                  Buzz.pick();
                  _tick();
                },
          onLongPressEnd: (_) => _stop(),
          onLongPressCancel: _stop,
          child: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                  begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [O.raised, O.raised2]),
            ),
            child: Icon(icon, size: 18, color: onTap == null ? O.ink3 : O.ink),
          ),
        ),
      );
  }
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
          final days = lastDays(periodDataDays(n));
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
              PeriodHead(n,
                  hint: '${wdDm(days.first)} – ${wdDm(days.last)}'),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                    child: SumTile(
                        'Gewicht',
                        ch == null ? '—' : '${ch >= 0 ? '+' : '−'}${de(ch.abs(), 1)} kg',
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
            ],
          );
        },
      );
}
