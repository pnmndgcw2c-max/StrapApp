// Paket 21a (Jonas, 06.12.): activities the band detected by itself.
//
// OpenStrap finds longer efforts without a started workout and naps in the
// day, keeps them as proposals (`activity_suggestions`) and notifies. Nothing
// is saved until it is confirmed. Delta shows the open proposals as a card:
// efforts on Fitness "Heute", naps on Schlaf "Heute". Confirming goes through
// OpenStrap (`confirmActivity`, one source per thing) and then to Notion
// ("Trainings" with the chosen Einheit, or "Schlaf" with Art = Nickerchen).
// The detection itself is OpenStrap's and stays untouched.

import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../compute/manual_session.dart' show ManualWindowErrorMessage, ManualWindowException;
import '../data/db.dart';
import '../models/activity_suggestion.dart';
import '../state/app_state.dart';
import 'opgg_fitness.dart' show FitStore;
import 'opgg_style.dart';
import 'opgg_sync.dart';
import 'opgg_toast.dart';

/// Pulse of a proposal, read from the band's 1-Hz record (null = not there).
typedef DetHr = ({int? avg, int? max});

/// The open proposals, shared by the cards and the shell (notification taps).
class DetectedStore extends ChangeNotifier {
  DetectedStore._();
  static final instance = DetectedStore._();

  List<ActivitySuggestion> items = const [];
  final Map<String, DetHr> hr = {};

  /// The proposal a tapped notification is about; its card is marked.
  String? focusId;

  bool _busy = false;
  bool get busy => _busy;

  List<ActivitySuggestion> of(ActivityKind k) => [for (final s in items) if (s.kind == k) s];

  Future<void> load(AppState app) async {
    final repo = app.repo;
    if (repo == null) return;
    try {
      final list = await repo.pendingActivities();
      list.sort((a, b) => b.startTs.compareTo(a.startTs));
      items = list;
      for (final s in list) {
        if (hr.containsKey(s.id)) continue;
        hr[s.id] = await _pulse(s.startTs, s.endTs);
      }
      notifyListeners();
    } catch (_) {
      // A proposal list is a nicety; the tab works without it.
    }
  }

  static Future<DetHr> _pulse(int from, int to) async {
    try {
      final rows = await LocalDb.hrSamplesInRange(from, to);
      final v = [for (final r in rows) if (r['hr'] is num) (r['hr'] as num).toDouble()];
      if (v.isEmpty) return (avg: null, max: null);
      return (avg: (v.reduce((a, b) => a + b) / v.length).round(), max: v.reduce((a, b) => a > b ? a : b).round());
    } catch (_) {
      return (avg: null, max: null);
    }
  }

  /// OpenStrap's own strain for the bout, only if it gave one.
  static double? strainOf(ActivitySuggestion s) {
    final v = s.details['strain'];
    return v is num ? v.toDouble() : null;
  }

  /// Saves the effort as a workout (Einheit [unit] or none) in OpenStrap and
  /// queues its row for Notion "Trainings".
  Future<bool> confirmWorkout(AppState app, ActivitySuggestion s, String? unit, {int? start, int? end}) async {
    final a = start ?? s.startTs, b = end ?? s.endTs;
    final ok = await _run(app, () => app.repo!.confirmActivity(s, startTs: a, endTs: b, workoutType: 'weight_training'));
    if (!ok) return false;
    final p = (a == s.startTs && b == s.endTs) ? hr[s.id] : await _pulse(a, b);
    NotionStore.instance.queueTraining(
      id: 'suggestion:${s.id}',
      template: unit,
      start: DateTime.fromMillisecondsSinceEpoch(a * 1000),
      end: DateTime.fromMillisecondsSinceEpoch(b * 1000),
      activeMin: ((b - a) / 60).round(),
      breakMin: 0,
      setCount: 0,
      setsText: '',
      avgHr: p?.avg,
      maxHr: p?.max,
      strain: strainOf(s),
    );
    unawaited(FitStore.instance.reload());
    OToast.instance.show('Als Training gespeichert${unit == null ? '' : ' · $unit'}');
    return true;
  }

  /// Takes the nap over in OpenStrap (sleep credit) and queues its row for
  /// Notion "Schlaf" (Art = Nickerchen).
  Future<bool> confirmNap(AppState app, ActivitySuggestion s, {int? start, int? end}) async {
    final a = start ?? s.startTs, b = end ?? s.endTs;
    final ok = await _run(app, () => app.repo!.confirmActivity(s, startTs: a, endTs: b));
    if (!ok) return false;
    NotionStore.instance.queueNap(
      id: s.id,
      start: DateTime.fromMillisecondsSinceEpoch(a * 1000),
      end: DateTime.fromMillisecondsSinceEpoch(b * 1000),
    );
    OToast.instance.show('Nickerchen übernommen');
    return true;
  }

  Future<bool> discard(AppState app, ActivitySuggestion s) async {
    final ok = await _run(app, () => app.repo!.discardActivity(s));
    if (ok) OToast.instance.show(s.kind == ActivityKind.nap ? 'Kein Nickerchen' : 'Verworfen');
    return ok;
  }

  Future<bool> _run(AppState app, Future<void> Function() work) async {
    if (_busy || app.repo == null) return false;
    _busy = true;
    notifyListeners();
    var ok = false;
    try {
      await work();
      ok = true;
    } on ManualWindowException catch (e) {
      OToast.instance.show(e.error.message);
    } on ActivityReviewException catch (e) {
      OToast.instance.show(e.message);
    } catch (_) {
      OToast.instance.show('Speichern fehlgeschlagen – bitte nochmal');
    }
    _busy = false;
    await load(app);
    if (ok) focusId = null;
    notifyListeners();
    return ok;
  }
}

/// The card "Erkannt": open proposals of one [kind]. Nothing open = nothing
/// shown (and no gap).
class DetectedCard extends StatefulWidget {
  final ActivityKind kind;
  const DetectedCard({super.key, required this.kind});
  @override
  State<DetectedCard> createState() => _DetectedCardState();
}

class _DetectedCardState extends State<DetectedCard> {
  final _st = DetectedStore.instance;

  @override
  void initState() {
    super.initState();
    _st.addListener(_up);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_st.load(context.read<AppState>()));
    });
  }

  void _up() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _st.removeListener(_up);
    super.dispose();
  }

  bool get _nap => widget.kind == ActivityKind.nap;

  @override
  Widget build(BuildContext context) {
    final list = _st.of(widget.kind);
    if (list.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SectionHead('Erkannt', hint: list.length > 1 ? '${list.length}' : null),
        const SizedBox(height: 8),
        for (final s in list) ...[_item(s), const SizedBox(height: 10)],
      ]),
    );
  }

  Widget _item(ActivitySuggestion s) {
    final app = context.read<AppState>();
    final a = DateTime.fromMillisecondsSinceEpoch(s.startTs * 1000);
    final b = DateTime.fromMillisecondsSinceEpoch(s.endTs * 1000);
    final p = _st.hr[s.id];
    final strain = DetectedStore.strainOf(s);
    final focus = _st.focusId == s.id;
    final accent = TabAccent.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: tileDeco(r: 18).copyWith(
        border: focus ? Border.all(color: accent, width: 1.2) : null,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(_nap ? 'Mögliches Nickerchen' : 'Erkannte Belastung',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: O.ink)),
        const SizedBox(height: 3),
        Text('${wdDm(a)} · ${hhmm(a)}–${hhmm(b)} · ${hMin(s.durationMin.toDouble())}',
            style: TextStyle(fontSize: 13, color: O.ink2, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
        if (!_nap) ...[
          const SizedBox(height: 10),
          Row(children: [
            _stat('Ø Puls', p?.avg == null ? '—' : '${p!.avg}'),
            _stat('Max Puls', p?.max == null ? '—' : '${p!.max}'),
            _stat('Strain', strain == null ? '—' : strain.toStringAsFixed(1)),
          ]),
        ],
        const SizedBox(height: 6),
        Text(
            _nap
                ? 'Das Band hat am Tag Schlaf erkannt. Gespeichert wird erst, wenn du es übernimmst.'
                : 'Das Band hat eine längere Belastung ohne gestartetes Training erkannt. Gespeichert wird erst, wenn du es bestätigst.',
            style: O.small),
        const SizedBox(height: 12),
        OButton(_nap ? 'Übernehmen' : 'Als Training speichern',
            height: 46, onTap: _st.busy ? null : () => _save(app, s)),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
              child: OButton('Zeiten anpassen',
                  primary: false, height: 42, onTap: _st.busy ? null : () => _adjust(app, s))),
          const SizedBox(width: 8),
          Expanded(
              child: OButton(_nap ? 'Kein Nickerchen' : 'War kein Training',
                  primary: false, height: 42, onTap: _st.busy ? null : () => _st.discard(app, s))),
        ]),
      ]),
    );
  }

  Widget _stat(String l, String v) => Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(l, style: TextStyle(fontSize: 11, color: O.ink3)),
          Text(v,
              style: TextStyle(
                  fontSize: 17, fontWeight: FontWeight.w600, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
        ]),
      );

  Future<void> _save(AppState app, ActivitySuggestion s, {int? start, int? end}) async {
    if (_nap) {
      await _st.confirmNap(app, s, start: start, end: end);
      return;
    }
    final unit = await _pickUnit();
    if (unit == null || !mounted) return; // closed without a choice
    await _st.confirmWorkout(app, s, unit.isEmpty ? null : unit, start: start, end: end);
  }

  Future<void> _adjust(AppState app, ActivitySuggestion s) async {
    final r = await _pickTimes(s);
    if (r == null || !mounted) return;
    await _save(app, s, start: r.$1, end: r.$2);
  }

  /// Einheit for the workout: '' = without one, null = closed.
  Future<String?> _pickUnit() {
    final accent = TabAccent.of(context), tab = TabAccent.tabOf(context);
    final names = [for (final t in FitStore.instance.templates) t.name];
    return showModalBottomSheet<String>(
      context: context,
      backgroundColor: O.tile,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (c) => TabAccent(
        color: accent,
        tab: tab,
        child: SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * .7),
            child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 18, 16, 12), children: [
              Text('Welche Einheit?', style: O.body, textAlign: TextAlign.center),
              const SizedBox(height: 4),
              Text('Das Training landet in Notion „Trainings“.', style: O.small, textAlign: TextAlign.center),
              const SizedBox(height: 14),
              for (final n in names) ...[
                OButton(n, height: 46, onTap: () => Navigator.of(c).pop(n)),
                const SizedBox(height: 8),
              ],
              OButton('Ohne Einheit', primary: false, height: 46, onTap: () => Navigator.of(c).pop('')),
            ]),
          ),
        ),
      ),
    );
  }

  /// Start and end with two wheels; returns epoch seconds.
  Future<(int, int)?> _pickTimes(ActivitySuggestion s) {
    final accent = TabAccent.of(context), tab = TabAccent.tabOf(context);
    var a = DateTime.fromMillisecondsSinceEpoch(s.startTs * 1000);
    var b = DateTime.fromMillisecondsSinceEpoch(s.endTs * 1000);
    Widget wheel(DateTime init, ValueChanged<DateTime> on) => SizedBox(
          height: 150,
          child: CupertinoTheme(
            data: CupertinoThemeData(
              brightness: O.brightness,
              textTheme: CupertinoTextThemeData(dateTimePickerTextStyle: TextStyle(fontSize: 22, letterSpacing: -0.4, color: O.ink)),
            ),
            child: CupertinoDatePicker(
                mode: CupertinoDatePickerMode.time, use24hFormat: true, initialDateTime: init, onDateTimeChanged: on),
          ),
        );
    // The wheels give a time of day; it stays on the day the bout began
    // (an end before the start runs past midnight).
    DateTime on(DateTime base, DateTime t) => DateTime(base.year, base.month, base.day, t.hour, t.minute);
    final day = a;
    return showModalBottomSheet<(int, int)>(
      context: context,
      backgroundColor: O.tile,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (c) => TabAccent(
        color: accent,
        tab: tab,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('Beginn', style: O.body, textAlign: TextAlign.center),
              wheel(a, (t) => a = on(day, t)),
              Text('Ende', style: O.body, textAlign: TextAlign.center),
              wheel(b, (t) => b = on(day, t)),
              const SizedBox(height: 8),
              OButton(_nap ? 'Übernehmen' : 'Weiter zur Einheit', height: 50, onTap: () {
                var end = b;
                if (!end.isAfter(a)) end = end.add(const Duration(days: 1));
                Navigator.of(c).pop((a.millisecondsSinceEpoch ~/ 1000, end.millisecondsSinceEpoch ~/ 1000));
              }),
            ]),
          ),
        ),
      ),
    );
  }
}
