// Paket 16 (Jonas, 04.12.): the Ernährung tab, green. First version on the
// level of the prototype (Ausgaben/Design/2026-12-04_Prototyp-Ernaehrung-
// Routinen): today's balance eaten − burned, macros, the meals; Verlauf over
// 7/30 days. Meals and the own food list live in Notion ("Mahlzeiten",
// "Lebensmittel"); foods are looked up online at Open Food Facts (name or
// barcode), only what is picked is kept. Burned is OpenStrap's estimate
// (Grundumsatz + Puls), never made up: missing → "—".

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../data/off_lookup.dart';
import 'opgg_scan.dart';
import 'opgg_body.dart' show BodyStore;
import 'opgg_charts.dart';
import 'opgg_data.dart';
import 'opgg_style.dart';
import 'opgg_sync.dart';
import 'opgg_toast.dart';

// ── model ────────────────────────────────────────────────────────────────────

/// A meal as the app shows it: from the mirror (pid) or still waiting (uid).
class Meal {
  final String? pid, uid;
  final Map<String, dynamic>? op; // the waiting op (to put back on undo)
  final String name;
  final DateTime at;
  final String? kind;
  final double? grams, kcal, protein, carbs, fat;
  const Meal(
      {this.pid,
      this.uid,
      this.op,
      required this.name,
      required this.at,
      this.kind,
      this.grams,
      this.kcal,
      this.protein,
      this.carbs,
      this.fat});
  bool get waiting => pid == null;
}

double? _d(Object? v) => v is num ? v.toDouble() : null;

/// All meals: the Notion mirror without rows waiting to be deleted, plus
/// meals still in the queue. Oldest first.
List<Meal> allMeals() {
  final n = NotionStore.instance;
  final gone = {for (final o in n.pendingOps('meal_del')) '${o['pid']}'.replaceAll('-', '')};
  final out = <Meal>[
    for (final r in n.mMeals.rows)
      if (!gone.contains(r.id.replaceAll('-', '')))

          Meal(
            pid: r.id,
            name: r.s('Name') ?? 'Mahlzeit',
            at: r.start('Zeit') ?? DateTime.fromMillisecondsSinceEpoch(r.created),
            kind: r.s('Art'),
            grams: r.n('Menge (g)')?.toDouble(),
            kcal: r.n('kcal')?.toDouble(),
            protein: r.n('Eiweiß')?.toDouble(),
            carbs: r.n('Kohlenhydrate')?.toDouble(),
            fat: r.n('Fett')?.toDouble(),
          ),
    for (final o in n.pendingOps('meal'))
      Meal(
        uid: '${o['uid']}',
        op: o,
        name: '${o['name']}',
        at: DateTime.fromMillisecondsSinceEpoch((o['t'] as num).toInt()),
        kind: o['art'] as String?,
        grams: _d(o['g']),
        kcal: _d(o['kcal']),
        protein: _d(o['p']),
        carbs: _d(o['c']),
        fat: _d(o['f']),
      ),
  ];
  out.sort((a, b) => a.at.compareTo(b.at));
  return out;
}

bool _same(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

List<Meal> mealsOn(List<Meal> all, DateTime day) => [for (final m in all) if (_same(m.at, day)) m];

/// Sum of [f] over [ms]; null when no meal has a value ("—", not 0).
double? sumOf(List<Meal> ms, double? Function(Meal) f) {
  final vs = [for (final m in ms) ?f(m)];
  return vs.isEmpty ? null : vs.fold<double>(0, (a, b) => a + b);
}

/// A food: from the own list ("Lebensmittel", [pid]) or from Open Food Facts.
/// Values per 100 g; absent stays null.
class FoodItem {
  final String name, brand, code;
  final double? kcal, protein, carbs, fat, portion;
  final String? pid; // own food in Notion
  final String? lid; // own food still waiting
  final bool off; // from Open Food Facts
  const FoodItem(this.name,
      {this.brand = '',
      this.code = '',
      this.kcal,
      this.protein,
      this.carbs,
      this.fat,
      this.portion,
      this.pid,
      this.lid,
      this.off = false});
  bool get own => pid != null || lid != null;

  static FoodItem ofOff(OffProduct p) => FoodItem(p.label,
      brand: p.brand,
      code: p.barcode,
      kcal: p.kcal,
      protein: p.proteinG,
      carbs: p.carbsG,
      fat: p.fatG,
      portion: p.servingG,
      off: true);
}

/// The own food list (Notion "Lebensmittel" and foods still waiting).
List<FoodItem> ownFoods() {
  final n = NotionStore.instance;
  return [
    for (final r in n.mFood.rows)
      FoodItem(r.s('Name') ?? '',
          brand: r.s('Marke') ?? '',
          code: r.s('Barcode') ?? '',
          kcal: r.n('kcal/100 g')?.toDouble(),
          protein: r.n('Eiweiß/100 g')?.toDouble(),
          carbs: r.n('Kohlenhydrate/100 g')?.toDouble(),
          fat: r.n('Fett/100 g')?.toDouble(),
          portion: r.n('Portion (g)')?.toDouble(),
          pid: r.id,
          off: r.s('Quelle') == 'Open Food Facts'),
    for (final o in n.pendingOps('food'))
      FoodItem('${o['name']}',
          brand: '${o['brand'] ?? ''}',
          code: '${o['code'] ?? ''}',
          kcal: _d(o['kcal']),
          protein: _d(o['p']),
          carbs: _d(o['c']),
          fat: _d(o['f']),
          portion: _d(o['portion']),
          lid: '${o['lid']}',
          off: o['src'] == 'Open Food Facts'),
  ].where((f) => f.name.isNotEmpty).toList();
}

// ── Open Food Facts search (online, by name) ─────────────────────────────────

const _ua = 'Phylax/1.0 (private app; one food search per user request)';
const _offFields = 'code,product_name,product_name_de,brands,serving_quantity,serving_size,'
    'nutriments,data_quality_errors_tags';

/// Searches Open Food Facts by name (Jonas, 04.12.: online instead of an
/// import). Only the typed words leave the phone, and only on request. Null =
/// not reachable or switched off (OpenStrap's switch in Einstellungen ›
/// Datenschutz); flagged or nameless products are left out.
Future<List<FoodItem>?> searchOff(String q) async {
  if (!offLookupAllowed || q.trim().length < 2) return null;
  final c = http.Client();
  List<FoodItem> parse(List hits) {
    final out = <FoodItem>[];
    for (final h in hits) {
      if (h is! Map) continue;
      final b = h['brands'];
      final de = h['product_name_de'];
      final prod = <String, Object?>{
        ...h.cast<String, Object?>(),
        'brands': b is List ? b.join(', ') : b,
        if (de is String && de.trim().isNotEmpty) 'product_name': de,
      };
      final r = parseOffProduct('${h['code'] ?? ''}', {'product': prod});
      if (r.outcome == OffOutcome.ok && r.product != null) out.add(FoodItem.ofOff(r.product!));
    }
    return out;
  }

  try {
    // The search service of Open Food Facts …
    try {
      final res = await c
          .get(Uri.https('search.openfoodfacts.org', '/search',
              {'q': q.trim(), 'page_size': '15', 'langs': 'de', 'fields': _offFields}),
              headers: const {'User-Agent': _ua})
          .timeout(const Duration(seconds: 10));
      if (res.statusCode == 200) {
        final j = jsonDecode(res.body);
        if (j is Map && j['hits'] is List) return parse(j['hits'] as List);
      }
    } catch (_) {}
    // … and the older search as a fallback (often slow).
    final res = await c
        .get(Uri.https('world.openfoodfacts.org', '/cgi/search.pl', {
          'search_terms': q.trim(),
          'search_simple': '1',
          'action': 'process',
          'json': '1',
          'page_size': '15',
          'fields': _offFields,
        }), headers: const {'User-Agent': _ua})
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) return null;
    final j = jsonDecode(res.body);
    return j is Map && j['products'] is List ? parse(j['products'] as List) : null;
  } catch (_) {
    return null;
  } finally {
    c.close();
  }
}

// ── goals ────────────────────────────────────────────────────────────────────

/// kcal burned on [day] (OpenStrap's estimate; today = so far).
double? burnedOn(OpggDay d, DateTime day) => d.on('calories_total', day);

/// Paket 18e: Ø kcal burned on the last 14 full days (OpenStrap's estimate);
/// null without any such day.
double? burnEstimate(OpggDay d) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final vs = [
    for (var i = 1; i <= 14; i++) ?burnedOn(d, today.subtract(Duration(days: i))),
  ];
  return vs.isEmpty ? null : vs.reduce((a, b) => a + b) / vs.length;
}

/// Paket 18e: today's kcal goal — "kcal-Ziel" if set, else the estimate
/// (Ø of 14 days, without history today's burn so far) + "kcal-Abstand".
double? kcalTarget(OpggDay d) {
  final n = NotionStore.instance;
  if (n.kcalGoal != null) return n.kcalGoal!.toDouble();
  final now = DateTime.now();
  final base = burnEstimate(d) ?? burnedOn(d, DateTime(now.year, now.month, now.day));
  return base == null ? null : base + (n.kcalDelta?.toDouble() ?? 0);
}

/// Eiweiß goal in g: "Eiweiß pro kg" from Profil (1,6 if not set, Annahme
/// Paket 16) × the last weight; no weight → null ("--").
double? proteinGoal() {
  final w = BodyStore.instance.lastOf('w')?.v;
  if (w == null) return null;
  return (NotionStore.instance.proteinPerKg?.toDouble() ?? 1.6) * w;
}

// ── Heute ────────────────────────────────────────────────────────────────────

class NutritionToday extends StatelessWidget {
  final OpggDay day;
  const NutritionToday({super.key, required this.day});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([NotionStore.instance, BodyStore.instance]),
        builder: (context, _) {
          final n = NotionStore.instance;
          final now = DateTime.now();
          final today = DateTime(now.year, now.month, now.day);
          final ms = mealsOn(allMeals(), today);
          final eaten = sumOf(ms, (m) => m.kcal);
          final burned = burnedOn(day, today);
          final goal = kcalTarget(day);
          final left = goal == null ? null : goal - (eaten ?? 0);
          final accent = TabAccent.of(context);
          return ListView(
            padding: pagePad(context),
            children: [
              if (!n.configured) ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: tileDeco(),
                  child: Text(
                      'Mahlzeiten stehen in Notion. Verbinde Notion in den Einstellungen, '
                      'dann legt Phylax die Tabellen „Mahlzeiten“ und „Lebensmittel“ an.',
                      style: O.small),
                ),
                const SizedBox(height: 12),
              ],
              Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                decoration: wellDeco(),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    const ChartTitle('Bilanz heute'),
                    const Spacer(),
                    GestureDetector(
                      onTap: () => openGoalsSheet(context, day),
                      child: Text('Ziel ${n.nutritionGoal ?? 'halten'} ›',
                          style: TextStyle(fontSize: 12, color: O.tone(accent))),
                    ),
                  ]),
                  const SizedBox(height: 12),
                  Row(children: [
                    SizedBox(
                      width: 112,
                      height: 112,
                      child: CustomPaint(
                        painter: RingPainter(
                            goal == null || goal <= 0 ? 0 : ((eaten ?? 0) / goal).clamp(0.0, 1.0),
                            O.tone(accent)),
                        child: Center(
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Text(left == null ? '—' : _k(left.abs()),
                                style: TextStyle(
                                    fontSize: 22, letterSpacing: -0.4, fontWeight: FontWeight.w500, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
                            Text(left != null && left < 0 ? 'kcal drüber' : 'kcal übrig',
                                style: TextStyle(fontSize: 11, color: O.ink3)),
                          ]),
                        ),
                      ),
                    ),
                    const SizedBox(width: 18),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('Gegessen', style: O.small),
                        _big(eaten),
                        const SizedBox(height: 8),
                        Text('Ziel', style: O.small),
                        _big(goal),
                        Text('verbraucht bisher ${burned == null ? '—' : _k(burned)} kcal (Schätzung)',
                            style: TextStyle(fontSize: 11, color: O.ink3)),
                      ]),
                    ),
                  ]),
                ]),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                decoration: wellDeco(),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const ChartTitle('Makros'),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: _Macro('Eiweiß', sumOf(ms, (m) => m.protein), proteinGoal())),
                    const SizedBox(width: 8),
                    Expanded(child: _Macro('Kohlenh.', sumOf(ms, (m) => m.carbs), n.carbsGoal?.toDouble())),
                    const SizedBox(width: 8),
                    Expanded(child: _Macro('Fett', sumOf(ms, (m) => m.fat), n.fatGoal?.toDouble())),
                  ]),
                ]),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
                decoration: wellDeco(),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Row(children: [
                      const ChartTitle('Mahlzeiten'),
                      const Spacer(),
                      Text('${ms.length}', style: TextStyle(fontSize: 12, color: O.ink2)),
                    ]),
                  ),
                  const SizedBox(height: 4),
                  if (ms.isEmpty)
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: Text('Noch nichts eingetragen.', style: O.small),
                    ),
                  for (final m in ms) _MealRow(m),
                ]),
              ),
              const SizedBox(height: 14),
              Row(children: [
                Expanded(
                  child: OButton('+ Mahlzeit',
                      height: 50, onTap: n.configured ? () => openMealSheet(context) : null),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 62,
                  child: OButton('▥',
                      primary: false,
                      height: 50,
                      onTap: n.configured ? () => openMealSheet(context, scan: true) : null),
                ),
              ]),
            ],
          );
        },
      );

  static Widget _big(double? v) => Text.rich(
        TextSpan(children: [
          TextSpan(text: v == null ? '—' : _k(v)),
          if (v != null) TextSpan(text: ' kcal', style: TextStyle(fontSize: 12, color: O.ink3)),
        ]),
        style: TextStyle(fontSize: 20, letterSpacing: -0.3, fontWeight: FontWeight.w500, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback),
      );
}

/// "2.180" (German thousands dot, no decimals).
/// Paket 22: thousands with a dot ("12.340"), also for Fitness.
String fmtThousands(num v) => _k(v);

String _k(num v) {
  final s = v.round().abs().toString();
  final b = StringBuffer(v.round() < 0 ? '−' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write('.');
    b.write(s[i]);
  }
  return b.toString();
}

String _g(double? v) => v == null ? '--' : de(v, v < 10 && v % 1 != 0 ? 1 : 0);

class _Macro extends StatelessWidget {
  final String label;
  final double? v, goal;
  const _Macro(this.label, this.v, this.goal);
  @override
  Widget build(BuildContext context) {
    final c = O.tone(TabAccent.of(context));
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
      decoration: BoxDecoration(color: O.gray5, borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(fontSize: 11, color: O.ink3)),
        const SizedBox(height: 2),
        Text(v == null ? '—' : '${_g(v)} g',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            minHeight: 4,
            value: v == null || goal == null || goal! <= 0 ? 0 : (v! / goal!).clamp(0.0, 1.0),
            backgroundColor: O.gray4,
            color: c,
          ),
        ),
        const SizedBox(height: 4),
        Text('${_g(v)} von ${_g(goal)} g', style: TextStyle(fontSize: 11, color: O.ink3)),
      ]),
    );
  }
}

class RingPainter extends CustomPainter {
  final double frac;
  final Color color;
  RingPainter(this.frac, this.color);
  @override
  void paint(Canvas canvas, Size size) {
    const w = 11.0;
    final r = Rect.fromCircle(center: size.center(Offset.zero), radius: size.shortestSide / 2 - w / 2);
    canvas.drawArc(r, 0, math.pi * 2, false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = w
          ..color = O.gray5);
    if (frac > 0) {
      canvas.drawArc(r, -math.pi / 2, math.pi * 2 * frac, false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = w
            ..strokeCap = StrokeCap.round
            ..color = color);
    }
  }

  @override
  bool shouldRepaint(RingPainter o) => o.frac != frac || o.color != color;
}

class _MealRow extends StatelessWidget {
  final Meal m;
  const _MealRow(this.m);
  @override
  Widget build(BuildContext context) {
    final sub = [
      ?m.kind,
      if (m.grams != null) '${_g(m.grams)} g',
      if (m.protein != null) '${_g(m.protein)} g Eiweiß',
      if (m.waiting) 'wartet auf Sync',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        SizedBox(
          width: 44,
          child: Text(hhmm(m.at), style: TextStyle(fontSize: 12, color: O.ink3, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
        ),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(m.name, style: O.body, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (sub.isNotEmpty) Text(sub, style: TextStyle(fontSize: 11, color: O.ink3)),
          ]),
        ),
        Text(m.kcal == null ? '—' : _k(m.kcal!),
            style: TextStyle(fontSize: 15, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: 'Mahlzeit entfernen', // Paket 29c
          icon: Icon(Icons.close, size: 16, color: O.ink3),
          onPressed: () => _remove(m),
        ),
      ]),
    );
  }

  static void _remove(Meal m) {
    final n = NotionStore.instance;
    if (m.pid != null) {
      final h = n.queueMealDelete(m.pid!);
      OToast.instance.show('„${m.name}“ entfernt', undo: () => n.undoHeld([h]));
    } else if (m.uid != null) {
      final op = m.op;
      n.takeBack(m.uid);
      OToast.instance.show('„${m.name}“ entfernt',
          undo: op == null ? null : () => n.takeBack('-', restore: op));
    }
  }
}

// ── + Mahlzeit ───────────────────────────────────────────────────────────────

/// Opens the meal sheet; [kind] presets the Art (Routinen), [scan] starts
/// with the barcode scanner.
Future<void> openMealSheet(BuildContext context, {String? kind, bool scan = false}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: O.tile,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (c) => TabAccent(
          color: O.accentOf('nutrition'), tab: 'nutrition', child: _MealSheet(kind: kind, scan: scan)),
    );

String _kindNow() {
  final h = DateTime.now().hour;
  return h < 11 ? 'Frühstück' : h < 16 ? 'Mittag' : h < 21 ? 'Abend' : 'Snack';
}

class _MealSheet extends StatefulWidget {
  final String? kind;
  final bool scan;
  const _MealSheet({this.kind, this.scan = false});
  @override
  State<_MealSheet> createState() => _MealSheetState();
}

class _MealSheetState extends State<_MealSheet> {
  final _q = TextEditingController();
  final _name = TextEditingController();
  final _grams = TextEditingController();
  final _kcal = TextEditingController(), _p = TextEditingController();
  final _c = TextEditingController(), _f = TextEditingController();
  late int _kind = math.max(0, kMealKinds.indexOf(widget.kind ?? _kindNow()));
  FoodItem? _food;
  List<FoodItem>? _online;
  bool _searching = false;
  String? _note;

  @override
  void initState() {
    super.initState();
    if (widget.scan) WidgetsBinding.instance.addPostFrameCallback((_) => _scan());
  }

  @override
  void dispose() {
    for (final c in [_q, _name, _grams, _kcal, _p, _c, _f]) {
      c.dispose();
    }
    super.dispose();
  }

  static double? _num(TextEditingController c) => double.tryParse(c.text.trim().replaceAll(',', '.'));
  static String _txt(double? v) => v == null ? '' : de(v, v % 1 == 0 ? 0 : 1);

  void _pick(FoodItem f) {
    final g = f.portion ?? 100;
    setState(() {
      _food = f;
      _online = null;
      _note = null;
      _name.text = f.brand.isEmpty ? f.name : '${f.name} (${f.brand})';
      _grams.text = _txt(g);
      _q.clear();
    });
    _calc();
    FocusScope.of(context).unfocus();
  }

  /// Values from the picked food and the amount (per 100 g × g / 100).
  void _calc() {
    final f = _food, g = _num(_grams);
    if (f == null) return;
    double? at(double? per100) => per100 == null || g == null ? null : per100 * g / 100;
    _kcal.text = _txt(at(f.kcal)?.roundToDouble());
    _p.text = _txt(_r1(at(f.protein)));
    _c.text = _txt(_r1(at(f.carbs)));
    _f.text = _txt(_r1(at(f.fat)));
  }

  static double? _r1(double? v) => v == null ? null : (v * 10).round() / 10;

  Future<void> _search() async {
    final q = _q.text.trim();
    if (q.length < 2) return;
    setState(() {
      _searching = true;
      _note = null;
    });
    final r = await searchOff(q);
    if (!mounted) return;
    setState(() {
      _searching = false;
      _online = r ?? const [];
      _note = r == null
          ? (offLookupAllowed
              ? 'Open Food Facts nicht erreichbar. Werte selbst eintragen oder Barcode scannen.'
              : 'Die Suche bei Open Food Facts ist in den Einstellungen (Daten) ausgeschaltet.')
          : r.isEmpty
              ? 'Nichts gefunden.'
              : null;
    });
  }

  Future<void> _scan() async {
    final code = await scanBarcodeDelta(context);
    if (code == null || !mounted) return;
    final own = ownFoods().where((f) => f.code == code).firstOrNull;
    if (own != null) return _pick(own);
    setState(() {
      _searching = true;
      _note = null;
    });
    final r = await fetchOffProduct(code);
    if (!mounted) return;
    setState(() => _searching = false);
    switch (r.outcome) {
      case OffOutcome.ok:
        _pick(FoodItem.ofOff(r.product!));
      case OffOutcome.notFound:
        setState(() => _note = 'Barcode $code nicht bei Open Food Facts. Werte selbst eintragen.');
      case OffOutcome.flagged:
        setState(() => _note = 'Open Food Facts hält die Werte dieses Produkts für falsch. Werte selbst eintragen.');
      case OffOutcome.refused:
        setState(() => _note = 'Die Suche bei Open Food Facts ist in den Einstellungen (Daten) ausgeschaltet.');
      case OffOutcome.unreachable:
        setState(() => _note = 'Open Food Facts nicht erreichbar.');
    }
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _note = 'Bitte einen Namen eingeben oder ein Lebensmittel wählen.');
      return;
    }
    final n = NotionStore.instance;
    final f = _food;
    final hs = <Held>[];
    String? flid;
    // Picked from Open Food Facts → kept in "Lebensmittel" (Jonas, 04.12.).
    if (f != null && !f.own) {
      flid = 'l${DateTime.now().microsecondsSinceEpoch}';
      hs.add(n.queueFood(flid,
          name: f.name,
          brand: f.brand,
          code: f.code,
          kcal: f.kcal,
          protein: f.protein,
          carbs: f.carbs,
          fat: f.fat,
          portion: f.portion,
          source: f.off ? 'Open Food Facts' : 'eigen'));
    }
    hs.add(n.queueMeal('l${DateTime.now().microsecondsSinceEpoch + 1}',
        name: name,
        at: DateTime.now(),
        kind: kMealKinds[_kind],
        foodPid: f?.pid,
        foodLid: f?.lid ?? flid,
        grams: f == null ? null : _num(_grams),
        kcal: _num(_kcal),
        protein: _num(_p),
        carbs: _num(_c),
        fat: _num(_f)));
    Navigator.of(context).pop();
    OToast.instance.show('„$name“ eingetragen · an Notion', undo: () => n.undoHeld(hs));
  }

  InputDecoration _deco(String hint, {Widget? suffix}) => InputDecoration(
        isDense: true,
        hintText: hint,
        hintStyle: TextStyle(color: O.ink3, fontSize: 13),
        filled: true,
        fillColor: O.well,
        suffixIcon: suffix,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      );

  Widget _numField(String label, TextEditingController c, {ValueChanged<String>? onChanged}) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: O.label),
        const SizedBox(height: 4),
        TextField(
          controller: c,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          style: TextStyle(color: O.ink, fontSize: 15, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback),
          cursorColor: O.ink,
          onChanged: onChanged,
          decoration: _deco('—'),
        ),
      ]);

  @override
  Widget build(BuildContext context) {
    final q = _q.text.trim().toLowerCase();
    final own = q.isEmpty
        ? const <FoodItem>[]
        : [
            for (final f in ownFoods())
              if (f.name.toLowerCase().contains(q) || f.brand.toLowerCase().contains(q)) f
          ].take(6).toList();
    final showOff = _food?.off == true || (_online?.isNotEmpty ?? false);
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 18, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Mahlzeit eintragen', style: O.body, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _q,
                  style: TextStyle(color: O.ink, fontSize: 15),
                  cursorColor: O.ink,
                  textInputAction: TextInputAction.search,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _search(),
                  decoration: _deco('Lebensmittel suchen',
                      suffix: _searching
                          ? Padding(
                              padding: EdgeInsets.all(12),
                              child: SizedBox(
                                  width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: O.ink3)))
                          : IconButton(
                              tooltip: 'Suchen', // Paket 29c
                              icon: Icon(Icons.search, size: 18, color: O.ink3), onPressed: _search)),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 48,
                height: 46,
                child: OButton('▥', primary: false, height: 46, onTap: _searching ? null : _scan, semanticLabel: 'Barcode scannen'),
              ),
            ]),
            for (final f in own) _FoodRow(f, tag: 'eigene', onTap: () => _pick(f)),
            if (q.isNotEmpty && _online == null && !_searching)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('↵ sucht online bei Open Food Facts', style: O.small, textAlign: TextAlign.center),
              ),
            for (final f in _online ?? const <FoodItem>[]) _FoodRow(f, onTap: () => _pick(f)),
            if (_note != null) ...[
              const SizedBox(height: 8),
              Text(_note!, style: TextStyle(fontSize: 12, color: O.orange), textAlign: TextAlign.center),
            ],
            const SizedBox(height: 14),
            Text('WAS', style: O.label),
            const SizedBox(height: 4),
            TextField(
              controller: _name,
              style: TextStyle(color: O.ink, fontSize: 15),
              cursorColor: O.ink,
              onChanged: (_) {
                // Typing a name of its own ends the link to the food.
                if (_food != null) setState(() => _food = null);
              },
              decoration: _deco('z. B. Pasta mit Pesto'),
            ),
            const SizedBox(height: 10),
            Seg(labels: kMealKinds, index: _kind, height: 32, onPick: (i) => setState(() => _kind = i)),
            const SizedBox(height: 10),
            Row(children: [
              if (_food != null) ...[
                Expanded(
                    child: _numField('MENGE G', _grams, onChanged: (_) {
                  _calc();
                  setState(() {});
                })),
                const SizedBox(width: 8),
              ],
              Expanded(child: _numField('KCAL', _kcal)),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: _numField('EIWEISS G', _p)),
              const SizedBox(width: 8),
              Expanded(child: _numField('KOHLENH. G', _c)),
              const SizedBox(width: 8),
              Expanded(child: _numField('FETT G', _f)),
            ]),
            if (showOff) ...[
              const SizedBox(height: 8),
              Text('Daten: Open Food Facts (Open Database License), ohne Gewähr.',
                  style: TextStyle(fontSize: 11, color: O.ink3), textAlign: TextAlign.center),
            ],
            const SizedBox(height: 14),
            OButton('Eintragen', height: 50, onTap: _save),
          ]),
        ),
      ),
    );
  }
}

class _FoodRow extends StatelessWidget {
  final FoodItem f;
  final String? tag;
  final VoidCallback onTap;
  const _FoodRow(this.f, {this.tag, required this.onTap});
  @override
  Widget build(BuildContext context) => Press(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(f.name, style: O.body, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(
                    [
                      ?tag,
                      if (f.brand.isNotEmpty) f.brand,
                      if (f.protein != null) '${_g(f.protein)} g Eiweiß',
                    ].join(' · '),
                    style: TextStyle(fontSize: 11, color: O.ink3),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
              ]),
            ),
            Text(f.kcal == null ? '— kcal' : '${_k(f.kcal!)} kcal',
                style: TextStyle(fontSize: 13, color: O.ink2, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
            Text(' /100 g', style: TextStyle(fontSize: 11, color: O.ink3)),
          ]),
        ),
      );
}

// ── Verlauf ──────────────────────────────────────────────────────────────────

class NutritionPeriod extends StatelessWidget {
  final int n;
  final OpggDay day;
  const NutritionPeriod({super.key, required this.n, required this.day});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([NotionStore.instance, BodyStore.instance]),
        builder: (context, _) {
          final days = lastDays(periodDataDays(n));
          final all = allMeals();
          final eat = [for (final d in days) sumOf(mealsOn(all, d), (m) => m.kcal)];
          final prot = [for (final d in days) sumOf(mealsOn(all, d), (m) => m.protein)];
          // Today burned is only "so far": left out of the averages.
          final now = DateTime.now();
          final burn = [
            for (final d in days) _same(d, now) ? null : burnedOn(day, d),
          ];
          final bal = [
            for (var i = 0; i < days.length; i++)
              if (eat[i] != null && burn[i] != null) eat[i]! - burn[i]!
          ];
          final aBal = bal.isEmpty ? null : bal.reduce((a, b) => a + b) / bal.length;
          final aEat = avgOf(eat), aBurn = avgOf(burn);
          final logged = [for (final d in days) if (mealsOn(all, d).isNotEmpty) d].length;
          final w = [for (final d in days) BodyStore.instance.onDay('w', d)];
          final wv = w.whereType<double>();
          return ListView(
            padding: pagePad(context),
            children: [
              PeriodHead(n, hint: '${wdDm(days.first)} – ${wdDm(days.last)}'),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                decoration: wellDeco(),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const ChartTitle('Ø Bilanz'),
                  const SizedBox(height: 4),
                  Text.rich(
                    TextSpan(children: [
                      TextSpan(text: aBal == null ? '—' : '${aBal > 0 ? '+' : aBal < 0 ? '−' : ''}${_k(aBal.abs())}'),
                      if (aBal != null)
                        TextSpan(text: ' kcal / Tag', style: TextStyle(fontSize: 13, color: O.ink3)),
                    ]),
                    style: TextStyle(fontSize: 28, letterSpacing: -0.5, fontWeight: FontWeight.w500, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback),
                  ),
                  Text(aBal == null ? 'braucht Tage mit Mahlzeiten und Verbrauch' : 'gegessen − verbraucht, ohne heute',
                      style: O.small),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: _Stat('Ø gegessen', aEat == null ? '—' : _k(aEat))),
                    const SizedBox(width: 8),
                    Expanded(child: _Stat('Ø verbraucht', aBurn == null ? '—' : _k(aBurn))),
                    const SizedBox(width: 8),
                    Expanded(child: _Stat('Tage erfasst', '$logged/${days.length}')),
                  ]),
                ]),
              ),
              const SizedBox(height: 12),
              TrendCard(
                spec: TrendSpec('food_kcal', 'Gegessen', 'kcal', goal: aBurn, goalLabel: aBurn == null ? null : 'Ø verbraucht'),
                days: days,
                values: eat,
                emptyNote: 'noch keine Mahlzeiten',
              ),
              const SizedBox(height: 12),
              TrendCard(
                spec: TrendSpec('food_protein', 'Eiweiß', 'g', goal: proteinGoal(), goalLabel: proteinGoal() == null ? null : 'Ziel'),
                days: days,
                values: prot,
                emptyNote: 'noch keine Werte',
              ),
              const SizedBox(height: 12),
              TrendCard(
                spec: TrendSpec('food_weight', 'Gewicht', 'kg',
                    dec: 1, tab: 'body', min: wv.isEmpty ? null : math.max(0.0, wv.reduce(math.min) - 1)),
                days: days,
                values: w,
                emptyNote: 'aus Körper · noch keine Einträge',
              ),
            ],
          );
        },
      );
}

class _Stat extends StatelessWidget {
  final String label, value;
  const _Stat(this.label, this.value);
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: O.gray5, borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontSize: 11, color: O.ink3)),
          const SizedBox(height: 2),
          Text(value,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
        ]),
      );
}


// ── Ziele (Paket 18e) ────────────────────────────────────────────────────────

/// Typical gap per goal when the field is still empty (Annahme Paket 18e).
const _kGap = {'halten': 0, 'abnehmen': -300, 'aufbauen': 250};

Future<void> openGoalsSheet(BuildContext context, OpggDay day) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: O.tile,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (c) => TabAccent(color: O.accentOf('nutrition'), tab: 'nutrition', child: _GoalsSheet(day)),
    );

class _GoalsSheet extends StatefulWidget {
  final OpggDay day;
  const _GoalsSheet(this.day);
  @override
  State<_GoalsSheet> createState() => _GoalsSheetState();
}

class _GoalsSheetState extends State<_GoalsSheet> {
  final n = NotionStore.instance;
  late int _goal = math.max(0, kGoals.indexOf(n.nutritionGoal ?? 'halten'));
  late final _delta = TextEditingController(text: _t(n.kcalDelta));
  late final _kcal = TextEditingController(text: _t(n.kcalGoal));
  late final _prot = TextEditingController(text: _t(n.proteinPerKg));
  late final _carbs = TextEditingController(text: _t(n.carbsGoal));
  late final _fat = TextEditingController(text: _t(n.fatGoal));

  static String _t(num? v) => v == null ? '' : de(v, v % 1 == 0 ? 0 : 1);
  static num? _num(TextEditingController c) {
    final v = double.tryParse(c.text.trim().replaceAll(',', '.').replaceAll('−', '-'));
    return v == null ? null : (v % 1 == 0 ? v.round() : v);
  }

  @override
  void dispose() {
    for (final c in [_delta, _kcal, _prot, _carbs, _fat]) {
      c.dispose();
    }
    super.dispose();
  }

  double? get _proposal {
    final e = burnEstimate(widget.day);
    return e == null ? null : e + (_num(_delta)?.toDouble() ?? 0);
  }

  InputDecoration _deco(String hint, String unit) => InputDecoration(
        isDense: true,
        hintText: hint,
        suffixText: unit,
        hintStyle: TextStyle(color: O.ink3, fontSize: 13),
        suffixStyle: TextStyle(color: O.ink3, fontSize: 12),
        filled: true,
        fillColor: O.well,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      );

  Widget _field(String label, TextEditingController c, String hint, String unit) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: O.label),
        const SizedBox(height: 4),
        TextField(
          controller: c,
          keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
          style: TextStyle(color: O.ink, fontSize: 15, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback),
          cursorColor: O.ink,
          onChanged: (_) => setState(() {}),
          decoration: _deco(hint, unit),
        ),
      ]);

  void _save() {
    final undo = n.queueGoals({
      'goal': kGoals[_goal],
      'kcal': _num(_kcal),
      'prot': _num(_prot),
      'delta': _num(_delta),
      'carbs': _num(_carbs),
      'fat': _num(_fat),
    });
    Navigator.of(context).pop();
    OToast.instance.show('Ziele gespeichert · an Notion', undo: undo);
  }

  @override
  Widget build(BuildContext context) {
    final est = burnEstimate(widget.day);
    final prop = _proposal;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 18, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Ernährungsziele', style: O.body, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            Seg(
                labels: kGoals,
                index: _goal,
                height: 34,
                onPick: (i) => setState(() {
                      // An empty or typical gap follows the goal.
                      final cur = _num(_delta);
                      if (cur == null || _kGap.values.contains(cur)) {
                        _delta.text = _t(_kGap[kGoals[i]]);
                      }
                      _goal = i;
                    })),
            const SizedBox(height: 12),
            _field('ABSTAND PRO TAG', _delta, '0 = so viel wie verbraucht', 'kcal'),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: O.gray5, borderRadius: BorderRadius.circular(12)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Schätzung Verbrauch: ${est == null ? '—' : '${_k(est)} kcal'}',
                    style: TextStyle(fontSize: 13, color: O.ink)),
                Text('Ø der letzten 14 vollen Tage vom Band (Grundumsatz + Puls)',
                    style: TextStyle(fontSize: 11, color: O.ink3)),
                const SizedBox(height: 6),
                Row(children: [
                  Expanded(
                    child: Text('Vorschlag: ${prop == null ? '—' : '${_k(prop)} kcal'}',
                        style: TextStyle(fontSize: 13, color: O.ink)),
                  ),
                  if (prop != null)
                    GestureDetector(
                      onTap: () => setState(() => _kcal.text = '${prop.round()}'),
                      child: Text('übernehmen',
                          style: TextStyle(fontSize: 13, color: O.tone(TabAccent.of(context)))),
                    ),
                ]),
              ]),
            ),
            const SizedBox(height: 10),
            _field('KCAL-ZIEL', _kcal, prop == null ? 'leer = Vorschlag' : 'leer = Vorschlag (${_k(prop)})', 'kcal'),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(child: _field('EIWEISS', _prot, '1,6', 'g/kg')),
              const SizedBox(width: 8),
              Expanded(child: _field('KOHLENH.', _carbs, '—', 'g')),
              const SizedBox(width: 8),
              Expanded(child: _field('FETT', _fat, '—', 'g')),
            ]),
            const SizedBox(height: 6),
            Text('Leer = kein Ziel (Eiweiß: 1,6 g pro kg Körpergewicht).',
                style: TextStyle(fontSize: 11, color: O.ink3)),
            const SizedBox(height: 14),
            OButton('Speichern', height: 50, onTap: n.configured ? _save : null),
          ]),
        ),
      ),
    );
  }
}
