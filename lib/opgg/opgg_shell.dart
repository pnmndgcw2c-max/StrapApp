// OPGG shell (Paket 7a, "Wetter-Stil"): a see-through header floating over
// the content (profile button, tab name, Band and Sync pills), page dots at
// the bottom centre, a round tab button at the bottom right that opens the
// tab list (with the way to the settings), and the tabs on a Milchglas
// background. Built on the existing OpenStrap engine — every value is read
// from AppState / the repository.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../coach/coach_config.dart';
import '../data/db.dart';
import '../notify/battery_forecast.dart';
import '../notify/tap_router.dart'
    show
        kRouteAlarm,
        kRouteMovement,
        kRouteRecap,
        kRouteRecovery,
        kRouteDetectedActivities,
        kRouteProfile,
        kRouteSteps,
        kRouteWorkoutIdle,
        kRouteWorkoutSuggestion,
        routeId,
        routePath;
import '../state/app_state.dart';
import '../state/prefs.dart';
import '../ui2/profile/devices.dart' show RePair;
import 'opgg_data.dart';
import 'opgg_body.dart';
import 'opgg_detected.dart';
import 'opgg_diary.dart';
import 'opgg_charts.dart' show kPeriodDays;
import 'opgg_fitness.dart';
import 'opgg_glyph.dart';
import 'opgg_health.dart';
import 'opgg_focus.dart';
import 'opgg_food.dart';
import 'opgg_overview.dart';
import 'opgg_pins.dart';
import 'opgg_routines.dart';
import 'opgg_profile.dart';
import 'opgg_sleep.dart';
import 'opgg_dictate.dart';
import 'opgg_settings.dart';
import 'opgg_style.dart';
import 'opgg_sync.dart';
import 'opgg_tasks.dart';
import 'opgg_toast.dart';

enum OTab {
  overview('Übersicht', 'Deine angepinnten Karten', Icons.change_history_rounded, true),
  tasks('Aufgaben', 'Notion nach Aufwand und Energie', Icons.check_box_outlined, true),
  routines('Routinen', 'Was regelmäßig dran ist', Icons.repeat_rounded, true), // Paket 17
  fitness('Fitness', 'Workouts, Sätze, Gewicht', Icons.fitness_center, true),
  focus('Fokus', 'Lern- und Arbeitssessions', Icons.timer_outlined, true),
  body('Körper', 'Energie, Biomarker, eigene Werte', Icons.monitor_weight_outlined, true),
  nutrition('Ernährung', 'Kalorien, Makros, Mahlzeiten', Icons.restaurant_rounded, true), // Paket 16
  diary('Tagebuch', 'Einflüsse, Stimmung, was es mit dir macht', Icons.menu_book_rounded, true), // Paket 27
  health('Gesundheit', 'Krankheiten, Hinweise, Ziele', Icons.favorite_rounded, true), // Paket 27
  sleep('Schlaf', 'Nacht, Wecker, Wind-down', Icons.dark_mode_rounded, true);

  const OTab(this.label, this.hint, this.icon, this.hasTrend);
  final String label;
  final String hint;
  final IconData icon;
  final bool hasTrend;
}

class OpggShell extends StatefulWidget {
  const OpggShell({super.key});
  @override
  State<OpggShell> createState() => _OpggShellState();
}

class _OpggShellState extends State<OpggShell> {
  OTab _tab = OTab.overview;
  // Current page as a notifier: swiping moves the dots without rebuilding
  // the whole shell and its pages (F20).
  final _page = ValueNotifier<int>(0);
  PageController _pager = PageController();
  int _gen = 0; // bumps on every tab pick → fresh pages, scrolled to the top
  // Paket 14: how far each page of the open tab is scrolled, for the
  // gradient at the top (it moves up with the page).
  final _glowY = ValueNotifier<double>(0);
  final _scrolled = <int, double>{};
  // Paket 29b: how much of the open page is still below the screen edge,
  // for the soft edge behind the bottom buttons.
  final _after = ValueNotifier<double>(0);
  final _below = <int, double>{};
  bool _menu = false; // tab list open
  bool _prof = false; // profile page open (7b)
  OpggDay? _day; // last loaded day, for the profile page
  num? _profileKg; // profile weight last handed to BodyStore (F18)
  Map<String, dynamic>? _lastUser; // profile last handed to NotionStore (8b)
  OpggDay? _bandDay; // the band's own data (what "Schlaf"/"Tageswerte" are written from)
  int _mirrorKey = -1;
  bool _bandPop = false;
  bool _syncPop = false;
  int _bandLogAt = 0;
  bool _holdSync = false, _holdBand = false; // orange while a held sync runs
  bool _set = false; // settings open inside the tab list (Paket 8, 11)
  Future<OpggDay>? _data;
  int? _syncKey;

  final _focus = FocusStore.instance;
  final _notion = NotionStore.instance;

  @override
  void initState() {
    super.initState();
    GlassFx.load(); // Paket 11: refraction shader for the glass buttons
    final app = context.read<AppState>();
    _focus.buzz = app.buzzBand;
    // Paket 17: routines with a time buzz the band; due tasks are made.
    RoutineStore.instance
      ..buzz = app.buzzBand
      ..connected = (() => app.isConnected)
      ..start();
    FitStore.instance.buzz = app.buzzBand;
    FitStore.instance.addListener(_onFit);
    _focus.addListener(_onFocus);
    // Values typed before "Körperwerte" existed go along once.
    _notion.bodyBackfill = BodyStore.instance.forNotion;
    // Paket 8b: Notion is the source for Körperwerte and Profil.
    _notion.bodyApply = (rows, keep) {
      BodyStore.instance.applyNotion(rows, keep);
      BodyStore.instance.weightToProfile(app);
    };
    _notion.profileLocal = () => app.user;
    _notion.profileApply = (f) => app.updateProfile(f).catchError((_) => <String, dynamic>{});
    _notion.addListener(_onFocus);
    DictStore.instance.addListener(_onDict);
    _armMidnight();
    // Paket 21a: a tapped notification lands in Delta (the old shell leaves
    // it standing). A cold start may have set it before this shell existed.
    _app = app;
    app.navRequest.addListener(_tapSoon);
    app.screenRequest.addListener(_tapSoon);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onTap());
  }

  late final AppState _app;
  bool _tapPending = false;
  void _tapSoon() {
    if (_tapPending) return;
    _tapPending = true;
    scheduleMicrotask(() {
      _tapPending = false;
      _onTap();
    });
  }

  /// Paket 21a: where a notification tap leads in Delta. Detected efforts →
  /// Fitness, naps → Schlaf, each with its card marked; the rest goes to the
  /// tab it is about. Unknown ones just open the app.
  void _onTap() {
    if (!mounted) return;
    final s = _app.screenRequest.value;
    final tab = _app.navRequest.value;
    if ((s == null || s.isEmpty) && tab < 0) return;
    _app.screenRequest.value = null;
    _app.navRequest.value = -1;
    if (s == null || s.isEmpty) return;
    final path = routePath(s);
    if (path == kRouteDetectedActivities || path == kRouteWorkoutSuggestion) {
      final nap = Uri.tryParse(s)?.queryParameters['kind'] == 'nap';
      DetectedStore.instance.focusId = routeId(s);
      unawaited(DetectedStore.instance.load(_app));
      _go(nap ? OTab.sleep : OTab.fitness);
    } else if (path == kRouteWorkoutIdle ||
        path == kRouteSteps ||
        // Paket 25: Bewegungs-Erinnerung (desk posture and the two-hour
        // stillness nudge, which still carries the bare '/today').
        path == kRouteMovement ||
        path == '/today') {
      _go(OTab.fitness);
    } else if (path == kRouteRecovery || path == kRouteRecap) {
      // Paket 25: "Erholung bereit" and the Sunday lookback (its card).
      _go(OTab.overview);
    } else if (path == '/heart') {
      // Paket 27: the health exception (illness signs, warm skin …) → Gesundheit,
      // where the hint waits with "Krankheit eintragen" / "Mir geht's gut".
      _go(OTab.health);
    } else if (path == kRouteAlarm) {
      _go(OTab.sleep);
    } else if (path == kRouteProfile) {
      // Battery and band alerts: the tab list with the band window.
      setState(() {
        _closePops();
        _menu = true;
        _bandPop = true;
      });
    }
  }

  /// Paket 21b: OpenStrap's battery forecast for the Band pill, from the
  /// stored battery readings; at most every 5 minutes.
  BatteryForecast? _batt;
  int _battAt = 0;
  Future<void> _loadBattery() async {
    final now = DateTime.now();
    if (now.millisecondsSinceEpoch - _battAt < 5 * 60000) return;
    _battAt = now.millisecondsSinceEpoch;
    try {
      final rows = await LocalDb.recentBandBatterySamples(limit: 400);
      final f = const BatteryForecaster().forecast(
        samples: [
          for (final r in rows)
            if (r['battery_pct'] != null && r['ts'] != null)
              BatterySample(
                tsSec: (r['ts'] as num).toInt(),
                pct: (r['battery_pct'] as num).toDouble(),
                charging: (r['charging'] as num?)?.toInt() == 1,
              ),
        ],
        now: now,
        wakeAt: now, // only the time it runs empty is read
      );
      if (mounted) setState(() => _batt = f);
    } catch (_) {
      // A forecast is a nicety; the pill works without it.
    }
  }

  void _onFocus() {
    if (mounted) setState(() {});
  }

  WPhase _fitPhase = WPhase.idle;

  /// Only a workout starting, pausing or ending matters here (orange dot);
  /// the per-second rest timer does not rebuild the shell.
  void _onFit() {
    final p = FitStore.instance.phase;
    if (p != _fitPhase && mounted) setState(() => _fitPhase = p);
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    FitStore.instance.removeListener(_onFit);
    _notion.removeListener(_onFocus);
    _midnight?.cancel();
    DictStore.instance.removeListener(_onDict);
    _app.navRequest.removeListener(_tapSoon);
    _app.screenRequest.removeListener(_tapSoon);
    _pager.dispose();
    _page.dispose();
    _glowY.dispose();
    _after.dispose();
    super.dispose();
  }

  /// Pick a tab: closes the tab list and the settings, goes to "Heute" and
  /// starts at the top (new pages with a new pager).
  void _go(OTab t) {
    final old = _pager;
    setState(() {
      _tab = t;
      _set = false;
      _closePops();
      _page.value = 0;
      _scrolled.clear();
      _glowY.value = 0;
      _below.clear();
      _after.value = 0;
      _gen++;
      _pager = PageController();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
  }

  void _closePops() {
    _menu = false;
    _prof = false;
    _bandPop = false;
    _syncPop = false;
    if (DictStore.instance.open) DictStore.instance.close();
  }

  /// Only opening/closing matters here; the panel follows the voice level
  /// itself, so the shell does not rebuild with every sound.
  bool _dictOpen = false; // panel shown
  bool _micOn = false; // listening or panel shown (mic button light)
  void _onDict() {
    final d = DictStore.instance;
    final o = d.open && !d.holding, m = d.open;
    if ((o != _dictOpen || m != _micOn) && mounted) {
      setState(() {
        _dictOpen = o;
        _micOn = m;
      });
    }
  }

  /// Paket 13: hold the mic to speak (no panel meanwhile); letting go shows
  /// the panel with what was heard. A press while the panel is open closes it.
  bool _closingPress = false;
  void _micDown() {
    final d = DictStore.instance;
    if (d.open) {
      _closingPress = true;
      d.close();
      return;
    }
    _closingPress = false;
    setState(() {
      _closePops();
      _set = false;
    });
    d.cfg = Provider.of<CoachConfig>(context, listen: false);
    d.app = Provider.of<AppState>(context, listen: false);
    Buzz.done();
    unawaited(d.start(hold: true));
  }

  void _micUp() {
    if (_closingPress) {
      _closingPress = false;
      return;
    }
    Buzz.pick();
    unawaited(DictStore.instance.release());
  }

  /// Paket 8 (11): the settings are a layer of the tab list, like a pop-up.
  /// The gear stays where it is and turns into × (Paket 10): × goes back to
  /// the tab list; the buttons below are hidden meanwhile. "Einrichten" in
  /// Aufgaben opens them too.
  void _settings() => setState(() {
        _closePops();
        _menu = true;
        _set = true;
      });

  void _toggleSettings() => setState(() => _set = !_set);

  /// Paket 8 (13): at midnight the pages are built again, so tasks finished
  /// yesterday leave the list even when nothing else changes.
  Timer? _midnight;
  void _armMidnight() {
    final now = DateTime.now();
    final next = DateTime(now.year, now.month, now.day + 1, 0, 0, 5);
    _midnight?.cancel();
    _midnight = Timer(next.difference(now), () {
      if (!mounted) return;
      setState(() {});
      _armMidnight();
    });
  }

  /// Profile page (7b): opens over everything, closes with "Fertig" or the
  /// profile button again.
  void _profile() => setState(() {
        final v = !_prof;
        _closePops();
        _prof = v;
      });

  void _startTask(OTask t) {
    Buzz.done();
    _focus.startTask(t.id, t.name); // no-op while a session runs
    _go(OTab.focus);
  }

  /// Open to-dos per tab (mockup): they turn the header dot orange and
  /// replace the tab's hint in the menu.
  Map<OTab, String> _todos(AppState app) {
    final out = <OTab, String>{};
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final started = _notion.started;
    final due = [
      for (final t in _notion.tasks)
        if (t.due != null && !DateTime(t.due!.year, t.due!.month, t.due!.day).isAfter(today)) t
    ];
    if (due.isNotEmpty) {
      final t = due.first;
      final over = DateTime(t.due!.year, t.due!.month, t.due!.day).isBefore(today);
      out[OTab.tasks] = '„${t.name}“ ${over ? 'überfällig' : 'heute fällig'}'
          '${due.length > 1 ? ' · +${due.length - 1}' : ''}';
    } else if (started.isNotEmpty) {
      final t = started.first;
      out[OTab.tasks] = '„${t.name}“ weitermachen (${t.progress} %)';
    }
    // Paket 8a: something running counts too (Fokus, Training).
    if (_focus.phase != FPhase.idle) {
      out[OTab.focus] = '${_focus.phase == FPhase.paused ? 'Fokus pausiert' : 'Fokus läuft'}'
          '${_focus.taskTitle == null ? '' : ' · ${_focus.taskTitle}'}';
    }
    final fit = FitStore.instance.phase;
    if (fit != WPhase.idle) {
      out[OTab.fitness] = fit == WPhase.paused ? 'Training pausiert' : 'Training läuft';
    }
    // Paket 17: routines still open today.
    final rt = RoutineStore.instance.openToday();
    if (rt.isNotEmpty) {
      out[OTab.routines] = '„${rt.first.name}“ offen${rt.length > 1 ? ' · +${rt.length - 1}' : ''}';
    }
    if (app.isPaired && !app.alarmSchedule.any((e) => e.enabled)) {
      out[OTab.sleep] = 'Kein Wecker am Band';
    }
    return out;
  }

  /// Hold-to-sync: buzz, show orange for at least a second, buzz twice when done.
  Future<void> _held(Future<void> Function() work, void Function(bool) flag) async {
    await HapticFeedback.heavyImpact();
    setState(() => flag(true));
    await Future.wait([work(), Future<void>.delayed(const Duration(milliseconds: 1000))]);
    if (!mounted) return;
    setState(() => flag(false));
    await HapticFeedback.mediumImpact();
    await Future<void>.delayed(const Duration(milliseconds: 120));
    await HapticFeedback.mediumImpact();
  }

  /// F8 (Paket 10): after each wake-up the Protokoll says whether the band
  /// reported its alarm. The armed time is remembered while it lies ahead
  /// (the band re-arms the next day right after firing); an hour after it,
  /// the band's last "FIRED" decides the line. Once per alarm.
  void _watchWake(AppState app) {
    const kWatch = 'opgg_wake_watch';
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final w = Prefs.getInt(kWatch, 0);
    if (w > 0 && now > w + 3600) {
      final fired = app.alarmFiredAt;
      final f = fired?.millisecondsSinceEpoch;
      final at = hhmm(DateTime.fromMillisecondsSinceEpoch(w * 1000));
      if (f != null && f ~/ 1000 >= w - 3 * 3600 && f ~/ 1000 <= w + 3600) {
        _notion.addLog('Wecker', true, 'Band hat um ${hhmm(fired!)} ausgelöst (gestellt $at)');
      } else {
        _notion.addLog('Wecker', false, 'Kein Auslösen vom Band gemeldet (gestellt $at)');
      }
      Prefs.setInt(kWatch, 0);
    }
    // Watch the next alarm, unless one that just passed still waits for its
    // hour (a changed alarm that still lies ahead replaces the watched one).
    final e = app.alarmEpoch;
    final cur = Prefs.getInt(kWatch, 0);
    if (e != null && e > now && e != cur && (cur == 0 || cur > now)) {
      Prefs.setInt(kWatch, e);
    }
  }

  void _goPage(int i) {
    _page.value = i;
    if (_pager.hasClients) {
      _pager.animateToPage(i,
          duration: const Duration(milliseconds: 380), curve: Curves.easeOutCubic);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    // Reload the derived data whenever a sync lands (newest sample moved).
    final key = app.lastSynced?.tsEpoch ?? -1;
    // Paket 9: Woche/Monat read Notion ("Schlaf", "Tageswerte"), so a new
    // mirror also reloads; the band data stays the source for writing them.
    _notion.repo = app.repo;
    // Not during build: it may write the Protokoll (notifies listeners).
    WidgetsBinding.instance.addPostFrameCallback((_) => _watchWake(app));
    _notion.bandDay ??= () => _bandDay;
    _notion.sleepNeed ??= () => _bandDay?.baseNeedMin ?? 480.0;
    if (_data == null || key != _syncKey || _notion.mirrorStamp != _mirrorKey) {
      _mirrorKey = _notion.mirrorStamp;
      // Band syncs go to the Protokoll — at most every 30 min, not per drain.
      final now = DateTime.now().millisecondsSinceEpoch;
      if (_syncKey != null && key > 0 && key != _syncKey && now - _bandLogAt > 30 * 60000) {
        _bandLogAt = now;
        _notion.addLog('Band', true,
            'Daten bis ${hhmm(DateTime.fromMillisecondsSinceEpoch(key * 1000))}');
      }
      _syncKey = key;
      // Paket 21b: new band data → fresh battery forecast and proposals.
      _battAt = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_loadBattery());
        unawaited(DetectedStore.instance.load(app));
      });
      _data = loadOpggDay(app.repo).then((band) {
        _bandDay = band;
        final d = _notion.overlay(band);
        _day = d;
        return d;
      });
    }

    // Paket 8b: a profile change (OPGG profile page or OpenStrap's form)
    // goes to Notion "Profil".
    if (!identical(app.user, _lastUser)) {
      _lastUser = app.user;
      final u = app.user;
      WidgetsBinding.instance.addPostFrameCallback((_) => _notion.profileChanged(u));
    }

    final kg = app.user?['weight_kg'] as num?;
    if (kg != _profileKg) {
      _profileKg = kg;
      WidgetsBinding.instance.addPostFrameCallback((_) => BodyStore.instance.adoptProfile(kg));
    }

    final pages =
        !_tab.hasTrend
            ? const <String>[]
            : _tab == OTab.fitness
                ? const ['Heute', 'Verlauf', 'Übungen'] // Paket 14: Woche + Monat = Verlauf
                : const ['Heute', 'Verlauf'];
    final todos = _todos(app);
    final mq = MediaQuery.of(context);
    final head = mq.padding.top + 48;
    final glyph = _set
        ? 'settings'
            : _tab.name;

    return Scaffold(
      backgroundColor: O.black,
      // One shared backdrop for all small glass pieces (Glass uses
      // BackdropFilter.grouped) instead of one per piece (F20).
      body: BackdropGroup(
        child: Stack(children: [
        const Positioned.fill(child: GlassBackdrop()),
        // Content runs under the header; pages pad themselves (pagePad).
        Positioned.fill(
          child: MediaQuery.removePadding(
            context: context,
            removeTop: true,
            removeBottom: true,
            child: PageInsets(
            top: head,
            bottom: 80,
            child: FutureBuilder<OpggDay>(
              future: _data,
              builder: (c, snap) {
                final d = snap.data;
                if (d == null) {
                  return const Center(
                      child: CircularProgressIndicator(color: O.ink3, strokeWidth: 2));
                }
                return _body(d, app);
              },
            ),
            ),
          ),
        ),
        // Paket 29b: soft edges where the page runs under the header and the
        // bottom buttons (iOS scroll edge), only while something is there.
        Positioned.fill(child: ScrollEdges(top: head, scrolled: _glowY, after: _after)),
        _TopBar(
          settings: false,
          title: _tab.label,
          app: app,
          onProfile: _profile,
        ),
        if (_focus.reminderDue && !_menu && !_prof)
          Positioned(
            top: head + 8,
            left: 12,
            right: 12,
            child: PauseNudge(
              text: '${hMin(_focus.sinceResume / 60000)} am Stück'
                  '${_focus.taskTitle == null ? '' : ' · ${_focus.taskTitle}'}',
              onPause: () {
                _focus.dismissReminder();
                _focus.primary();
              },
              onDismiss: _focus.dismissReminder,
            ),
          ),
        if (pages.length > 1 && !_menu && !_prof && !_dictOpen)
          Positioned(
            bottom: 30,
            left: 0,
            right: 0,
            child: Center(
              child: ValueListenableBuilder<int>(
                valueListenable: _page,
                builder: (_, p, __) => _Dots(n: pages.length, page: p, labels: pages, onPage: _goPage),
              ),
            ),
          ),
        ToastBar(dot: syncColor(_notion.state), top: head + 4),
        // Paket 21c (F25): the tab list slides in calmly from the right
        // (it grew too abruptly out of the round button).
        Positioned.fill(
          child: SlideIn(
            open: _menu,
            child: _TabList(
                    key: const ValueKey('tabs'),
                    current: _tab,
                    settingsOpen: _set,
                    onPick: _go,
                    onSettings: _toggleSettings,
                    focus: _focus.phase,
                    todos: todos,
                    // Paket 13: Band and Sync live only here now, top left.
                    // F24: a pill opens its window over the tab list; the
                    // list stays open.
                    pills: Row(mainAxisSize: MainAxisSize.min, children: [
                      _Pill(
                        onTap: () => setState(() {
                          _bandPop = !_bandPop;
                          _syncPop = false;
                          if (_bandPop) unawaited(_loadBattery());
                        }),
                        onLongPress: () => _held(() async {
                          if (!app.isPaired) return;
                          try {
                            await app.syncNow();
                          } catch (_) {}
                        }, (v) => _holdBand = v),
                        children: [
                          Dot(_holdBand ? O.orange : bandState(app).color),
                          const SizedBox(width: 6),
                          Text('Band${battShort(_batt) == null ? '' : ' · ${battShort(_batt)}'}',
                              style: const TextStyle(
                                  fontSize: 13, fontWeight: FontWeight.w600, color: O.ink2, fontFeatures: O.tabular)),
                        ],
                      ),
                      const SizedBox(width: 8),
                      _Pill(
                        onTap: () => setState(() {
                          _syncPop = !_syncPop;
                          _bandPop = false;
                        }),
                        onLongPress: () => _held(() async {
                          if (app.isPaired) {
                            try {
                              await app.syncNow();
                            } catch (_) {}
                          }
                          await _notion.sync(manual: true);
                        }, (v) => _holdSync = v),
                        children: [
                          Dot(_holdSync ? O.orange : syncColor(_notion.state)),
                          const SizedBox(width: 6),
                          const Text('Sync',
                              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: O.ink2)),
                          // Paket 8a: while an entry can still be taken back,
                          // the pill carries the undo mark; its popover offers
                          // "Rückgängig".
                          ListenableBuilder(
                            listenable: OToast.instance,
                            builder: (_, __) => OToast.instance.canUndo
                                ? const Padding(
                                    padding: EdgeInsets.only(left: 6),
                                    child: Icon(Icons.undo_rounded, size: 14, color: O.orange),
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ),
                    ]),
                  ),
          ),
        ),
        // F24: above the tab list, so a tap beside the window reaches it and
        // closes only the window.
        if (_menu && (_bandPop || _syncPop))
          Positioned.fill(
            child: GestureDetector(
              onTap: () => setState(() => _bandPop = _syncPop = false),
              child: const ColoredBox(color: Colors.transparent),
            ),
          ),
        if (_menu && _bandPop) _BandPopover(app: app, batt: _batt),
        if (_menu && _syncPop)
          _SyncPopover(
              n: _notion,
              onUndo: () {
                OToast.instance.undo();
                setState(() => _syncPop = false);
              }),
        // Paket 7c: dictation panel over the bottom buttons.
        Positioned(
          left: 12,
          right: 12,
          bottom: 96,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            child: _dictOpen
                // Paket 14: the panel lights up in the open tab's colour.
                ? TabAccent(
                    key: const ValueKey('dict'),
                    color: O.accentOf(_tab.name),
                    tab: _tab.name,
                    child: const DictPanel())
                : const SizedBox.shrink(key: ValueKey('none')),
          ),
        ),
        // Paket 10: in the settings both buttons below go away; the × at the
        // top leads back to the tab list.
        // Paket 13: no mic in the tab list.
        if (!_menu)
        Positioned(
          left: 20,
          bottom: 24,
          child: _MicButton(
              open: _micOn, onDown: _micDown, onUp: _micUp, accent: O.accentOf(_tab.name)),
        ),
        if (!(_menu && _set))
        Positioned(
          right: 20,
          bottom: 24,
          child: _NavButton(
            glyph: glyph,
            accent: _set ? O.ink : O.accentOf(_tab.name),
            open: _menu,
            todo: todos.isNotEmpty,
            label: _menu
                ? 'Tab-Liste schließen'
                : '${_tab.label} – Tabs zeigen'
                    '${todos.isEmpty ? '' : ', ${todos.length} offen'}',
            onTap: () => setState(() {
              final v = !_menu;
              // × leads back to the last tab, also from the settings (8a/11).
              _set = false;
              _closePops();
              _menu = v;
            }),
          ),
        ),
        // Paket 20a: the profile grows out of the profile button top left.
        Positioned.fill(
          child: Reveal(
            open: _prof,
            from: Alignment.topLeft,
            child: ProfilePage(
              key: const ValueKey('profile'),
              day: _day,
              onClose: () => setState(() => _prof = false),
            ),
          ),
        ),
      ]),
      ),
    );
  }

  Widget _body(OpggDay d, AppState app) {
    if (!app.isPaired) {
      return _Placeholder(
        icon: Icons.watch_outlined,
        title: 'Kein Band gekoppelt',
        text: 'Ohne Band wird nichts gemessen.',
        action: 'Band koppeln',
        onAction: () => Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => const RePair())),
      );
    }
    switch (_tab) {
      case OTab.overview:
      case OTab.sleep:
      case OTab.focus:
      case OTab.tasks:
      case OTab.fitness:
      case OTab.body:
      case OTab.nutrition:
      case OTab.routines:
      case OTab.diary:
      case OTab.health:
        final Widget today = switch (_tab) {
          OTab.fitness => FitnessToday(day: d),
          OTab.body => BodyToday(day: d),
          OTab.nutrition => NutritionToday(day: d),
          OTab.routines => RoutinesToday(onOpen: (t) => _go(OTab.values.byName(t))),
          OTab.tasks => TasksPage(
              energy: Energy.of(d).total,
              onStart: _startTask,
              onSettings: _settings,
              onFocus: () => _go(OTab.focus)),
          OTab.overview => OverviewToday(day: d, onOpen: (t) => _go(OTab.values.byName(t))),
          OTab.sleep => SleepToday(day: d),
          OTab.diary => DiaryToday(onSettings: _settings),
          OTab.health => HealthToday(day: d, onSettings: _settings),
          _ => FocusToday(energy: Energy.of(d).total),
        };
        return _FadeIn(
          key: ValueKey('${_tab.name}-$_gen'),
          // Paket 11: the pages know their tab colour (selected bars etc.).
          child: TabAccent(
          color: O.accentOf(_tab.name),
          tab: _tab.name,
          // Paket 14: gradient in the tab colour at the top, like Apple
          // Health; it moves up with the page being scrolled.
          child: Stack(children: [
          Positioned.fill(
            child: _TopGlow(color: O.glow(O.accentOf(_tab.name)), offset: _glowY),
          ),
          // Paket 29b: page length changes (data arriving, cards folding
          // open) update the bottom edge without a scroll.
          NotificationListener<ScrollMetricsNotification>(
          onNotification: (n) {
            if (n.metrics.axis == Axis.vertical && n.depth <= 2) {
              _below[_page.value] = n.metrics.extentAfter;
              _after.value = n.metrics.extentAfter;
            }
            return false;
          },
          child: NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n.metrics.axis == Axis.vertical && n.depth <= 2) {
              _scrolled[_page.value] = n.metrics.pixels;
              _glowY.value = n.metrics.pixels;
              _below[_page.value] = n.metrics.extentAfter;
              _after.value = n.metrics.extentAfter;
            }
            return false;
          },
          child: PageView(
          controller: _pager,
          onPageChanged: (i) {
            _page.value = i;
            _glowY.value = _scrolled[i] ?? 0;
            _after.value = _below[i] ?? 0;
          },
          // The next page is built ahead, so a swipe does not wait for it.
          allowImplicitScrolling: true,
          children: [
            today,
            // Paket 14: one Verlauf page, 7 or 30 days as picked on top.
            ValueListenableBuilder<int>(
              valueListenable: kPeriodDays,
              builder: (_, n, __) => switch (_tab) {
                OTab.overview => OverviewPeriod(day: d, n: n),
                OTab.sleep => SleepPeriod(day: d, n: n),
                OTab.tasks => TasksPeriod(n: n),
                OTab.fitness => FitnessPeriod(n: n, day: d),
                OTab.body => BodyPeriod(n: n, day: d),
                OTab.nutrition => NutritionPeriod(n: n, day: d),
                OTab.routines => RoutinesPeriod(n: n),
                OTab.diary => DiaryPeriod(n: n, day: d),
                OTab.health => HealthPeriod(day: d, n: n),
                _ => FocusPeriod(n: n),
              },
            ),
            if (_tab == OTab.fitness) const FitnessExercises(),
          ],
          ),
          ),
          ),
          ]),
          ),
        );
    }
  }
}

/// Paket 29b: iOS-style scroll edges. Under the floating header a short fade
/// from black, shown once the page is scrolled; above the bottom buttons the
/// same fade upwards, shown while more of the page lies below. Both ease in
/// over the first 24 px, so a page at rest at the top shows the tab gradient
/// untouched. A gradient only, no blur (a full-width blur costs too much).
class ScrollEdges extends StatelessWidget {
  final double top;
  final ValueListenable<double> scrolled, after;
  final double bottom;
  const ScrollEdges(
      {super.key, required this.top, required this.scrolled, required this.after, this.bottom = 112});
  static double _o(double v) => (v / 24).clamp(0.0, 1.0);
  static Widget _fade(bool down) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: down ? Alignment.topCenter : Alignment.bottomCenter,
            end: down ? Alignment.bottomCenter : Alignment.topCenter,
            colors: [
              O.black.withValues(alpha: .92),
              O.black.withValues(alpha: .7),
              O.black.withValues(alpha: 0),
            ],
            stops: const [0, .55, 1],
          ),
        ),
      );
  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: Stack(children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: top + 18,
            child: ValueListenableBuilder<double>(
              valueListenable: scrolled,
              builder: (_, y, child) => Opacity(opacity: _o(y), child: child),
              child: _fade(true),
            ),
          ),
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            height: bottom,
            child: ValueListenableBuilder<double>(
              valueListenable: after,
              builder: (_, y, child) => Opacity(opacity: _o(y), child: child),
              child: _fade(false),
            ),
          ),
        ]),
      );
}

/// Paket 14: gradient at the top of a tab like Apple Health — the darkened tab
/// colour behind the status bar and the tab name, running out into black. It
/// belongs to the page: scrolled down, it moves up out of sight, and comes
/// back when scrolled up again.
class _TopGlow extends StatelessWidget {
  final Color color;
  final ValueListenable<double> offset;
  const _TopGlow({required this.color, required this.offset});
  static const _h = 300.0;
  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: ValueListenableBuilder<double>(
          valueListenable: offset,
          builder: (_, y, child) {
            final up = y.clamp(0.0, _h);
            if (up >= _h) return const SizedBox.shrink();
            return Stack(children: [
              Positioned(top: -up, left: 0, right: 0, height: _h, child: child!),
            ]);
          },
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [color, color.withValues(alpha: .55), color.withValues(alpha: 0)],
                stops: const [0, .45, 1],
              ),
            ),
          ),
        ),
      );
}

/// A freshly picked tab fades in over 160 ms instead of popping in (F20).
class _FadeIn extends StatefulWidget {
  final Widget child;
  const _FadeIn({super.key, required this.child});
  @override
  State<_FadeIn> createState() => _FadeInState();
}

class _FadeInState extends State<_FadeIn> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 160))..forward();
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: CurvedAnimation(parent: _c, curve: Curves.easeOut), child: widget.child);
}

/// Rounded header button with the same border everywhere.
class _Pill extends StatefulWidget {
  final List<Widget> children;
  final VoidCallback? onTap, onLongPress;
  final double height;
  final EdgeInsets padding;
  const _Pill(
      {required this.children,
      this.onTap,
      this.onLongPress,
      this.height = 36,
      this.padding = const EdgeInsets.symmetric(horizontal: 13)});
  @override
  State<_Pill> createState() => _PillState();
}

class _PillState extends State<_Pill> with SingleTickerProviderStateMixin {
  // A short damped wiggle as visual confirmation of a long press.
  late final AnimationController _w =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 520));

  @override
  void dispose() {
    _w.dispose();
    super.dispose();
  }

  @override
  // Paket 20b: answers on touch like every button (smaller, dimmer).
  Widget build(BuildContext context) => Press(
        shrink: true,
        onTap: widget.onTap,
        onLongPress: widget.onLongPress == null
            ? null
            : () {
                _w.forward(from: 0);
                widget.onLongPress!();
              },
        child: AnimatedBuilder(
          animation: _w,
          builder: (context, child) {
            final t = _w.value;
            return Transform.rotate(
                angle: math.sin(t * math.pi * 6) * 0.09 * (1 - t), child: child);
          },
          // Paket 13: solid grey, no glass.
          child: Container(
            height: widget.height,
            padding: widget.padding,
            decoration: BoxDecoration(color: O.gray5, borderRadius: BorderRadius.circular(widget.height / 2)),
            child: Row(mainAxisSize: MainAxisSize.min, children: widget.children),
          ),
        ),
      );
}

// ── top bar ────────────────────────────────────────────────────────────────

({Color color, String label}) bandState(AppState app) {
  if (!app.isPaired) return (color: O.grey, label: 'kein Band');
  if (app.syncingNow) return (color: O.orange, label: 'synchronisiert gerade');
  return switch (app.device.connection) {
    'connected' => ((app.device.batteryPct ?? 100) < 20)
        ? (color: O.orange, label: 'Akku fast leer')
        : (color: O.green, label: 'verbunden'),
    'connecting' || 'scanning' => (color: O.orange, label: 'verbindet'),
    _ => (color: O.red, label: 'getrennt'),
  };
}

/// Floating, see-through header (Paket 7a): profile button and the tab name
/// on the left, Band and Sync on the right. Nothing else.
class _TopBar extends StatelessWidget {
  final bool settings; // settings page: title only, no profile
  final String title;
  final AppState app;
  final VoidCallback onProfile;
  const _TopBar({
    required this.settings,
    required this.title,
    required this.app,
    required this.onProfile,
  });

  @override
  Widget build(BuildContext context) {
    final name = '${app.user?['name'] ?? ''}'.trim();
    final initial = name.isEmpty ? null : name.characters.first.toUpperCase();
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: 48,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 12, 0),
            child: Row(children: [
              if (!settings) ...[
              Semantics(
                button: true,
                label: 'Profil',
                child: Press(
                  shrink: true, // Paket 20b
                  onTap: onProfile,
                  // Paket 12: solid grey with the first letter of the
                  // profile name, like Apple Health (person without a name).
                  child: Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(color: O.gray5, shape: BoxShape.circle),
                    child: initial == null
                        ? const Icon(Icons.person_rounded, size: 20, color: O.ink)
                        : Text(initial,
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: O.ink)),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              ],
              Expanded(
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3,
                        color: O.ink,
                        shadows: [Shadow(color: Color(0x73000000), blurRadius: 10, offset: Offset(0, 2))])),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Page dots at the bottom centre: one per page, the active one bright and a
/// little bigger. Tapping a dot jumps to that page; swiping still works.
class _Dots extends StatelessWidget {
  final int n, page;
  final List<String> labels;
  final ValueChanged<int> onPage;
  const _Dots({required this.n, required this.page, required this.labels, required this.onPage});
  @override
  Widget build(BuildContext context) => Glass(
        height: 44,
        press: false,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < n; i++)
            Semantics(
              button: true,
              selected: i == page,
              label: labels[i],
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onPage(i),
                child: SizedBox(
                  width: 24,
                  height: 44,
                  child: Center(
                    // Paket 20c: no overshoot (was 350 ms with a bounce).
                    child: AnimatedScale(
                      scale: i == page ? 1.15 : 1,
                      duration: const Duration(milliseconds: 250),
                      curve: Curves.easeOutCubic,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 250),
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: i == page ? O.ink : O.ink.withValues(alpha: 0.35),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ]),
      );
}

/// Round button at the bottom right: the current tab's symbol (× while the
/// tab list is open), orange dot when something is open (to-dos).
class _NavButton extends StatelessWidget {
  final String glyph, label;
  final Color accent; // Paket 12: only the to-do dot in the open tab's colour, symbol white
  final bool open, todo;
  final VoidCallback onTap;
  const _NavButton(
      {required this.glyph, required this.accent, required this.label, required this.open, required this.todo, required this.onTap});
  @override
  Widget build(BuildContext context) {
    final inner = Stack(children: [
              Center(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  child: open
                      ? const Icon(Icons.close_rounded, key: ValueKey('x'), size: 22, color: O.ink)
                      : Glyph(glyph, key: ValueKey(glyph), size: 22, color: O.ink),
                ),
              ),
            ]);
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        onTap: onTap,
        // Paket 13: as × (tab list open) solid grey instead of glass.
        // Paket 14: the to-do dot sits on the edge of the button (top right,
        // half over the rim), like a badge on iOS — no longer inside.
        child: Stack(clipBehavior: Clip.none, children: [
          open
              ? Container(
                  width: 56,
                  height: 56,
                  decoration: const BoxDecoration(color: O.gray5, shape: BoxShape.circle),
                  child: inner)
              : Glass(width: 56, height: 56, child: inner),
          if (todo && !open)
            Positioned(
              top: 1,
              right: 1,
              child: Container(
                width: 13,
                height: 13,
                decoration: BoxDecoration(
                  color: accent,
                  shape: BoxShape.circle,
                  border: Border.all(color: O.black, width: 2),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Mic button at the bottom left (Paket 7c): Milchglas, light while dictating.
class _MicButton extends StatelessWidget {
  final bool open;
  final VoidCallback onDown, onUp; // Paket 13: hold to speak
  final Color accent; // Paket 14: lights up in the tab colour instead of white
  const _MicButton({required this.open, required this.onDown, required this.onUp, required this.accent});
  @override
  Widget build(BuildContext context) {
    const stroke = '#ffffff';
    return Semantics(
      button: true,
      toggled: open,
      label: open ? 'Diktat schließen' : 'Zum Diktieren gedrückt halten',
      // Paket 13: press and hold to speak, let go to see what was heard.
      child: Listener(
        onPointerDown: (_) => onDown(),
        onPointerUp: (_) => onUp(),
        onPointerCancel: (_) => onUp(),
        child: Glass(
          width: 56,
          height: 56,
          color: open ? O.tone(accent).withValues(alpha: .85) : const Color(0x14FFFFFF),
          child: Center(
            child: SvgPicture.string(
              '<svg viewBox="0 0 24 24" fill="none" stroke="$stroke" stroke-width="2" stroke-linecap="round" '
              'stroke-linejoin="round"><rect x="9" y="3" width="6" height="11" rx="3"/>'
              '<path d="M5.5 11a6.5 6.5 0 0 0 13 0M12 17.5V21"/></svg>',
              width: 22,
              height: 22,
            ),
          ),
        ),
      ),
    );
  }
}

/// Tab list (full screen over the open tab, Paket 12): gear → settings, then one card per tab.
class _TabList extends StatelessWidget {
  final OTab? current;
  final bool settingsOpen;
  final ValueChanged<OTab> onPick;
  final VoidCallback onSettings;
  final FPhase focus;
  final Map<OTab, String> todos;
  final Widget pills; // Band and Sync (Paket 13)
  const _TabList(
      {super.key,
      required this.current,
      required this.settingsOpen,
      required this.onPick,
      required this.onSettings,
      required this.focus,
      required this.todos,
      required this.pills});
  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    const gearRow = 44.0 + 18; // gear plus the gap below it
    return ClipRect(
      child: BackdropFilter(
        // Paket 12: the open tab stays visible behind the list, only a
        // little blurred and without a dark tint. The settings get a solid
        // black page of their own.
        filter: ImageFilter.blur(sigmaX: 5, sigmaY: 5),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          color: settingsOpen ? O.black : const Color(0x00000000),
          child: Stack(children: [
            Positioned.fill(
              // Paket 20a: the settings come down from the gear and go back
              // up; the tab cards fade.
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 280),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeOutCubic,
                transitionBuilder: (child, a) =>
                    fromTopTransition(child, a, slideKey: const ValueKey('set')),
                child: settingsOpen
                    // Paket 8 (11): the settings open in place of the tab
                    // cards, under the gear that stays put.
                    ? MediaQuery.removePadding(
                        key: const ValueKey('set'),
                        context: context,
                        removeTop: true,
                        removeBottom: true,
                        child: PageInsets(
                          top: top + 8 + gearRow - 14,
                          bottom: 24, // Paket 10: no buttons below in the settings
                          child: const OpggSettings(bandState: bandState),
                        ),
                      )
                    : ListView(
                        key: const ValueKey('tabs'),
                        padding: EdgeInsets.fromLTRB(16, top + 8 + gearRow, 16, 110),
                        // Paket 21c: two cards side by side, so more tabs
                        // fit without scrolling.
                        children: [
                          for (var i = 0; i < OTab.values.length; i += 2) ...[
                            IntrinsicHeight(
                              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                Expanded(child: _card(OTab.values[i])),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: i + 1 < OTab.values.length
                                      ? _card(OTab.values[i + 1])
                                      : const SizedBox.shrink(),
                                ),
                              ]),
                            ),
                            const SizedBox(height: 12),
                          ],
                        ],
                      ),
              ),
            ),
            Positioned(
              top: top + 8,
              left: 22,
              right: 20,
              child: Row(children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 180),
                      child: settingsOpen
                          ? const Text('Einstellungen',
                              key: ValueKey('t'),
                              style: TextStyle(
                                  fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.3, color: O.ink))
                          : KeyedSubtree(key: const ValueKey('p'), child: pills),
                    ),
                  ),
                ),
                Semantics(
                  button: true,
                  selected: settingsOpen,
                  label: settingsOpen ? 'Einstellungen schließen, zurück zur Tab-Liste' : 'Einstellungen',
                  child: Press(
                    shrink: true, // Paket 20b
                    onTap: onSettings,
                    // Paket 13: solid grey, no glass. Paket 10: in the
                    // settings the gear becomes × (back to the tab list).
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: const BoxDecoration(color: O.gray5, shape: BoxShape.circle),
                      child: Center(
                          child: settingsOpen
                              ? const Icon(Icons.close, size: 20, color: O.ink)
                              : const Glyph('settings', size: 18)),
                    ),
                  ),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _card(OTab t) {
    final todo = todos[t];
    final cur = t == current;
    // Paket 21c (Jonas, 06.12.): only symbol, name and the to-do dot; the
    // line below is gone (it stays readable for VoiceOver).
    return Semantics(
      button: true,
      selected: cur,
      label: todo == null ? t.label : '${t.label}, $todo',
      excludeSemantics: true,
      child: Press(
        shrink: true, // Paket 20b
        onTap: () => onPick(t),
        child: Container(
          constraints: const BoxConstraints(minHeight: 96),
          padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
          // Paket 12: solid grey like the cards in Apple Health; the open
          // tab keeps a fine white edge.
          decoration: BoxDecoration(
            color: O.gray6,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: cur ? const Color(0x47FFFFFF) : O.gray6),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              // Paket 12: symbol without its frame, in the tab colour like Health.
              Glyph(t.name, size: 28, color: O.accentOf(t.name)),
              const Spacer(),
              // Paket 11: the list stays neutral; only a to-do shows the tab colour.
              if (todo != null) Padding(padding: const EdgeInsets.only(top: 4), child: Dot(O.accentOf(t.name), blink: false)),
            ]),
            const Spacer(),
            const SizedBox(height: 12),
            Text(t.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: O.ink)),
          ]),
        ),
      ),
    );
  }
}

/// Paket 21b: how long the band still lasts, short for the pill ("2 T",
/// "14 h", "lädt"); null when OpenStrap cannot tell yet.
String? battShort(BatteryForecast? f) {
  if (f == null) return null;
  if (f.note == ForecastNote.charging) return 'lädt';
  final e = f.predictedEmptyAt;
  if (e == null) return null;
  final h = e.difference(DateTime.now()).inHours;
  if (h < 0) return null;
  return h >= 48 ? '${(h / 24).floor()} T' : '$h h';
}

/// The same, in words for the band window.
String battLong(BatteryForecast? f) {
  if (f?.note == ForecastNote.charging) return 'Band lädt';
  final e = f?.predictedEmptyAt;
  if (e == null) return 'Reicht bis —';
  return 'Reicht bis ca. ${kWd[e.weekday - 1]} ${hhmm(e)} Uhr';
}

class _BandPopover extends StatelessWidget {
  final AppState app;
  final BatteryForecast? batt; // Paket 21b
  const _BandPopover({required this.app, this.batt});
  @override
  Widget build(BuildContext context) {
    final band = bandState(app);
    final top = MediaQuery.of(context).padding.top + 60; // Paket 13: under the pills in the tab list
    final pct = app.device.batteryPct;
    final last = app.lastSynced?.tsEpoch;
    final hr = app.liveHr;
    return Positioned(
      top: top,
      left: 16,
      width: 240,
      child: Material(
        color: O.pill,
        borderRadius: BorderRadius.circular(14),
        elevation: 12,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Dot(band.color, size: 8),
              const SizedBox(width: 7),
              Text('Band ${band.label}',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: O.ink)),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              _stat('Akku', pct == null ? '—' : '${pct.round()} %'),
              _stat('Puls', hr == null ? '—' : '$hr'),
              _stat('Daten bis',
                  last == null ? '—' : hhmm(DateTime.fromMillisecondsSinceEpoch(last * 1000))),
            ]),
            const SizedBox(height: 8),
            // Paket 21b: OpenStrap's forecast from the battery readings.
            Text(battLong(batt), style: const TextStyle(fontSize: 12, color: O.ink2, fontFeatures: O.tabular)),
            const SizedBox(height: 6),
            const Text('Gedrückt halten: Daten jetzt abholen',
                style: TextStyle(fontSize: 11, color: O.ink3)),
          ]),
        ),
      ),
    );
  }

  Widget _stat(String l, String v) => Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(l, style: const TextStyle(fontSize: 11, color: O.ink3)),
          Text(v,
              style: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600, color: O.ink, fontFeatures: O.tabular)),
        ]),
      );
}

class _SyncPopover extends StatelessWidget {
  final NotionStore n;
  final VoidCallback onUndo;
  const _SyncPopover({required this.n, required this.onUndo});
  @override
  Widget build(BuildContext context) {
    final st = n.state;
    final top = MediaQuery.of(context).padding.top + 60; // Paket 13: under the pills in the tab list
    return Positioned(
      top: top,
      left: 16,
      width: 240,
      child: Material(
        color: O.pill,
        borderRadius: BorderRadius.circular(14),
        elevation: 12,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Dot(syncColor(st), size: 8),
              const SizedBox(width: 7),
              Expanded(
                child: Text(st == SyncState.off ? 'Notion nicht verbunden' : 'Notion ${syncLabel(st, n)}',
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: O.ink)),
              ),
            ]),
            const SizedBox(height: 8),
            Text('Letzter Sync ${agoLabel(n.lastOk)} · ${n.queue.length} ausstehend',
                style: const TextStyle(fontSize: 12, color: O.ink2)),
            const SizedBox(height: 8),
            const Text('Gedrückt halten: Band und Notion jetzt abgleichen · automatisch alle 15 min',
                style: TextStyle(fontSize: 11, color: O.ink3)),
            ListenableBuilder(
              listenable: OToast.instance,
              builder: (_, __) {
                final t = OToast.instance;
                if (!t.canUndo) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Row(children: [
                    Expanded(
                        child: Text(t.msg ?? '',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12, color: O.ink2))),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: onUndo,
                      child: Container(
                        height: 32,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: O.raised, borderRadius: BorderRadius.circular(9)), // Paket 14: grey, not white
                        child: Text('Rückgängig ${t.secondsLeft} s',
                            style: const TextStyle(
                                fontSize: 12, fontWeight: FontWeight.w600, color: O.ink, fontFeatures: O.tabular)),
                      ),
                    ),
                  ]),
                );
              },
            ),
          ]),
        ),
      ),
    );
  }
}

class _Placeholder extends StatelessWidget {
  final IconData icon;
  final String title, text;
  final String? action;
  final VoidCallback? onAction;
  const _Placeholder(
      {required this.icon, required this.title, required this.text, this.action, this.onAction});
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 40, color: O.ink3),
            const SizedBox(height: 14),
            Text(title,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: O.ink)),
            const SizedBox(height: 6),
            Text(text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 13, color: O.ink3)),
            if (action != null) ...[
              const SizedBox(height: 18),
              SizedBox(width: 240, child: OButton(action!, onTap: onAction, primary: false, height: 46)),
            ],
          ]),
        ),
      );
}
