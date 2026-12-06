// Pakete 16 and 17 (Jonas, 04.12.): Ernährung and Routinen. Four new tables
// on the Notion page (Lebensmittel, Mahlzeiten, Routinen, Routinen-Log) and
// new columns in Profil (Ernährungsziel, kcal-Ziel, Eiweiß pro kg) and
// Tageswerte (Verbrauch). Notion is the source, like Paket 9: the app keeps a
// mirror, writes go through the queue and are held for the undo window, rows
// deleted in Notion disappear.

part of 'opgg_sync.dart';

const kFoodTitle = 'Lebensmittel', kMealsTitle = 'Mahlzeiten';
const kRoutTitle = 'Routinen', kRlogTitle = 'Routinen-Log';
const kMealKinds = ['Frühstück', 'Mittag', 'Abend', 'Snack'];
const kRoutKinds = ['Aufgabe', 'Training', 'Fokus', 'Messwert', 'Mahlzeit', 'Wind-down', 'Erinnerung'];
const kRhythms = ['täglich', 'Wochentage', 'pro Woche', 'alle N Tage', 'monatlich'];
const kGoals = ['halten', 'abnehmen', 'aufbauen'];

const _k16Food = 'opgg_notion_food_ds', _k16Meals = 'opgg_notion_meals_ds';
const _k16Rout = 'opgg_notion_rout_ds', _k16Rlog = 'opgg_notion_rlog_ds';
const _k16ColsProfile = 'opgg_p16_cols_profile', _k16ColsDays = 'opgg_p16_cols_days';
const _k16Goal = 'opgg_p16_goal', _k16Kcal = 'opgg_p16_kcal', _k16Prot = 'opgg_p16_prot';
const _k18ColsRout = 'opgg_p18_cols_rout', _k18ColsProfile = 'opgg_p18_cols_profile';
const _k18Delta = 'opgg_p18_kcal_delta', _k18Carbs = 'opgg_p18_carbs', _k18Fat = 'opgg_p18_fat';
const _k22ColsProfile = 'opgg_p22_cols_profile', _k22ColsDays = 'opgg_p22_cols_days'; // Paket 22
const _k22Steps = 'opgg_p22_step_goal';

// ── schemas ────────────────────────────────────────────────────────────────────

/// Own catalogue: what was picked once (from Open Food Facts) or typed in.
Map<String, Object?> foodSchema() => {
      'Name': {'title': {}},
      'Marke': {'rich_text': {}},
      'Barcode': {'rich_text': {}},
      'kcal/100 g': _num(),
      'Eiweiß/100 g': _num(),
      'Kohlenhydrate/100 g': _num(),
      'Fett/100 g': _num(),
      'Portion (g)': _num(),
      'Quelle': _sel(const [('eigen', 'green'), ('Open Food Facts', 'orange')]),
    };

/// One row per meal; the values are written as numbers (empty = "—").
Map<String, Object?> mealsSchema(String foodDs) => {
      'Name': {'title': {}},
      'Zeit': {'date': {}},
      'Art': _sel(const [('Frühstück', 'yellow'), ('Mittag', 'orange'), ('Abend', 'blue'), ('Snack', 'gray')]),
      'Lebensmittel': {
        'relation': {
          'data_source_id': foodDs,
          'type': 'single_property',
          'single_property': {},
        }
      },
      'Menge (g)': _num(),
      'kcal': _num(),
      'Eiweiß': _num(),
      'Kohlenhydrate': _num(),
      'Fett': _num(),
    };

/// One row per routine. No "erledigt" column: the state comes from the
/// other tables (Jonas, 04.12.).
Map<String, Object?> routSchema() => {
      'Name': {'title': {}},
      'Art': _sel(const [
        ('Aufgabe', 'brown'), ('Training', 'orange'), ('Fokus', 'blue'), ('Messwert', 'green'),
        ('Mahlzeit', 'green'), ('Wind-down', 'purple'), ('Erinnerung', 'yellow'),
      ]),
      'Rhythmus': _sel(const [
        ('täglich', 'gray'), ('Wochentage', 'gray'), ('pro Woche', 'gray'), ('alle N Tage', 'gray'), ('monatlich', 'gray'),
      ]),
      'Anzahl': _num(),
      'Wochentage': {
        'multi_select': {
          'options': [for (final d in kWd) {'name': d, 'color': 'gray'}]
        }
      },
      'Uhrzeit': {'rich_text': {}},
      'Aktiv': {'checkbox': {}},
      'Bezug': {'rich_text': {}},
      'Start': {'date': {}},
      ...routTaskCols(),
    };

/// Paket 18c: the task a routine of kind "Aufgabe" makes gets these values.
Map<String, Object?> routTaskCols() => {
      'Energie': _sel([('niedrig', 'blue'), ('mittel', 'yellow'), ('hoch', 'red')]),
      'Aufwand': _sel([('kurz', 'gray'), ('mittel', 'brown'), ('lang', 'purple')]),
      'Bereich': _sel([('Uni', 'blue'), ('Arbeit', 'orange'), ('Privat', 'green')]),
    };

/// Ticks for kinds without a table of their own (Wind-down, Erinnerung).
Map<String, Object?> rlogSchema(String routDs) => {
      'Name': {'title': {}},
      'Routine': {
        'relation': {
          'data_source_id': routDs,
          'type': 'single_property',
          'single_property': {},
        }
      },
      'Datum': {'date': {}},
    };

extension NotionFood on NotionStore {
  List<Mirror> get _mirrors16 => [mFood, mMeals, mRout, mRlog];

  void _load16() {
    foodDs = NotionStore._nz(Prefs.getString(_k16Food, ''));
    mealsDs = NotionStore._nz(Prefs.getString(_k16Meals, ''));
    routDs = NotionStore._nz(Prefs.getString(_k16Rout, ''));
    rlogDs = NotionStore._nz(Prefs.getString(_k16Rlog, ''));
  }

  void _clear16() {
    for (final k in [_k16Food, _k16Meals, _k16Rout, _k16Rlog, _k16Goal, _k16Kcal, _k16Prot, _k18Delta, _k18Carbs, _k18Fat, _k22Steps]) {
      Prefs.setString(k, '');
    }
    for (final k in [_k16ColsProfile, _k16ColsDays, _k18ColsRout, _k18ColsProfile, _k22ColsProfile, _k22ColsDays]) {
      Prefs.setBool(k, false);
    }
    foodDs = mealsDs = routDs = rlogDs = null;
  }

  /// Ernährungsziel from "Profil" (halten / abnehmen / aufbauen), null = not set.
  String? get nutritionGoal => NotionStore._nz(Prefs.getString(_k16Goal, ''));

  /// kcal-Ziel from "Profil", null = the app's proposal (Verbrauch).
  num? get kcalGoal => num.tryParse(Prefs.getString(_k16Kcal, ''));

  /// Eiweiß pro kg from "Profil", null = not set.
  num? get proteinPerKg => num.tryParse(Prefs.getString(_k16Prot, ''));

  /// Paket 18e: kcal per day above (+) or below (−) the burn, null = 0.
  num? get kcalDelta => num.tryParse(Prefs.getString(_k18Delta, ''));

  /// Paket 18e: Kohlenhydrate and Fett goals in g, null = no goal.
  num? get carbsGoal => num.tryParse(Prefs.getString(_k18Carbs, ''));
  num? get fatGoal => num.tryParse(Prefs.getString(_k18Fat, ''));

  void _setGoals(Map f) {
    String s(Object? v) => v is num ? '$v' : '';
    Prefs.setString(_k16Goal, '${f['goal'] ?? ''}');
    Prefs.setString(_k16Kcal, s(f['kcal']));
    Prefs.setString(_k16Prot, s(f['prot']));
    Prefs.setString(_k18Delta, s(f['delta']));
    Prefs.setString(_k18Carbs, s(f['carbs']));
    Prefs.setString(_k18Fat, s(f['fat']));
  }

  Map<String, Object?> get goals => {
        'goal': nutritionGoal,
        'kcal': kcalGoal,
        'prot': proteinPerKg,
        'delta': kcalDelta,
        'carbs': carbsGoal,
        'fat': fatGoal,
      };

  /// Paket 18e: the goals set in the app → Notion "Profil" (held for the
  /// undo window; shown at once). Returns an undo.
  VoidCallback queueGoals(Map<String, Object?> f) {
    final before = goals;
    _setGoals(f);
    final h = _hold9({'op': 'goals', 'f': f}, (o) => o['op'] == 'goals');
    _changed();
    return () {
      undoHeld([h]);
      _setGoals(before);
      _changed();
    };
  }

  void _readProfile16(Map p) {
    Prefs.setString(_k16Goal, OTask._selOf(p, 'Ernährungsziel') ?? '');
    final k = OTask._numOf(p, 'kcal-Ziel');
    Prefs.setString(_k16Kcal, k == null ? '' : '$k');
    final e = OTask._numOf(p, 'Eiweiß pro kg');
    Prefs.setString(_k16Prot, e == null ? '' : '$e');
    for (final (k, col) in const [
      (_k18Delta, 'kcal-Abstand'),
      (_k18Carbs, 'Kohlenhydrate-Ziel (g)'),
      (_k18Fat, 'Fett-Ziel (g)'),
      (_k22Steps, 'Schrittziel'), // Paket 22
    ]) {
      final v = OTask._numOf(p, col);
      Prefs.setString(k, v == null ? '' : '$v');
    }
  }

  /// Paket 22: Schrittziel from "Profil", null = OpenStrap's (8000 by default).
  num? get stepGoal => num.tryParse(Prefs.getString(_k22Steps, ''));

  /// Paket 22: Schrittziel set in the app → Notion "Profil" (held for the
  /// undo window; shown at once). Returns an undo.
  VoidCallback setStepGoal(num? v) {
    final before = Prefs.getString(_k22Steps, '');
    Prefs.setString(_k22Steps, v == null ? '' : '${v.round()}');
    final h = _hold9({'op': 'steps_goal', 'v': v?.round()}, (o) => o['op'] == 'steps_goal');
    _changed();
    return () {
      undoHeld([h]);
      Prefs.setString(_k22Steps, before);
      _changed();
    };
  }

  /// The four tables are made on the first sync; Profil and Tageswerte get
  /// their new columns once.
  Future<void> _ensure16(NotionApi api) async {
    if (pageId == null) return;
    foodDs ??= await _ensureDs(api, kFoodTitle, '🍎', foodSchema(), _k16Food);
    mealsDs ??= await _ensureDs(api, kMealsTitle, '🍽', mealsSchema(foodDs!), _k16Meals);
    routDs ??= await _ensureDs(api, kRoutTitle, '🔁', routSchema(), _k16Rout);
    rlogDs ??= await _ensureDs(api, kRlogTitle, '✔️', rlogSchema(routDs!), _k16Rlog);
    if (!Prefs.getBool(_k16ColsProfile, false) && profileDs != null) {
      await api.updateDataSource(profileDs!, {
        'Ernährungsziel': _sel(const [('halten', 'gray'), ('abnehmen', 'blue'), ('aufbauen', 'orange')]),
        'kcal-Ziel': _num(),
        'Eiweiß pro kg': _num(),
      });
      Prefs.setBool(_k16ColsProfile, true);
    }
    if (!Prefs.getBool(_k16ColsDays, false) && daysDs != null) {
      await api.updateDataSource(daysDs!, {'Verbrauch (kcal)': _num()});
      Prefs.setBool(_k16ColsDays, true);
    }
    // Paket 18 (Jonas, 05.12.): new columns once.
    if (!Prefs.getBool(_k18ColsRout, false) && routDs != null) {
      await api.updateDataSource(routDs!, routTaskCols());
      Prefs.setBool(_k18ColsRout, true);
    }
    if (!Prefs.getBool(_k18ColsProfile, false) && profileDs != null) {
      await api.updateDataSource(profileDs!, {
        'kcal-Abstand': _num(),
        'Kohlenhydrate-Ziel (g)': _num(),
        'Fett-Ziel (g)': _num(),
      });
      Prefs.setBool(_k18ColsProfile, true);
    }
    // Paket 22 (Jonas, 06.12.): Schrittziel and the steps of each day.
    if (!Prefs.getBool(_k22ColsProfile, false) && profileDs != null) {
      await api.updateDataSource(profileDs!, {'Schrittziel': _num()});
      Prefs.setBool(_k22ColsProfile, true);
    }
    if (!Prefs.getBool(_k22ColsDays, false) && daysDs != null) {
      await api.updateDataSource(daysDs!, {'Schritte': _num()});
      Prefs.setBool(_k22ColsDays, true);
    }
  }

  Future<void> _pull16(NotionApi api, {required bool full}) async {
    Future<void> one(Mirror m, String? ds, String prefKey, void Function() forget) async {
      if (ds == null) return;
      try {
        await m.pull(api, ds, full: full);
      } on NotionError catch (e) {
        if (e.status != 400 && e.status != 404) rethrow;
        // Table gone: made again on the next sync.
        await m.clear();
        Prefs.setString(prefKey, '');
        forget();
      }
    }

    await one(mFood, foodDs, _k16Food, () => foodDs = null);
    await one(mMeals, mealsDs, _k16Meals, () => mealsDs = null);
    await one(mRout, routDs, _k16Rout, () => routDs = null);
    await one(mRlog, rlogDs, _k16Rlog, () => rlogDs = null);
  }

  // ── writes ──

  /// A meal. [foodPid] links an own food; [foodLid] a food queued just
  /// before (made in the same sync, see 'food').
  Held queueMeal(String lid,
          {required String name,
          required DateTime at,
          String? kind,
          String? foodPid,
          String? foodLid,
          num? grams,
          num? kcal,
          num? protein,
          num? carbs,
          num? fat}) =>
      _hold9({
        'op': 'meal', 'lid': lid, 'name': name, 't': at.millisecondsSinceEpoch, 'art': kind,
        'fpid': foodPid, 'flid': foodLid, 'g': grams, 'kcal': kcal, 'p': protein, 'c': carbs, 'f': fat,
      }, (_) => false);

  Held queueMealDelete(String pid) =>
      _hold9({'op': 'meal_del', 'pid': pid}, (_) => false);

  /// A food picked from Open Food Facts (or typed), kept in "Lebensmittel".
  Held queueFood(String lid,
          {required String name,
          String brand = '',
          String code = '',
          num? kcal,
          num? protein,
          num? carbs,
          num? fat,
          num? portion,
          String source = 'Open Food Facts'}) =>
      _hold9({
        'op': 'food', 'lid': lid, 'name': name, 'brand': brand, 'code': code, 'kcal': kcal,
        'p': protein, 'c': carbs, 'f': fat, 'portion': portion, 'src': source,
      }, (_) => false);

  /// A routine, new or changed (full content, latest wins).
  Held queueRoutine(String lid, String? pid, Map<String, Object?> f) => _hold9(
      {'op': 'routine', 'lid': lid, 'pid': pid, 'f': f},
      (o) => o['op'] == 'routine' && o['lid'] == lid);

  Held queueRoutineDelete(String lid, String? pid) => _hold9(
      {'op': 'routine_del', 'lid': lid, 'pid': pid},
      (o) => o['op'] == 'routine' && o['lid'] == lid);

  /// A tick in "Routinen-Log". [rid] is the routine's page, or its local id
  /// while the routine itself still waits.
  Held queueRlog(String lid, String rid, String name, DateTime at) =>
      _hold9({'op': 'rlog', 'lid': lid, 'rid': rid, 'name': name, 't': at.millisecondsSinceEpoch}, (_) => false);

  Held queueRlogDelete(String pid) => _hold9({'op': 'rlog_del', 'pid': pid}, (_) => false);

  /// Notion page of something made in the app ('meal', 'food', 'routine',
  /// 'rlog' + local id), null while it waits.
  String? pageOf(String kind, String lid) => _sessionPages['$kind:$lid'];

  void _link(String key, String pid) {
    _sessionPages[key] = pid;
    Prefs.setString(NotionStore._kSessPages, jsonEncode(_sessionPages));
  }

  Future<void> _trash(NotionApi api, String pid, Mirror m) async {
    try {
      await api.trashPage(pid);
    } on NotionError catch (e) {
      if (e.status != 400 && e.status != 404) rethrow;
    }
    m.drop(pid);
    await m.save();
  }

  /// Paket 16/17 ops. Returns false for ops it does not know.
  Future<bool> _push16(NotionApi api, Map<String, dynamic> op, Map<String, int> count) async {
    void add(String k) => count[k] = (count[k] ?? 0) + 1;
    switch (op['op']) {
      case 'food':
        foodDs ??= await _ensureDs(api, kFoodTitle, '🍎', foodSchema(), _k16Food);
        final row = await api.createRow(foodDs!, {
          'Name': NotionApi.title('${op['name']}'),
          'Marke': NotionApi.text('${op['brand'] ?? ''}'),
          'Barcode': NotionApi.text('${op['code'] ?? ''}'),
          'kcal/100 g': NotionApi.number(op['kcal'] as num?),
          'Eiweiß/100 g': NotionApi.number(op['p'] as num?),
          'Kohlenhydrate/100 g': NotionApi.number(op['c'] as num?),
          'Fett/100 g': NotionApi.number(op['f'] as num?),
          'Portion (g)': NotionApi.number(op['portion'] as num?),
          'Quelle': NotionApi.select('${op['src'] ?? 'eigen'}'),
        });
        _link('food:${op['lid']}', '${row['id']}');
        mFood.put(NRow.fromPage(row));
        await mFood.save();
        add('Lebensmittel');
        return true;
      case 'meal':
        foodDs ??= await _ensureDs(api, kFoodTitle, '🍎', foodSchema(), _k16Food);
        mealsDs ??= await _ensureDs(api, kMealsTitle, '🍽', mealsSchema(foodDs!), _k16Meals);
        final food = (op['fpid'] as String?) ?? (op['flid'] == null ? null : _sessionPages['food:${op['flid']}']);
        num? r1(Object? v) => v is num ? (v * 10).round() / 10 : null;
        final row = await api.createRow(mealsDs!, {
          'Name': NotionApi.title('${op['name']}'),
          'Zeit': NotionApi.date(DateTime.fromMillisecondsSinceEpoch((op['t'] as num).toInt())),
          'Art': NotionApi.select(op['art'] as String?),
          if (food != null) 'Lebensmittel': NotionApi.relation([food]),
          'Menge (g)': NotionApi.number(r1(op['g'])),
          'kcal': NotionApi.number((op['kcal'] as num?)?.round()),
          'Eiweiß': NotionApi.number(r1(op['p'])),
          'Kohlenhydrate': NotionApi.number(r1(op['c'])),
          'Fett': NotionApi.number(r1(op['f'])),
        });
        _link('meal:${op['lid']}', '${row['id']}');
        mMeals.put(NRow.fromPage(row));
        await mMeals.save();
        add('Mahlzeit');
        return true;
      case 'meal_del':
        await _trash(api, '${op['pid']}', mMeals);
        return true;
      case 'routine':
        routDs ??= await _ensureDs(api, kRoutTitle, '🔁', routSchema(), _k16Rout);
        final lid = '${op['lid']}';
        final f = (op['f'] as Map?) ?? const {};
        final start = (f['start'] as num?)?.toInt();
        final props = <String, Object?>{
          'Name': NotionApi.title('${f['name'] ?? ''}'),
          'Art': NotionApi.select(f['kind'] as String?),
          'Rhythmus': NotionApi.select(f['rhythm'] as String?),
          'Anzahl': NotionApi.number(f['count'] as num?),
          'Wochentage': {
            'multi_select': [for (final d in (f['days'] as List? ?? const [])) {'name': '$d'}]
          },
          'Uhrzeit': NotionApi.text('${f['time'] ?? ''}'),
          'Aktiv': {'checkbox': f['active'] != false},
          'Bezug': NotionApi.text('${f['ref'] ?? ''}'),
          'Start': NotionApi.dateOnly(start == null ? null : DateTime.fromMillisecondsSinceEpoch(start)),
          // Paket 18c: values for the task a routine of kind "Aufgabe" makes.
          'Energie': NotionApi.select(f['energy'] as String?),
          'Aufwand': NotionApi.select(f['effort'] as String?),
          'Bereich': NotionApi.select(f['area'] as String?),
        };
        var pid = (op['pid'] as String?) ?? _sessionPages['routine:$lid'];
        Map<String, dynamic> row;
        if (pid != null) {
          try {
            row = await api.updatePage(pid, props);
          } on NotionError catch (e) {
            // Deleted in Notion: Notion wins, the change is dropped.
            if (e.status == 400 || e.status == 404) return true;
            rethrow;
          }
        } else {
          row = await api.createRow(routDs!, props);
          pid = '${row['id']}';
          _link('routine:$lid', pid);
        }
        mRout.put(NRow.fromPage(row));
        await mRout.save();
        add('Routine');
        return true;
      case 'routine_del':
        final pid = (op['pid'] as String?) ?? _sessionPages['routine:${op['lid']}'];
        if (pid != null) await _trash(api, pid, mRout);
        return true;
      case 'rlog':
        routDs ??= await _ensureDs(api, kRoutTitle, '🔁', routSchema(), _k16Rout);
        rlogDs ??= await _ensureDs(api, kRlogTitle, '✔️', rlogSchema(routDs!), _k16Rlog);
        final rid = '${op['rid']}';
        // Local ids start with "l" (never in a Notion id, which is hex).
        final routine = rid.startsWith('l') ? _sessionPages['routine:$rid'] : rid;
        final row = await api.createRow(rlogDs!, {
          'Name': NotionApi.title('${op['name']}'),
          if (routine != null) 'Routine': NotionApi.relation([routine]),
          'Datum': NotionApi.date(DateTime.fromMillisecondsSinceEpoch((op['t'] as num).toInt())),
        });
        _link('rlog:${op['lid']}', '${row['id']}');
        mRlog.put(NRow.fromPage(row));
        await mRlog.save();
        add('Routinen-Eintrag');
        return true;
      case 'steps_goal': // Paket 22
        add('Profil');
        await _writeProfileRow(api, {'Schrittziel': NotionApi.number(op['v'] as num?)});
        return true;
      case 'goals':
        add('Profil');
        final g = (op['f'] as Map?) ?? const {};
        await _writeProfileRow(api, {
          'Ernährungsziel': NotionApi.select(g['goal'] as String?),
          'kcal-Ziel': NotionApi.number(g['kcal'] as num?),
          'Eiweiß pro kg': NotionApi.number(g['prot'] as num?),
          'kcal-Abstand': NotionApi.number(g['delta'] as num?),
          'Kohlenhydrate-Ziel (g)': NotionApi.number(g['carbs'] as num?),
          'Fett-Ziel (g)': NotionApi.number(g['fat'] as num?),
        });
        return true;
      case 'rlog_del':
        await _trash(api, '${op['pid']}', mRlog);
        return true;
    }
    return false;
  }
}
