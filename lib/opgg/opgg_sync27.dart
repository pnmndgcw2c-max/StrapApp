// Paket 27 (Jonas, 06.12.): Tagebuch and Gesundheit. Six new tables on the
// Notion page: Tagebuch (one row per influence and day), Tagebuch-Tage (mood
// and free text per day), Einflüsse (the chips, like Messwerte), Krankheiten,
// Ziele (one row per value) and Hinweise (OpenStrap's health exceptions and
// what came of them). Notion is the source like Paket 9/16: the app keeps a
// mirror, writes go through the queue and are held for the undo window, rows
// deleted in Notion disappear.
//
// All six tables share one generic row model ([Rec]) and one pair of ops
// ('p27' = create or change, 'p27_del' = delete), described by [kP27].

part of 'opgg_sync.dart';

const kDiaryTitle = 'Tagebuch', kDiaryDaysTitle = 'Tagebuch-Tage', kInflTitle = 'Einflüsse';
const kIllTitle = 'Krankheiten', kHGoalsTitle = 'Ziele', kHintsTitle = 'Hinweise';

const kMoods = ['schlecht', 'mäßig', 'okay', 'gut', 'super'];
const kIllKinds = ['Erkältung', 'Grippe', 'Kopfschmerzen', 'Magen-Darm', 'Verletzung'];
const kIllLevels = ['leicht', 'mittel', 'stark'];
const kGoalKinds = ['höchstens', 'mindestens', 'Bereich'];
const kHintResults = ['offen', 'wurde krank', 'war nichts'];

/// The six influences "Einflüsse" starts with (name, unit, yes/no).
const kInflSeed = [
  ('Koffein', 'Tassen', false),
  ('Alkohol', 'Gläser', false),
  ('Spätes Essen', '', true),
  ('Bildschirm spät', '', true),
  ('Stress', 'von 5', false),
  ('Sport spät', '', true),
];

const _k27Seeded = 'opgg_p27_infl_seeded';

/// Column kinds: t title · x text · s select · n number · d date with time ·
/// D date only · b checkbox.
class P27Table {
  final String key, title, emoji, pref, noun; // noun: one row in the sync summary
  final Map<String, String> cols;
  final Map<String, List<(String, String)>> options; // select options
  const P27Table(this.key, this.title, this.emoji, this.pref, this.noun, this.cols, [this.options = const {}]);

  Map<String, Object?> schema() => {
        for (final e in cols.entries)
          e.key: switch (e.value) {
            't' => {'title': {}},
            'x' => {'rich_text': {}},
            's' => _sel(options[e.key] ?? const []),
            'n' => _num(),
            'b' => {'checkbox': {}},
            _ => {'date': {}},
          },
      };
}

final kP27 = <String, P27Table>{
  'diary': const P27Table('diary', kDiaryTitle, '📔', 'opgg_notion_diary_ds', 'Tagebuch-Eintrag', {
    'Name': 't', 'Einfluss': 's', 'Wert': 'n', 'Einheit': 'x', 'Datum': 'd',
  }),
  'days': P27Table('days', kDiaryDaysTitle, '📅', 'opgg_notion_diarydays_ds', 'Tagebuch-Tag', const {
    'Name': 't', 'Datum': 'D', 'Stimmung': 's', 'Notiz': 'x',
  }, {
    'Stimmung': [
      for (final (i, m) in kMoods.indexed) (m, const ['red', 'orange', 'gray', 'green', 'blue'][i])
    ],
  }),
  'infl': const P27Table('infl', kInflTitle, '☕', 'opgg_notion_infl_ds', 'Einfluss', {
    'Name': 't', 'Einheit': 'x', 'Ja/Nein': 'b', 'Reihenfolge': 'n',
  }),
  'ill': P27Table('ill', kIllTitle, '🤒', 'opgg_notion_ill_ds', 'Krankheit', const {
    'Name': 't', 'Art': 's', 'Stärke': 's', 'Von': 'D', 'Bis': 'D', 'Notiz': 'x',
  }, {
    'Art': [for (final k in kIllKinds) (k, 'pink')],
    'Stärke': const [('leicht', 'yellow'), ('mittel', 'orange'), ('stark', 'red')],
  }),
  'goals': P27Table('goals', kHGoalsTitle, '🎯', 'opgg_notion_hgoals_ds', 'Ziel', const {
    'Name': 't', 'Art': 's', 'Von': 'n', 'Bis': 'n', 'Einheit': 'x',
  }, {
    'Art': [for (final k in kGoalKinds) (k, 'gray')],
  }),
  'hints': P27Table('hints', kHintsTitle, '🩺', 'opgg_notion_hints_ds', 'Hinweis', const {
    'Name': 't', 'Datum': 'D', 'Befund': 'x', 'Ergebnis': 's',
  }, {
    'Ergebnis': const [('offen', 'gray'), ('wurde krank', 'pink'), ('war nichts', 'green')],
  }),
};

/// One row of a Paket-27 table, from the mirror or still in the queue.
/// Values: String (title/text/select), num, bool, DateTime (dates).
class Rec {
  final String? pid; // Notion page
  final String? lid; // local id while it was made in the app
  final Map<String, Object?> v;
  final bool pending;
  const Rec({this.pid, this.lid, required this.v, this.pending = false});

  String? s(String k) {
    final x = v[k];
    if (x == null) return null;
    final t = '$x'.trim();
    return t.isEmpty ? null : t;
  }

  num? n(String k) => v[k] is num ? v[k] as num : null;
  bool b(String k) => v[k] == true;
  DateTime? d(String k) => v[k] is DateTime ? v[k] as DateTime : null;

  /// Same row? (by page, else by local id)
  bool same(Rec o) =>
      (pid != null && o.pid != null && bareId(pid!) == bareId(o.pid!)) || (lid != null && lid == o.lid);
}

Object? _enc(Object? v) => v is DateTime ? v.millisecondsSinceEpoch : v;

extension NotionP27 on NotionStore {
  List<Mirror> get _mirrors27 => [for (final t in kP27.keys) _m27[t]!];

  void _load27() {
    for (final t in kP27.values) {
      _ds27[t.key] = NotionStore._nz(Prefs.getString(t.pref, ''));
    }
  }

  void _clear27() {
    for (final t in kP27.values) {
      Prefs.setString(t.pref, '');
      Prefs.setBool('opgg_p27_cols_${t.key}', false);
    }
    Prefs.setBool(_k27Seeded, false);
    _ds27.clear();
  }

  /// All rows of table [tb]: the mirror without rows waiting to be deleted,
  /// changed by what waits in the queue, plus rows made in the app.
  List<Rec> recs(String tb) {
    final t = kP27[tb]!;
    final gone = <String>{
      for (final o in pendingOps('p27_del'))
        if (o['tb'] == tb) ...[if (o['pid'] != null) bareId('${o['pid']}'), if (o['lid'] != null) 'l:${o['lid']}'],
    };
    Rec fromRow(NRow r) => Rec(pid: r.id, v: {
          for (final e in t.cols.entries)
            e.key: switch (e.value) {
              'n' => r.n(e.key),
              'b' => r.b(e.key),
              'd' || 'D' => r.start(e.key),
              _ => r.s(e.key),
            },
        });
    final out = <Rec>[
      for (final r in _m27[tb]!.rows)
        if (!gone.contains(bareId(r.id))) fromRow(r),
    ];
    for (final o in pendingOps('p27')) {
      if (o['tb'] != tb) continue;
      final lid = o['lid'] as String?;
      final pid = (o['pid'] as String?) ?? (lid == null ? null : _sessionPages['p27:$tb:$lid']);
      if ((pid != null && gone.contains(bareId(pid))) || (lid != null && gone.contains('l:$lid'))) continue;
      final f = (o['f'] as Map?) ?? const {};
      final v = <String, Object?>{
        for (final e in t.cols.entries)
          if (f.containsKey(e.key))
            e.key: (e.value == 'd' || e.value == 'D') && f[e.key] is num
                ? DateTime.fromMillisecondsSinceEpoch((f[e.key] as num).toInt())
                : f[e.key],
      };
      final rec = Rec(pid: pid, lid: lid, v: v, pending: true);
      final i = out.indexWhere((x) => x.same(rec));
      if (i >= 0) {
        out[i] = Rec(pid: out[i].pid ?? pid, lid: lid, v: {...out[i].v, ...v}, pending: true);
      } else {
        out.add(rec);
      }
    }
    return out;
  }

  /// Creates ([r] null) or changes a row. Only the given columns change.
  /// Held for the undo window; returns an undo.
  VoidCallback putRec(String tb, Map<String, Object?> f, {Rec? r}) {
    final lid = r?.lid ?? (r == null ? 'l${DateTime.now().microsecondsSinceEpoch}' : null);
    final pid = r?.pid;
    bool sameRow(Map<String, dynamic> o) =>
        o['op'] == 'p27' &&
        o['tb'] == tb &&
        ((lid != null && o['lid'] == lid) || (pid != null && o['pid'] != null && bareId('${o['pid']}') == bareId(pid)));
    final prev = queue.where(sameRow).firstOrNull;
    final merged = <String, Object?>{
      ...((prev?['f'] as Map?)?.cast<String, Object?>() ?? const {}),
      for (final e in f.entries) e.key: _enc(e.value),
    };
    final h = _hold9({'op': 'p27', 'tb': tb, 'lid': lid, 'pid': pid, 'f': merged}, sameRow);
    _changed();
    return () {
      undoHeld([h]);
      _changed();
    };
  }

  /// Deletes a row (in Notion: to the trash). Returns an undo.
  VoidCallback delRec(String tb, Rec r) {
    bool sameRow(Map<String, dynamic> o) =>
        o['op'] == 'p27' && o['tb'] == tb && ((r.lid != null && o['lid'] == r.lid) || (r.pid != null && o['pid'] == r.pid));
    final h = _hold9({'op': 'p27_del', 'tb': tb, 'lid': r.lid, 'pid': r.pid}, sameRow);
    _changed();
    return () {
      undoHeld([h]);
      _changed();
    };
  }

  /// The six tables are made on the first sync; "Einflüsse" gets the six
  /// starting influences once.
  Future<void> _ensure27(NotionApi api) async {
    if (pageId == null) return;
    for (final t in kP27.values) {
      _ds27[t.key] ??= await _ensureDs(api, t.title, t.emoji, t.schema(), t.pref);
      // A table of the same name already on the page may lack columns
      // (Notion then refuses every write with 400): add the missing ones once.
      final flag = 'opgg_p27_cols_${t.key}';
      if (!Prefs.getBool(flag, false)) {
        final have = await api.columnsOf(_ds27[t.key]!);
        final add = {
          for (final e in t.schema().entries)
            if (!have.contains(e.key) && t.cols[e.key] != 't') e.key: e.value,
        };
        if (add.isNotEmpty) await api.updateDataSource(_ds27[t.key]!, add);
        Prefs.setBool(flag, true);
      }
    }
    if (!Prefs.getBool(_k27Seeded, false)) {
      final ds = _ds27['infl']!;
      final have = await api.query(ds);
      if (have.isEmpty) {
        for (final (i, (name, unit, yes)) in kInflSeed.indexed) {
          final row = await api.createRow(ds, {
            'Name': NotionApi.title(name),
            'Einheit': NotionApi.text(unit),
            'Ja/Nein': {'checkbox': yes},
            'Reihenfolge': NotionApi.number(i + 1),
          });
          _m27['infl']!.put(NRow.fromPage(row));
        }
        await _m27['infl']!.save();
      }
      Prefs.setBool(_k27Seeded, true);
    }
  }

  Future<void> _pull27(NotionApi api, {required bool full}) async {
    for (final t in kP27.values) {
      final ds = _ds27[t.key];
      if (ds == null) continue;
      try {
        await _m27[t.key]!.pull(api, ds, full: full);
      } on NotionError catch (e) {
        if (e.status != 400 && e.status != 404) rethrow;
        // Table gone: made again on the next sync.
        await _m27[t.key]!.clear();
        Prefs.setString(t.pref, '');
        _ds27[t.key] = null;
        Prefs.setBool('opgg_p27_cols_${t.key}', false);
        if (t.key == 'infl') Prefs.setBool(_k27Seeded, false);
      }
    }
  }

  Future<bool> _push27(NotionApi api, Map<String, dynamic> op, Map<String, int> count) async {
    if (op['op'] != 'p27' && op['op'] != 'p27_del') return false;
    final t = kP27['${op['tb']}'];
    if (t == null) return true;
    final m = _m27[t.key]!;
    final lid = op['lid'] as String?;
    final pid = (op['pid'] as String?) ?? (lid == null ? null : _sessionPages['p27:${t.key}:$lid']);
    if (op['op'] == 'p27_del') {
      if (pid != null) await _trash(api, pid, m);
      return true;
    }
    _ds27[t.key] ??= await _ensureDs(api, t.title, t.emoji, t.schema(), t.pref);
    final f = (op['f'] as Map?) ?? const {};
    final props = <String, Object?>{
      for (final e in t.cols.entries)
        if (f.containsKey(e.key))
          e.key: switch (e.value) {
            't' => NotionApi.title('${f[e.key] ?? ''}'),
            'x' => NotionApi.text('${f[e.key] ?? ''}'),
            's' => NotionApi.select(f[e.key] as String?),
            'n' => NotionApi.number(f[e.key] as num?),
            'b' => {'checkbox': f[e.key] == true},
            'D' => NotionApi.dateOnly(f[e.key] is num ? DateTime.fromMillisecondsSinceEpoch((f[e.key] as num).toInt()) : null),
            _ => NotionApi.date(f[e.key] is num ? DateTime.fromMillisecondsSinceEpoch((f[e.key] as num).toInt()) : null),
          },
    };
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
      row = await api.createRow(_ds27[t.key]!, props);
      if (lid != null) _link('p27:${t.key}:$lid', '${row['id']}');
    }
    m.put(NRow.fromPage(row));
    await m.save();
    count[t.noun] = (count[t.noun] ?? 0) + 1;
    return true;
  }
}
