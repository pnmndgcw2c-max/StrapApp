// Paket 9 (Jonas, 01.12.): Notion stands above everything. What Jonas enters
// or what the app keeps as a result lives in Notion; the app shows a mirror
// of it and passes on to OpenStrap what OpenStrap needs. Raw band data stays
// with OpenStrap and never comes from Notion.
//
// This part holds the new tables (Einheiten, Übungen, Sätze, Schlaf,
// Tageswerte, Messwerte), the mirrors of all tables the app reads, the
// one-time copies (exercise catalogue, Messwerte, past nights and days) and
// the overlay that makes Woche/Monat read Notion instead of the band.

part of 'opgg_sync.dart';

const kUnitsTitle = 'Einheiten', kExTitle = 'Übungen', kSetsTitle = 'Sätze';
const kSleepTitle = 'Schlaf', kDaysTitle = 'Tageswerte', kMetricsTitle = 'Messwerte';

const _k9Units = 'opgg_notion_units_ds', _k9Ex = 'opgg_notion_ex_ds', _k9Sets = 'opgg_notion_sets_ds';
const _k9Sleep = 'opgg_notion_sleep_ds', _k9Days = 'opgg_notion_days_ds', _k9Metrics = 'opgg_notion_metrics_ds';
const _k9ColsSess = 'opgg_p9_cols_sessions', _k9ColsTrain = 'opgg_p9_cols_train', _k9ColsProfile = 'opgg_p9_cols_profile';
const _k9ExSeeded = 'opgg_p9_ex_seeded', _k9MetricsSeeded = 'opgg_p9_metrics_seeded';
const _k9NightsWritten = 'opgg_p9_nights_written', _k9DaysWritten = 'opgg_p9_days_written';
const _k9NightsSig = 'opgg_p9_nights_sig', _k9DaysSig = 'opgg_p9_days_sig';
const _k9Backfilled = 'opgg_p9_backfilled';
const _k21SleepArt = 'opgg_p21_sleep_art'; // Paket 21a: column "Art" in "Schlaf"
const _k28TrainRest = 'opgg_p28_train_rest'; // Paket 28: column "Satzpausen (min)" in "Trainings"
const _k31TrainKcal = 'opgg_p31_train_kcal'; // Paket 31: columns "kcal" and "Zonen (min)" in "Trainings"

/// Paket 21a: "Art" in "Schlaf" tells a night from a nap (empty = night).
const kArtNight = 'Nacht', kArtNap = 'Nickerchen';
const _k10MetricsRepaired = 'opgg_p10_metrics_repaired';

// ── schemas ────────────────────────────────────────────────────────────────────

/// Name and exercises of a unit. "Übungen" is one text column, one exercise
/// per piece: "Bankdrücken · 3 × 10 · 60 kg; Klimmzüge · 3 × 8 · KG".
Map<String, Object?> unitsSchema() => {
      'Name': {'title': {}},
      'Übungen': {'rich_text': {}},
    };

/// The exercise catalogue (OpenStrap's copied once, own ones added).
Map<String, Object?> exSchema() => {
      'Name': {'title': {}},
      'Schlüssel': {'rich_text': {}},
      'Körpergewicht': {'checkbox': {}},
      'Gruppe': {'rich_text': {}},
    };

/// One row per set, linked to its training.
Map<String, Object?> setsSchema(String trainDs) => {
      'Name': {'title': {}},
      'Training': {
        'relation': {
          'data_source_id': trainDs,
          'type': 'single_property',
          'single_property': {},
        }
      },
      'Übung': {'rich_text': {}},
      'Schlüssel': {'rich_text': {}},
      'Gewicht (kg)': _num(),
      'Wiederholungen': _num(),
      'Nr': _num(),
      'Zeit': {'date': {}},
    };

/// One row per night, as OpenStrap scored it.
Map<String, Object?> sleepSchema() => {
      'Name': {'title': {}},
      'Datum': {'date': {}},
      'Zeit': {'date': {}},
      'Dauer (min)': _num(),
      'Tief (min)': _num(),
      'REM (min)': _num(),
      'Leicht (min)': _num(),
      'Wach (min)': _num(),
      'Effizienz (%)': _num(),
      'HRV (ms)': _num(),
      'Ruhepuls': _num(),
      'Atmung': _num(),
      'Art': _sel(const [(kArtNight, 'blue'), (kArtNap, 'purple')]), // Paket 21a
    };

/// One row per day: the three sides of the energy triangle and the energy.
Map<String, Object?> daysSchema() => {
      'Name': {'title': {}},
      'Datum': {'date': {}},
      'Recovery': _num(),
      'Stress': _num(),
      'Ruhe': _num(),
      'Schlaf (%)': _num(),
      'Energie': _num(),
      'Verbrauch (kcal)': _num(),
    };

/// The Körper chips.
Map<String, Object?> metricsSchema() => {
      'Name': {'title': {}},
      'Einheit': {'rich_text': {}},
      'Schrittweite': _num(),
      'Reihenfolge': _num(),
    };

// ── what the other screens hand in ───────────────────────────────────────────

typedef ExSeed = ({String key, String name, bool bw, String group});
typedef MetricSeed = ({String name, String unit, double step});

/// Paket 10: a held write and the op it replaced (for Rückgängig).
typedef Held = ({String uid, Map<String, dynamic>? prev});

/// The sync summary line ("2 Aufgaben, 1 Training, 3 Sätze").
const _kNouns = {
  'Aufgabe': 'Aufgaben', 'Session': 'Sessions', 'Training': 'Trainings', 'Satz': 'Sätze',
  'Körperwert': 'Körperwerte', 'Profil': 'Profil', 'Einheit': 'Einheiten', 'Übung': 'Übungen',
  'Messwert': 'Messwerte', 'Nacht': 'Nächte', 'Tag': 'Tageswerte',
  'Mahlzeit': 'Mahlzeiten', 'Routine': 'Routinen', 'Routinen-Eintrag': 'Routinen-Einträge',
  'Tagebuch-Eintrag': 'Tagebuch-Einträge', 'Tagebuch-Tag': 'Tagebuch-Tage', 'Einfluss': 'Einflüsse',
  'Krankheit': 'Krankheiten', 'Ziel': 'Ziele', 'Hinweis': 'Hinweise', // Paket 27
};

String syncSummary(Map<String, int> n) => [
      for (final e in n.entries)
        if (e.value > 0) '${e.value} ${e.value == 1 ? e.key : (_kNouns[e.key] ?? e.key)}'
    ].join(', ');

String _day(DateTime d) => '${d.year}-${_p2(d.month)}-${_p2(d.day)}';
String _p2(int v) => v.toString().padLeft(2, '0');
Set<String> _set(String k) {
  try {
    final j = jsonDecode(Prefs.getString(k, '[]'));
    return {if (j is List) for (final x in j) '$x'};
  } catch (_) {
    return {};
  }
}

Map<String, String> _map(String k) {
  try {
    final j = jsonDecode(Prefs.getString(k, '{}'));
    return {if (j is Map) for (final e in j.entries) '${e.key}': '${e.value}'};
  } catch (_) {
    return {};
  }
}

extension NotionMirrors on NotionStore {
  List<Mirror> get _mirrors => [mSessions, mTrain, mSets, mUnits, mEx, mSleep, mDays, mMetrics, mReports, ..._mirrors16, ..._mirrors27];

  /// Paket 21a: the rows of "Schlaf" that are nights (naps have "Art" =
  /// Nickerchen and never stand in for a night).
  Iterable<NRow> get nightRows => mSleep.rows.where((r) => r.s('Art') != kArtNap);

  /// Paket 21a: a detected nap that Jonas took over → its own row in
  /// "Schlaf" with "Art" = Nickerchen. No undo window: OpenStrap has already
  /// saved it.
  void queueNap({required String id, required DateTime start, required DateTime end}) {
    if (!configured) return;
    queue = [
      ...queue,
      {
        'op': 'nap', 'uid': 'nap${DateTime.now().microsecondsSinceEpoch}', 'nb': 0,
        'id': id, 'a': start.millisecondsSinceEpoch, 'b': end.millisecondsSinceEpoch,
      }
    ];
    _persistQueue();
    syncSoon();
  }

  /// Paket 9: the last mirror, shown at once on start.
  Future<void> loadMirrors() async {
    for (final m in _mirrors) {
      await m.load();
    }
    unitsDs = NotionStore._nz(Prefs.getString(_k9Units, ''));
    exDs = NotionStore._nz(Prefs.getString(_k9Ex, ''));
    setsDs = NotionStore._nz(Prefs.getString(_k9Sets, ''));
    sleepDs = NotionStore._nz(Prefs.getString(_k9Sleep, ''));
    daysDs = NotionStore._nz(Prefs.getString(_k9Days, ''));
    metricsDs = NotionStore._nz(Prefs.getString(_k9Metrics, ''));
    _load16();
    _load27();
    mirrorsLoaded = true;
    mirrorStamp++;
    _changed();
  }

  Future<void> _clearMirrors() async {
    for (final m in _mirrors) {
      await m.clear();
    }
    for (final k in [_k9Units, _k9Ex, _k9Sets, _k9Sleep, _k9Days, _k9Metrics]) {
      Prefs.setString(k, '');
    }
    for (final k in [_k9ColsSess, _k9ColsTrain, _k9ColsProfile, _k9ExSeeded, _k9MetricsSeeded, _k9Backfilled, _k21SleepArt]) {
      Prefs.setBool(k, false);
    }
    for (final k in [_k9NightsWritten, _k9DaysWritten, _k9NightsSig, _k9DaysSig]) {
      Prefs.setString(k, '');
    }
    unitsDs = exDs = setsDs = sleepDs = daysDs = metricsDs = null;
    _clear16();
    _clear27();
    mirrorStamp++;
  }

  /// The tables the app reads are made on the first sync; older tables get
  /// their new columns once.
  Future<void> _ensure9(NotionApi api) async {
    if (pageId == null) return;
    trainDs ??= await _ensureDs(api, kTrainTitle, '🏋️', trainSchema(), NotionStore._kTrainDs);
    unitsDs ??= await _ensureDs(api, kUnitsTitle, '📋', unitsSchema(), _k9Units);
    exDs ??= await _ensureDs(api, kExTitle, '💪', exSchema(), _k9Ex);
    setsDs ??= await _ensureDs(api, kSetsTitle, '🔢', setsSchema(trainDs!), _k9Sets);
    sleepDs ??= await _ensureDs(api, kSleepTitle, '🌙', sleepSchema(), _k9Sleep);
    daysDs ??= await _ensureDs(api, kDaysTitle, '📅', daysSchema(), _k9Days);
    metricsDs ??= await _ensureDs(api, kMetricsTitle, '📐', metricsSchema(), _k9Metrics);
    if (!Prefs.getBool(_k9ColsSess, false) && sessionsDs != null) {
      await api.updateDataSource(sessionsDs!, {'Ø Puls': _num()});
      Prefs.setBool(_k9ColsSess, true);
    }
    if (!Prefs.getBool(_k9ColsTrain, false)) {
      await api.updateDataSource(trainDs!, {
        'Einheit': _sel(const []),
        'Anzahl Pausen': _num(),
        'Pausen gesamt (min)': _num(),
      });
      Prefs.setBool(_k9ColsTrain, true);
    }
    if (!Prefs.getBool(_k9ColsProfile, false) && profileDs != null) {
      await api.updateDataSource(profileDs!, {'Trainings pro Woche': _num()});
      Prefs.setBool(_k9ColsProfile, true);
    }
    // Paket 28: rest between sets, apart from the real pauses.
    if (!Prefs.getBool(_k28TrainRest, false)) {
      await api.updateDataSource(trainDs!, {'Satzpausen (min)': _num()});
      Prefs.setBool(_k28TrainRest, true);
    }
    // Paket 31 (30c, bestätigt Jonas 10.12.): kcal and minutes per zone.
    if (!Prefs.getBool(_k31TrainKcal, false)) {
      await api.updateDataSource(trainDs!, {'kcal': _num(), 'Zonen (min)': {'rich_text': {}}});
      Prefs.setBool(_k31TrainKcal, true);
    }
    // Paket 21a: "Art" tells a nap from a night (rows without it are nights).
    if (!Prefs.getBool(_k21SleepArt, false)) {
      await api.updateDataSource(sleepDs!, {'Art': sleepSchema()['Art']});
      Prefs.setBool(_k21SleepArt, true);
    }
  }

  /// Pulls every mirrored table: whole on start and about hourly, else only
  /// what changed since the last pull.
  Future<void> _pull9(NotionApi api, {required bool full}) async {
    Future<void> one(Mirror m, String? ds, {bool whole = false}) async {
      if (ds == null) return;
      try {
        await m.pull(api, ds, full: full || whole);
      } on NotionError catch (e) {
        if (e.status != 400 && e.status != 404) rethrow;
        await m.clear(); // table gone: made again on the next sync
      }
    }

    await one(mSessions, sessionsDs);
    await one(mTrain, trainDs);
    await one(mSets, setsDs);
    await one(mUnits, unitsDs);
    await one(mEx, exDs);
    await one(mMetrics, metricsDs, whole: !metricsSeeded); // F21: the copy checks the whole table
    await one(mReports, reportsDs);
    await one(mSleep, sleepDs);
    await one(mDays, daysDs);
    mirrorStamp++;
  }

  /// OpenStrap's exercise catalogue goes to "Übungen" once (in pieces of
  /// 60 per sync, so a sync never waits minutes).
  Future<int> _seedExercises(NotionApi api) async {
    if (exDs == null || exCatalog == null || Prefs.getBool(_k9ExSeeded, false)) return 0;
    final have = {for (final r in mEx.rows) r.s('Schlüssel') ?? '', for (final r in mEx.rows) (r.s('Name') ?? '').toLowerCase()};
    final todo = [
      for (final e in exCatalog!())
        if (!have.contains(e.key) && !have.contains(e.name.toLowerCase())) e
    ];
    var n = 0;
    for (final e in todo.take(60)) {
      final row = await api.createRow(exDs!, {
        'Name': NotionApi.title(e.name),
        'Schlüssel': NotionApi.text(e.key),
        'Körpergewicht': {'checkbox': e.bw},
        'Gruppe': NotionApi.text(e.group),
      });
      mEx.put(NRow.fromPage(row));
      n++;
    }
    if (todo.length <= 60) Prefs.setBool(_k9ExSeeded, true);
    if (n > 0) await mEx.save();
    return n;
  }

  /// F21: the chips follow "Messwerte" only once the one-time copy (and the
  /// one-time repair of b37) is done.
  bool get metricsSeeded => Prefs.getBool(_k9MetricsSeeded, false) && Prefs.getBool(_k10MetricsRepaired, false);

  /// The Körper values the app has go to "Messwerte" once (Gewicht,
  /// Körperfett, Taille and own values with entries). F21: b36 copied only
  /// what the chips showed mid-copy (Gewicht); the copy runs once more to add
  /// what is missing.
  Future<int> _seedMetrics(NotionApi api) async {
    if (metricsDs == null || metricsSeed == null || metricsSeeded) return 0;
    final have = {for (final r in mMetrics.rows) (r.s('Name') ?? '').toLowerCase()};
    var n = 0, i = 0;
    for (final m in metricsSeed!()) {
      i++;
      if (have.contains(m.name.toLowerCase())) continue;
      final row = await api.createRow(metricsDs!, {
        'Name': NotionApi.title(m.name),
        'Einheit': NotionApi.text(m.unit),
        'Schrittweite': NotionApi.number(m.step),
        'Reihenfolge': NotionApi.number(i),
      });
      mMetrics.put(NRow.fromPage(row));
      n++;
    }
    Prefs.setBool(_k9MetricsSeeded, true);
    Prefs.setBool(_k10MetricsRepaired, true);
    if (n > 0) await mMetrics.save();
    mirrorStamp++;
    _changed();
    return n;
  }

  // ── Schlaf + Tageswerte (written by the app from OpenStrap) ──

  /// Writes nights and days OpenStrap has scored. A date is made once; when
  /// OpenStrap recomputes, the row is updated. A row Jonas deleted in Notion
  /// is not made again. The very first time every stored night and day goes
  /// over (in pieces of 80 rows per sync). Missing values stay empty.
  Future<(int, int)> _writeNights(NotionApi api) async {
    final band = bandDay?.call();
    final r = repo;
    if (band == null || r == null || sleepDs == null || daysDs == null) return (0, 0);
    final backfill = !Prefs.getBool(_k9Backfilled, false);
    final wroteN = _set(_k9NightsWritten), wroteD = _set(_k9DaysWritten);
    final sigN = _map(_k9NightsSig), sigD = _map(_k9DaysSig);
    final today = DateTime.now();
    final t0 = DateTime(today.year, today.month, today.day);
    // Dates OpenStrap has a value for (sleep, recovery or stress).
    final dates = <String>{};
    for (final k in const ['sleep', 'recovery', 'stress']) {
      for (final p in band.series[k] ?? const <TrendPoint>[]) {
        final d = DateTime.fromMillisecondsSinceEpoch(p.t * 1000);
        if (!backfill && t0.difference(DateTime(d.year, d.month, d.day)).inDays > 3) continue;
        dates.add(_day(d));
      }
    }
    final sorted = dates.toList()..sort();
    Map<String, ({int onset, int wake})> windows = {};
    try {
      for (final w in await r.sleepWindows(days: backfill ? 400 : 5)) {
        final on = (w['onset_ts'] as num?)?.toInt(), wk = (w['wake_ts'] as num?)?.toInt();
        if (on != null && wk != null) windows['${w['date']}'] = (onset: on, wake: wk);
      }
    } catch (_) {}
    final rowN = {for (final x in nightRows) if (x.start('Datum') case final d?) _day(d): x};
    final rowD = {for (final x in mDays.rows) if (x.start('Datum') case final d?) _day(d): x};
    final need = sleepNeed?.call() ?? 480.0;
    var nN = 0, nD = 0, budget = 80;
    num? r1(double? v) => v == null ? null : (v * 10).round() / 10;
    // F23: tonight's night (and its day) only once OpenStrap has finished
    // scoring it; before that the values are provisional (½ h in the morning).
    final st = band.today.status;
    final todayReady = st != null && st.overnightReady && (st.overnightDay == null || st.overnightDay == _day(t0));
    for (final ds in sorted.reversed) {
      if (budget <= 0) break;
      if (ds == _day(t0) && !todayReady) continue;
      final day = DateTime.parse(ds);
      // ── Schlaf ──
      final dur = band.on('sleep', day);
      if (dur != null) {
        Map<String, dynamic> v2 = const {};
        try {
          v2 = await r.getDaySleepV2(ds);
        } catch (_) {}
        // F23: first to last real sleep; the window only when stages are missing.
        final w = sleepSpan(v2['hypnogram']) ?? windows[ds];
        final eff = band.on('efficiency', day);
        final vals = <String, num?>{
          'Dauer (min)': dur.round(),
          'Tief (min)': band.on('deep', day)?.round(),
          'REM (min)': band.on('rem', day)?.round(),
          'Leicht (min)': band.on('light', day)?.round(),
          'Wach (min)': (v2['awake_min'] as num?)?.round(),
          'Effizienz (%)': eff?.round(),
          'HRV (ms)': band.on('hrv', day)?.round(),
          'Ruhepuls': band.on('resting_hr', day)?.round(),
          'Atmung': r1(band.on('resp_rate', day)),
        };
        final sig = jsonEncode([vals, w?.onset, w?.wake]);
        final props = <String, Object?>{
          'Name': NotionApi.title('Nacht zum ${wdDm(day)}'),
          'Datum': NotionApi.dateOnly(day),
          'Zeit': w == null
              ? NotionApi.date(null)
              : NotionApi.date(DateTime.fromMillisecondsSinceEpoch(w.onset * 1000),
                  DateTime.fromMillisecondsSinceEpoch(w.wake * 1000)),
          for (final e in vals.entries) e.key: NotionApi.number(e.value),
        };
        final row = rowN[ds];
        if (row != null && sigN[ds] != sig) {
          mSleep.put(NRow.fromPage(await api.updatePage(row.id, props)));
          sigN[ds] = sig;
          nN++;
          budget--;
        } else if (row == null && !wroteN.contains(ds)) {
          mSleep.put(NRow.fromPage(await api.createRow(sleepDs!, props)));
          wroteN.add(ds);
          sigN[ds] = sig;
          nN++;
          budget--;
        }
      }
      // ── Tageswerte ──
      final rec = band.on('recovery', day), st = band.on('stress', day);
      if (rec != null || st != null || dur != null || band.on('calories_total', day) != null || band.on('steps', day) != null) {
        final calm = st == null ? null : (100 - st).clamp(0.0, 100.0);
        final slp = dur == null ? null : (dur / need * 100).clamp(0.0, 100.0);
        final en = rec != null && calm != null && slp != null ? (rec.clamp(0.0, 100.0) + calm + slp) / 3 : null;
        final vals = <String, num?>{
          'Recovery': rec?.round(),
          'Stress': st?.round(),
          'Ruhe': calm?.round(),
          'Schlaf (%)': slp?.round(),
          'Energie': en?.round(),
          // Paket 16: OpenStrap's estimate (Grundumsatz + Puls), only for
          // finished days (today's grows all day).
          'Verbrauch (kcal)': ds == _day(t0) ? null : band.on('calories_total', day)?.round(),
          // Paket 22: the band's steps, only for finished days.
          'Schritte': ds == _day(t0) ? null : band.on('steps', day)?.round(),
        };
        final sig = jsonEncode(vals);
        final props = <String, Object?>{
          'Name': NotionApi.title(wdDm(day)),
          'Datum': NotionApi.dateOnly(day),
          for (final e in vals.entries) e.key: NotionApi.number(e.value),
        };
        final row = rowD[ds];
        if (row != null && sigD[ds] != sig) {
          mDays.put(NRow.fromPage(await api.updatePage(row.id, props)));
          sigD[ds] = sig;
          nD++;
          budget--;
        } else if (row == null && !wroteD.contains(ds)) {
          mDays.put(NRow.fromPage(await api.createRow(daysDs!, props)));
          wroteD.add(ds);
          sigD[ds] = sig;
          nD++;
          budget--;
        }
      }
    }
    Prefs.setString(_k9NightsWritten, jsonEncode(wroteN.toList()));
    Prefs.setString(_k9DaysWritten, jsonEncode(wroteD.toList()));
    Prefs.setString(_k9NightsSig, jsonEncode(sigN));
    Prefs.setString(_k9DaysSig, jsonEncode(sigD));
    if (budget > 0) Prefs.setBool(_k9Backfilled, true);
    if (nN > 0) await mSleep.save();
    if (nD > 0) await mDays.save();
    return (nN, nD);
  }

  /// Woche/Monat and the reports read Notion ("Schlaf", "Tageswerte"): the
  /// band's series are replaced by the rows, except today until its row is
  /// there. Without Notion the band data stays as it was.
  OpggDay overlay(OpggDay band) {
    if (!configured || (sleepDs == null && daysDs == null)) return band;
    final now = DateTime.now();
    final today = _day(now);
    final s = <String, List<TrendPoint>>{...band.series};
    // F23: a provisional night (OpenStrap still scoring) is not shown either.
    final st = band.today.status;
    final todayReady = st != null && st.overnightReady && (st.overnightDay == null || st.overnightDay == today);
    // F22: a row the app once wrote and that is gone now was deleted in
    // Notion; then the band must not stand in for it.
    void fill(Iterable<NRow> rows, Map<String, String> cols, Set<String> written) {
      final byKey = <String, List<TrendPoint>>{for (final k in cols.values) k: []};
      final have = <String>{};
      for (final r in rows) {
        final d = r.start('Datum');
        if (d == null) continue;
        have.add(_day(d));
        final t = DateTime(d.year, d.month, d.day).millisecondsSinceEpoch ~/ 1000;
        for (final e in cols.entries) {
          final v = r.n(e.key);
          if (v != null) byKey[e.value]!.add(TrendPoint(t, v.toDouble()));
        }
      }
      for (final k in cols.values) {
        final pts = byKey[k]!;
        // Today from the band until its row is in Notion.
        if (todayReady && !have.contains(today) && !written.contains(today)) {
          for (final p in band.series[k] ?? const <TrendPoint>[]) {
            if (_day(DateTime.fromMillisecondsSinceEpoch(p.t * 1000)) == today) pts.add(p);
          }
        }
        pts.sort((a, b) => a.t.compareTo(b.t));
        s[k] = pts;
      }
    }

    if (sleepDs != null) {
      fill(nightRows, const {
        'Dauer (min)': 'sleep',
        'Tief (min)': 'deep',
        'REM (min)': 'rem',
        'Leicht (min)': 'light',
        'Effizienz (%)': 'efficiency',
        'HRV (ms)': 'hrv',
        'Ruhepuls': 'resting_hr',
        'Atmung': 'resp_rate',
      }, _set(_k9NightsWritten));
    }
    if (daysDs != null) fill(mDays.rows, const {'Recovery': 'recovery', 'Stress': 'stress'}, _set(_k9DaysWritten));
    // Puls heute: the night from "Schlaf" (no band night).
    ({int onset, int wake})? night;
    for (final r in nightRows) {
      final a = r.start('Zeit'), b = r.end('Zeit');
      if (a == null || b == null) continue;
      if (night == null || b.millisecondsSinceEpoch ~/ 1000 > night.wake) {
        night = (onset: a.millisecondsSinceEpoch ~/ 1000, wake: b.millisecondsSinceEpoch ~/ 1000);
      }
    }
    return OpggDay(band.today, s,
        hr: band.hr,
        night: night,
        workouts: band.workouts,
        baseNeedMin: band.baseNeedMin,
        tonightNeedMin: band.tonightNeedMin,
        debtMin: band.debtMin,
        strainBonusMin: band.strainBonusMin,
        napCreditMin: band.napCreditMin);
  }

  /// Text of a saved report (its page in "Berichte").
  Future<String?> reportText(String pageId) async {
    if (_token == null) return null;
    try {
      return await NotionApi(_token!).pageText(pageId);
    } catch (_) {
      return null;
    }
  }

  // ── writes for the new tables ──

  /// Paket 10: every write is held for the undo window. [prev] is an op of
  /// the same Einheit it replaced (latest wins), put back on undo.
  Held _hold9(Map<String, dynamic> op, bool Function(Map<String, dynamic>) replaces) {
    final prev = queue.where(replaces).firstOrNull;
    final uid = '${op['op']}${DateTime.now().microsecondsSinceEpoch}';
    queue = [
      ...queue.where((o) => !replaces(o)),
      {...op, 'uid': uid, 'nb': NotionStore._held},
    ];
    _persistQueue();
    syncSoon();
    return (uid: uid, prev: prev);
  }

  /// Takes back held writes (newest first).
  void undoHeld(Iterable<Held> hs) {
    for (final h in hs.toList().reversed) {
      takeBack(h.uid, restore: h.prev);
    }
  }

  /// Einheit saved in the app (new or changed): full content, latest wins.
  Held queueUnit(String lid, String? pid, String name, String exText) => _hold9(
      {'op': 'unit', 'lid': lid, 'pid': pid, 'name': name, 'ex': exText},
      (o) => o['op'] == 'unit' && o['lid'] == lid);

  Held queueUnitDelete(String lid, String? pid) => _hold9(
      {'op': 'unit_del', 'lid': lid, 'pid': pid},
      (o) => o['op'] == 'unit' && o['lid'] == lid);

  /// Notion page of a unit made in the app (null while it waits).
  String? unitPage(String lid) => _sessionPages['unit:$lid'];

  Held? queueExercise(String key, String name, bool bw) {
    if (queue.any((o) => o['op'] == 'ex_add' && o['key'] == key)) return null;
    return _hold9({'op': 'ex_add', 'key': key, 'name': name, 'bw': bw}, (_) => false);
  }

  Held queueMetric(String name, String unit, double step, int order) =>
      _hold9({'op': 'metric_add', 'name': name, 'unit': unit, 'step': step, 'order': order}, (_) => false);

  /// Queue ops of the given kind (for "wartet auf Sync").
  Iterable<Map<String, dynamic>> pendingOps(String kind) => queue.where((o) => o['op'] == kind);

  /// Paket 9 ops. Returns false for ops it does not know.
  Future<bool> _push9(NotionApi api, Map<String, dynamic> op, Map<String, int> count) async {
    switch (op['op']) {
      case 'nap':
        // Paket 21a. Once per nap: the link remembers the row it made.
        sleepDs ??= await _ensureDs(api, kSleepTitle, '🌙', sleepSchema(), _k9Sleep);
        if (_sessionPages['nap:${op['id']}'] != null) return true;
        final a = DateTime.fromMillisecondsSinceEpoch((op['a'] as num).toInt());
        final b = DateTime.fromMillisecondsSinceEpoch((op['b'] as num).toInt());
        final row = await api.createRow(sleepDs!, {
          'Name': NotionApi.title('Nickerchen ${wdDm(a)} ${hhmm(a)}'),
          'Datum': NotionApi.dateOnly(a),
          'Zeit': NotionApi.date(a, b),
          'Dauer (min)': NotionApi.number(b.difference(a).inMinutes),
          'Art': NotionApi.select(kArtNap),
        });
        _sessionPages['nap:${op['id']}'] = '${row['id']}';
        Prefs.setString(NotionStore._kSessPages, jsonEncode(_sessionPages));
        mSleep.put(NRow.fromPage(row));
        await mSleep.save();
        count['Nickerchen'] = (count['Nickerchen'] ?? 0) + 1;
        return true;
      case 'unit':
        unitsDs ??= await _ensureDs(api, kUnitsTitle, '📋', unitsSchema(), _k9Units);
        final lid = '${op['lid']}';
        final props = {'Name': NotionApi.title('${op['name']}'), 'Übungen': NotionApi.longText('${op['ex']}')};
        var pid = (op['pid'] as String?) ?? _sessionPages['unit:$lid'];
        Map<String, dynamic>? row;
        if (pid != null) {
          try {
            row = await api.updatePage(pid, props);
          } on NotionError catch (e) {
            // Deleted in Notion: Notion wins, the change is dropped.
            if (e.status == 400 || e.status == 404) return true;
            rethrow;
          }
        } else {
          row = await api.createRow(unitsDs!, props);
          pid = '${row['id']}';
          _sessionPages['unit:$lid'] = pid;
          Prefs.setString(NotionStore._kSessPages, jsonEncode(_sessionPages));
        }
        mUnits.put(NRow.fromPage(row));
        await mUnits.save();
        count['Einheit'] = (count['Einheit'] ?? 0) + 1;
        return true;
      case 'unit_del':
        final pid = (op['pid'] as String?) ?? _sessionPages['unit:${op['lid']}'];
        if (pid != null) {
          try {
            await api.trashPage(pid);
          } on NotionError catch (e) {
            if (e.status != 400 && e.status != 404) rethrow;
          }
          mUnits.drop(pid);
          await mUnits.save();
        }
        return true;
      case 'ex_add':
        exDs ??= await _ensureDs(api, kExTitle, '💪', exSchema(), _k9Ex);
        if (mEx.rows.any((r) => r.s('Schlüssel') == op['key'])) return true;
        final row = await api.createRow(exDs!, {
          'Name': NotionApi.title('${op['name']}'),
          'Schlüssel': NotionApi.text('${op['key']}'),
          'Körpergewicht': {'checkbox': op['bw'] == true},
          'Gruppe': NotionApi.text('eigene'),
        });
        mEx.put(NRow.fromPage(row));
        await mEx.save();
        count['Übung'] = (count['Übung'] ?? 0) + 1;
        return true;
      case 'metric_add':
        metricsDs ??= await _ensureDs(api, kMetricsTitle, '📐', metricsSchema(), _k9Metrics);
        final row = await api.createRow(metricsDs!, {
          'Name': NotionApi.title('${op['name']}'),
          'Einheit': NotionApi.text('${op['unit']}'),
          'Schrittweite': NotionApi.number(op['step'] as num?),
          'Reihenfolge': NotionApi.number(op['order'] as num?),
        });
        mMetrics.put(NRow.fromPage(row));
        await mMetrics.save();
        count['Messwert'] = (count['Messwert'] ?? 0) + 1;
        return true;
    }
    return false;
  }

  /// A finished workout: one row in "Trainings", then one row per set in
  /// "Sätze". The op remembers how far it got, so a retry never doubles.
  Future<void> _pushTraining(NotionApi api, Map<String, dynamic> op, Map<String, int> count) async {
    trainDs ??= await _ensureDs(api, kTrainTitle, '🏋️', trainSchema(), NotionStore._kTrainDs);
    final a = DateTime.fromMillisecondsSinceEpoch((op['a'] as num).toInt());
    final tpl = op['tpl'] as String?;
    var tid = op['tid'] as String?;
    if (tid == null) {
      final row = await api.createRow(trainDs!, {
        'Name': NotionApi.title('${tpl ?? 'Training'} · ${a.day}.${a.month}.'),
        if (tpl != null) 'Einheit': NotionApi.select(tpl),
        'Zeit': NotionApi.date(a, DateTime.fromMillisecondsSinceEpoch((op['b'] as num).toInt())),
        'Dauer (min)': NotionApi.number(op['dur'] as num?),
        'Pausen (min)': NotionApi.number(op['pause'] as num?),
        'Pausen gesamt (min)': NotionApi.number(op['pause'] as num?),
        'Anzahl Pausen': NotionApi.number(op['np'] as num?),
        'Satzpausen (min)': NotionApi.number(op['rest'] as num?),
        'Volumen (kg)': NotionApi.number((op['vol'] as num?)?.round()),
        'Satzanzahl': NotionApi.number(op['n'] as num?),
        'Sätze': NotionApi.longText('${op['sets'] ?? ''}'),
        'Ø Puls': NotionApi.number(op['avg'] as num?),
        'Max Puls': NotionApi.number(op['max'] as num?),
        'Strain': NotionApi.number(op['strain'] == null ? null : ((op['strain'] as num) * 10).round() / 10),
        'kcal': NotionApi.number((op['kcal'] as num?)?.round()),
        if (op['zones'] != null) 'Zonen (min)': NotionApi.text('${op['zones']}'),
      });
      tid = '${row['id']}';
      op['tid'] = tid;
      _persistQueue();
      mTrain.put(NRow.fromPage(row));
      _sessionPages['train:${op['id']}'] = tid;
      Prefs.setString(NotionStore._kSessPages, jsonEncode(_sessionPages));
      count['Training'] = (count['Training'] ?? 0) + 1;
    }
    final sl = [for (final s in (op['sl'] as List? ?? const [])) if (s is Map) s];
    if (sl.isNotEmpty) {
      setsDs ??= await _ensureDs(api, kSetsTitle, '🔢', setsSchema(trainDs!), _k9Sets);
      var done = (op['sd'] as num?)?.toInt() ?? 0;
      for (var i = done; i < sl.length; i++) {
        final s = sl[i];
        final kg = s['kg'] as num?;
        final reps = (s['r'] as num?)?.toInt();
        final row = await api.createRow(setsDs!, {
          'Name': NotionApi.title('${s['n']} · $reps × ${kg == null ? 'KG' : '${de(kg, kg % 1 == 0 ? 0 : 1)} kg'}'),
          'Training': NotionApi.relation([tid]),
          'Übung': NotionApi.text('${s['n']}'),
          'Schlüssel': NotionApi.text('${s['k']}'),
          'Gewicht (kg)': NotionApi.number(kg),
          'Wiederholungen': NotionApi.number(reps),
          'Nr': NotionApi.number(i + 1),
          'Zeit': NotionApi.date(DateTime.fromMillisecondsSinceEpoch((s['t'] as num?)?.toInt() ?? 0)),
        });
        mSets.put(NRow.fromPage(row));
        done = i + 1;
        op['sd'] = done;
        _persistQueue();
        count['Satz'] = (count['Satz'] ?? 0) + 1;
      }
      await mSets.save();
    }
    await mTrain.save();
    addLog('Notion', true, 'Training gespeichert: ${tpl ?? 'Training'}');
  }
}
