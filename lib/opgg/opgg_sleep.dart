// Schlaf: Nacht / Wecker / Wind-down, plus Woche/Monat trends.
// The alarm goes through AppState.setAlarm (band vibration); its state comes
// from alarmArmOf so this screen and the engine can never disagree.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/activity_suggestion.dart' show ActivityKind;
import '../state/alarm_schedule.dart' show AlarmScheduleEntry;
import '../state/app_state.dart';
import '../state/prefs.dart';
import 'opgg_engine.dart' show AlarmArmState, alarmArmOf;
import 'opgg_charts.dart';
import 'opgg_data.dart';
import 'opgg_detected.dart';
import 'opgg_overview.dart' show Energy;
import 'opgg_sleepinsight.dart';
import 'opgg_style.dart';
import 'opgg_sync.dart' show NotionStore;

/// Paket 18d (Jonas, 05.12.): no switch any more — Nacht, Wecker and
/// Wind-down stand one below the other.
class SleepToday extends StatefulWidget {
  final OpggDay day;
  const SleepToday({super.key, required this.day});
  @override
  State<SleepToday> createState() => _SleepTodayState();
}

class _SleepTodayState extends State<SleepToday> {
  final _wind = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final day = widget.day;
    return ListView(
      padding: pagePad(context),
      children: [
        // Paket 24 (Jonas, 06.12.): both reports on top – the KI sleep
        // report (pen) and "Was war anders?" (no KI).
        SleepReportHead(day: day),
        const SizedBox(height: 8),
        WhatDifferentCard(day: day),
        const SizedBox(height: 24),
        // Paket 21a: naps the band found, to take over or drop.
        const DetectedCard(kind: ActivityKind.nap),
        const SectionHead('NACHT'),
        const SizedBox(height: 8),
        _Night(day: day),
        // Paket 23: OpenStrap's alertness forecast for today.
        const SizedBox(height: 12),
        const AlertnessCard(),
        const SizedBox(height: 24),
        const SectionHead('WECKER'),
        const SizedBox(height: 8),
        _Alarm(
            day: day,
            onWind: () {
              // Paket 24: the button on the alarm starts the wind-down too.
              openWindDown();
              setState(() {});
              WidgetsBinding.instance.addPostFrameCallback((_) {
                final c = _wind.currentContext;
                if (c != null) {
                  Scrollable.ensureVisible(c, duration: const Duration(milliseconds: 400), curve: Curves.easeOut);
                }
              });
            }),
        const SizedBox(height: 24),
        SectionHead('WIND-DOWN', key: _wind),
        const SizedBox(height: 8),
        _WindDown(day: day),
      ],
    );
  }
}

/// Sleep need if OpenStrap has learned it, else Jonas' 8 h goal (minutes).
/// Paket 28 (F29): the learned personal need (OpenStrap's baseline), else
/// Jonas' 8 h goal. Every night is measured against this one.
double needOrGoal(OpggDay d) => d.baseNeedMin ?? 480;

/// Paket 28 (F29): what to sleep TONIGHT — OpenStrap's recommendation
/// (baseline + catching up debt + strain − naps), else [needOrGoal].
double bedNeed(OpggDay d) => d.tonightNeedMin ?? needOrGoal(d);

/// "Grundbedarf 8 h + Nachholen 1 h 30 + Training 20 min", null when there is
/// no recommendation or it equals the baseline.
String? bedNeedWhy(OpggDay d) {
  final t = d.tonightNeedMin, b = d.baseNeedMin;
  if (t == null || b == null || (t - b).abs() < 1) return null;
  final sb = d.strainBonusMin ?? 0, nc = d.napCreditMin ?? 0;
  final rest = (t - b - sb + nc).round();
  return [
    'Grundbedarf ${hMin(b)}',
    if (rest > 0) '+ Nachholen ${hMin(rest.toDouble())}',
    if (sb > 0) '+ Training ${hMin(sb.toDouble())}',
    if (nc > 0) '− Nickerchen ${hMin(nc.toDouble())}',
  ].join(' ');
}

/// Next armed alarm in the future, or null.
DateTime? nextAlarm(AppState app) {
  final (at, _) = alarmArmOf(app);
  return at != null && at.isAfter(DateTime.now()) ? at : null;
}

// ── Nacht ────────────────────────────────────────────────────────────────────

class _Night extends StatelessWidget {
  final OpggDay day;
  const _Night({required this.day});
  @override
  Widget build(BuildContext context) {
    final t = day.today;
    final last = day.latest('sleep');
    final nightDay = last == null ? null : DateTime.fromMillisecondsSinceEpoch(last.t * 1000);
    double? stage(String k) => nightDay == null ? null : day.on(k, nightDay);
    // The Today bundle waits ~1 h past wake before it shows the night; the
    // derive's stored night is the same measurement, so read that meanwhile.
    final dur = t.sleepDuration.value?.toDouble() ?? stage('sleep');
    final need = day.baseNeedMin;
    final eff = t.sleepEfficiency.value?.toDouble() ?? stage('efficiency');
    final deep = stage('deep'), light = stage('light'), rem = stage('rem');
    final stagesKnown = deep != null && light != null && rem != null;
    final total = stagesKnown ? deep + light + rem : 0.0;

    final st = t.status;
    final now = DateTime.now();
    final shownToday = nightDay != null &&
        nightDay.year == now.year &&
        nightDay.month == now.month &&
        nightDay.day == now.day;
    // OpenStrap still holds tonight's night back (about an hour past wake).
    final evaluating = !shownToday &&
        st != null &&
        (st.overnightBuilding || st.overnightState == 'provisional');
    // F30: the span (from–to) and the duration must belong to the same night.
    // The duration comes from the Today bundle (this morning's night) or the
    // stored night of [nightDay]; the span only when its wake falls on that
    // same day, otherwise no span (the date stands instead) — never the
    // times of an older night next to a newer duration.
    final durDay = t.sleepDuration.value != null ? DateTime(now.year, now.month, now.day) : nightDay;
    final n = day.night;
    final wake = n == null ? null : DateTime.fromMillisecondsSinceEpoch(n.wake * 1000);
    final sameNight = wake != null &&
        durDay != null &&
        wake.year == durDay.year &&
        wake.month == durDay.month &&
        wake.day == durDay.day;
    final range = !sameNight
        ? null
        : '${hhmm(DateTime.fromMillisecondsSinceEpoch(n!.onset * 1000))} – ${hhmm(wake)}';
    final goal = need ?? 480;
    final gap = dur == null ? null : dur - goal;
    double? nightVal(String k, num? today) => today?.toDouble() ?? (nightDay == null ? null : day.on(k, nightDay));
    final nHrv = nightVal('hrv', t.hrv?.rmssd), nRhr = nightVal('resting_hr', t.restingHr.value);
    final nResp = nightVal('resp_rate', t.resp?.value);

    if (evaluating && dur == null) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: wellDeco(),
        child: Row(children: [
          Dot(O.orange),
          SizedBox(width: 10),
          Expanded(
            child: Text('Nacht wird noch ausgewertet – sie erscheint etwa eine Stunde nach dem Aufwachen.',
                style: TextStyle(fontSize: 13, color: O.ink2)),
          ),
        ]),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionHead(durDay == null ? 'Letzte Nacht' : nightLabel(durDay).replaceFirst('letzte', 'Letzte'),
          hint: range ?? (durDay == null ? null : wdDm(durDay))),
      if (evaluating) ...[
        const SizedBox(height: 6),
        Row(children: [
          Dot(O.orange, size: 6),
          SizedBox(width: 6),
          Text('Heutige Nacht wird noch ausgewertet', style: O.small),
        ]),
      ],
      const SizedBox(height: 10),
      Container(
        padding: const EdgeInsets.all(16),
        decoration: wellDeco(),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(dur == null ? '--' : hMin(dur),
                style: TextStyle(
                    fontSize: 40, letterSpacing: -0.8, height: 1.05, fontWeight: FontWeight.w300, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
            const SizedBox(width: 10),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(need == null ? 'von 8 h Ziel' : 'von ${hMin(need)} Grundbedarf', style: O.small),
            ),
            const Spacer(),
            if (gap != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(gap >= 0 ? 'Ziel erreicht' : '−${hMin(-gap)} zum Ziel',
                    style: TextStyle(fontSize: 13, color: gap >= 0 ? O.green : O.ink2)),
              ),
          ]),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: dur == null ? 0 : (dur / (need ?? 480)).clamp(0.0, 1.0),
              minHeight: 6,
              backgroundColor: O.raised,
              valueColor: AlwaysStoppedAnimation(O.tone(TabAccent.of(context))), // Paket 14
            ),
          ),
          const SizedBox(height: 16),
          // Stage bar: only when all three stages exist — never an invisible gap.
          if (stagesKnown && total > 0) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                height: 14,
                child: Row(children: [
                  Expanded(flex: (deep / total * 1000).round(), child: Container(color: O.tone(TabAccent.of(context)))),
                  const SizedBox(width: 2),
                  Expanded(flex: (rem / total * 1000).round(), child: Container(color: O.bar)),
                  const SizedBox(width: 2),
                  Expanded(flex: (light / total * 1000).round(), child: Container(color: O.raised)),
                ]),
              ),
            ),
            const SizedBox(height: 10),
          ],
          Row(children: [
            _kv('Tief', deep == null ? '—' : hMin(deep), O.tone(TabAccent.of(context))),
            _kv('REM', rem == null ? '—' : hMin(rem), O.bar),
            _kv('Leicht', light == null ? '—' : hMin(light), O.raised),
            _kv('Effizienz', eff == null ? '—' : '${eff.round()} %', null),
          ]),
        ]),
      ),
      const SizedBox(height: 10),
      Row(children: [
        for (final v in [
          ('HRV nachts', nHrv?.round().toString(), 'ms'),
          ('Ruhepuls', nRhr?.round().toString(), 'bpm'),
          ('Atmung', nResp == null ? null : de(nResp, 1), '/min'),
        ]) ...[
          if (v.$1 != 'HRV nachts') const SizedBox(width: 8),
          Expanded(
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: tileDeco(),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(v.$1, style: O.small),
                const SizedBox(height: 3),
                Text(v.$2 ?? '—',
                    style: TextStyle(
                        fontSize: 20, letterSpacing: -0.3, fontWeight: FontWeight.w500, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
                Text(v.$3, style: TextStyle(fontSize: 11, color: O.ink3)),
              ]),
            ),
          ),
        ],
      ]),
      if (dur == null) ...[
        const SizedBox(height: 10),
        Text('Noch keine Nacht erfasst. Band über Nacht tragen, morgens synchronisiert es von selbst.',
            style: O.small),
      ],
    ]);
  }

  Widget _kv(String k, String v, Color? c) => Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            if (c != null) ...[Dot(c, size: 6, blink: false), const SizedBox(width: 5)],
            Text(k, style: TextStyle(fontSize: 11, color: O.ink3)),
          ]),
          const SizedBox(height: 2),
          Text(v,
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w600, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
        ]),
      );
}

// ── Wecker ───────────────────────────────────────────────────────────────────

DateTime nextAt(int h, int m) {
  final now = DateTime.now();
  var at = DateTime(now.year, now.month, now.day, h, m);
  if (!at.isAfter(now)) at = DateTime(now.year, now.month, now.day + 1, h, m);
  return at;
}

/// Saves the wake time [h]:[m] for [days] (0 = Mo … 6 = So) with a smart
/// window of [win] minutes (0 = fest). Used by the Wecker card and the
/// Diktat (Paket 10). True when the band has it.
Future<bool> applyAlarm(AppState app, int h, int m, Set<int> days, int win) async {
  final on = {for (final e in app.alarmSchedule) if (e.enabled) e.weekday};
  // One time for every weekday (one band write), then flip only the days
  // whose on/off changed. The schedule is saved even when offline.
  var onBand = await app.setWakeTimeAllDays(hour: h, minute: m);
  for (var i = 0; i < 7; i++) {
    final want = days.contains(i);
    final cur = app.alarmSchedule.where((e) => e.weekday == i).firstOrNull;
    if (want != on.contains(i) || (want && (cur?.smartWindowMinutes ?? 0) != win)) {
      onBand = await app.setScheduleDay(weekday: i, enabled: want, smartWindowMinutes: want ? win : null);
    }
  }
  // F8: what was saved, so a missed smart wake can be checked later.
  final dayNames = [for (var i = 0; i < 7; i++) if (days.contains(i)) kWd[i]].join(', ');
  NotionStore.instance.addLog('Band', true,
      'Wecker gespeichert: ${dayNames.isEmpty ? 'keine Tage' : dayNames} ${pad2(h)}:${pad2(m)} · '
      '${win > 0 ? 'Smart, bis $win min früher' : 'fest'}${onBand ? '' : ' (noch nicht am Band)'}');
  return onBand;
}

class _Alarm extends StatefulWidget {
  final OpggDay day;
  final VoidCallback onWind;
  const _Alarm({required this.day, required this.onWind});
  @override
  State<_Alarm> createState() => _AlarmState();
}

/// The alarm is the engine's WEEKLY SCHEDULE, not a one-shot SET_ALARM: on
/// every connect/sync the engine re-arms the next scheduled occurrence — and
/// with an empty schedule it DISABLES whatever the band holds. A one-shot set
/// from here was therefore wiped by the first reconnect during the night.
class _AlarmState extends State<_Alarm> {
  int? _h, _m; // picked, not yet saved
  Set<int>? _days; // 0=Mo..6=So, edited, not yet saved
  int? _win; // 0 = fest, else smart window in minutes (edited, not yet saved)
  bool _busy = false;
  bool _open = false; // Paket 24: folded until tapped
  String? _err, _info;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final (armedAt, state) = alarmArmOf(app);
    final now = DateTime.now();
    final sched = app.alarmSchedule;
    final on = {for (final e in sched) if (e.enabled) e.weekday};
    final firstOn = sched.where((e) => e.enabled).firstOrNull;
    final live = armedAt != null && armedAt.isAfter(now);

    final h = _h ?? firstOn?.hour ?? (live ? armedAt.hour : 7);
    final m = _m ?? firstOn?.minute ?? (live ? armedAt.minute : 0);
    // Nothing scheduled yet: suggest the day of the next occurrence.
    final days = _days ?? (on.isNotEmpty ? on : {nextAt(h, m).weekday - 1});
    final timeDirty = firstOn == null || firstOn.hour != h || firstOn.minute != m;
    final savedWin = firstOn?.smartWindowMinutes ?? 0;
    final win = _win ?? savedWin;
    final dirty = (_days != null && !_sameSet(_days!, on)) ||
        (_h != null && timeDirty) ||
        (_win != null && _win != savedWin) ||
        on.isEmpty;

    final (Color dot, String status) = _err != null
        ? (O.red, _err!)
        : on.isEmpty
            ? (O.grey, 'Kein Wecker gestellt')
            : !live
                ? (O.orange, _info ?? 'Gespeichert – geht beim nächsten Verbinden ans Band')
                : switch (state) {
                    AlarmArmState.confirmed => (
                        O.green,
                        armedWin(sched, armedAt, savedWin) > 0
                            ? 'Weckt in leichtem Schlaf ab '
                                '${hhmm(armedAt.subtract(Duration(minutes: armedWin(sched, armedAt, savedWin))))} · spätestens ${_when(armedAt)}'
                            : 'Band vibriert ${_when(armedAt)}'
                      ),
                    AlarmArmState.pending => (O.orange, 'Wird ans Band gesendet …'),
                    _ => (O.orange, 'Gestellt für ${_when(armedAt)}, Band hat nicht bestätigt'),
                  };

    final next = _nextFor(days, h, m);
    final until = next?.difference(now);

    final bed = next == null ? '--:--' : hhmm(next.subtract(Duration(minutes: bedNeed(widget.day).round())));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionHead('Wecker',
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            Dot(dot),
            const SizedBox(width: 6),
            Text(on.isEmpty ? 'aus' : 'aktiv', style: O.small),
            if (_open) ...[
              const SizedBox(width: 4),
              Press(
                semanticLabel: 'Einklappen', // Paket 29c
                onTap: () => setState(() => _open = false),
                child: Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(Icons.expand_less, size: 18, color: O.ink3),
                ),
              ),
            ],
          ])),
      const SizedBox(height: 10),
      // Paket 24: folded like the training on Fitness – one card with the
      // time, its status and the bedtime; a tap opens the full alarm.
      AnimatedSize(
        duration: reducedMotion(context) ? Duration.zero : const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: !_open
            ? Press(
                onTap: () => setState(() => _open = true),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
                  decoration: wellDeco(),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(on.isEmpty ? '--:--' : '${pad2(h)}:${pad2(m)}',
                            style: TextStyle(
                                fontSize: 28, letterSpacing: -0.5,
                                fontWeight: FontWeight.w300,
                                height: 1.1,
                                color: on.isEmpty ? O.dim : O.ink,
                                fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
                        const SizedBox(height: 4),
                        Text(status, style: O.small, maxLines: 2, overflow: TextOverflow.ellipsis),
                        if (on.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text('Ins Bett um $bed', style: O.small),
                        ],
                      ]),
                    ),
                    Text(on.isEmpty ? 'Stellen' : 'Ändern', style: O.small),
                    Icon(Icons.chevron_right, size: 20, color: O.ink3),
                  ]),
                ),
              )
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _full(
                app, h, m, days, on, win, dirty, dot, status, next, until, bed, savedWin)),
      ),
    ]);
  }

  List<Widget> _full(AppState app, int h, int m, Set<int> days, Set<int> on, int win, bool dirty, Color dot,
          String status, DateTime? next, Duration? until, String bed, int savedWin) =>
      [
      Container(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 14),
        decoration: wellDeco(),
        child: Column(children: [
          // The time itself is the picker: arrows step it, dragging the
          // digits up or down scrolls through the values.
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              _TimeUnit(
                  value: h,
                  max: 24,
                  step: 1,
                  onChanged: (v) => setState(() {
                        _h = v;
                        _m = m;
                        _err = null;
                      })),
              Padding(
                padding: EdgeInsets.only(bottom: 6),
                child: Text(':',
                    style: TextStyle(fontSize: 56, letterSpacing: -1.1, height: 1.05, fontWeight: FontWeight.w200, color: O.ink3)),
              ),
              _TimeUnit(
                  value: m,
                  max: 60,
                  step: 5,
                  onChanged: (v) => setState(() {
                        _h = h;
                        _m = v;
                        _err = null;
                      })),
            ]),
          ),
          const SizedBox(height: 6),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var i = 0; i < 7; i++)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: GestureDetector(
                  onTap: () => setState(() {
                    final n = {...days};
                    n.contains(i) ? n.remove(i) : n.add(i);
                    _days = n;
                    _err = null;
                  }),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    width: 38,
                    height: 34,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: days.contains(i) ? O.sel : O.pill,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(kWd[i],
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: days.contains(i) ? O.ink : O.ink3)),
                  ),
                ),
              ),
          ]),
          const SizedBox(height: 10),
          Text(
              next == null || until == null
                  ? 'Kein Tag ausgewählt'
                  : 'nächster: ${_when(next)} · in ${until.inHours} h ${pad2(until.inMinutes % 60)} min',
              style: O.small),
        ]),
      ),
      const SizedBox(height: 10),
      Row(children: [
        Dot(dot),
        const SizedBox(width: 8),
        Expanded(child: Text(status, style: TextStyle(fontSize: 13, color: O.ink2))),
      ]),
      const SizedBox(height: 14),
      Seg(
          labels: const ['Fest', 'Smart'],
          index: win > 0 ? 1 : 0,
          onPick: (i) => setState(() => _win = i == 0 ? 0 : (savedWin > 0 ? savedWin : 30)),
          height: 34),
      if (win > 0) ...[
        const SizedBox(height: 12),
        Text('IN LEICHTEM SCHLAF, BIS ZU … FRÜHER', style: O.label),
        const SizedBox(height: 8),
        Row(children: [
          for (final w in const [15, 30, 45]) ...[
            if (w != 15) const SizedBox(width: 8),
            Expanded(
              child: GestureDetector(
                onTap: () => setState(() => _win = w),
                child: Container(
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                      color: win == w ? O.sel : O.pill, borderRadius: BorderRadius.circular(10)),
                  child: Text('$w min',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: win == w ? O.ink : O.ink2)),
                ),
              ),
            ),
          ],
        ]),
      ],
      const SizedBox(height: 14),
      Row(children: [
        if (on.isNotEmpty) ...[
          Expanded(
            child: OButton('Aus', onTap: _busy ? null : () => _clear(app), primary: false, height: 48),
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          flex: 2,
          child: OButton(
            _busy ? 'Sende …' : (on.isEmpty ? 'Wecker stellen' : (dirty ? 'Speichern' : 'Gestellt')),
            onTap: (_busy || !dirty || days.isEmpty) ? null : () => _save(app, h, m, days, on, win),
            height: 48,
          ),
        ),
      ]),
      const SizedBox(height: 14),
      Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
        decoration: tileDeco(),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  widget.day.tonightNeedMin == null
                      ? 'Für ${hMin(bedNeed(widget.day))} Schlaf ins Bett um'
                      : 'Heute Nacht empfohlen ${hMin(bedNeed(widget.day))} · ins Bett um',
                  style: O.small),
              Text(
                  next == null
                      ? '--:--'
                      : hhmm(next.subtract(Duration(minutes: bedNeed(widget.day).round()))),
                  style: TextStyle(
                      fontSize: 22, letterSpacing: -0.4, fontWeight: FontWeight.w500, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
              if (bedNeedWhy(widget.day) case final why?) Text(why, style: O.small),
            ]),
          ),
          SizedBox(
              width: 120,
              child: OButton('Wind-down', primary: false, height: 44, onTap: widget.onWind)),
        ]),
      ),
      const SizedBox(height: 10),
      Text(
          'Wiederholt sich an den markierten Tagen. Das Band vibriert auch ohne Handy in der Nähe.',
          style: O.small),
    ];

  static bool _sameSet(Set<int> a, Set<int> b) => a.length == b.length && a.containsAll(b);

  DateTime? _nextFor(Set<int> days, int h, int m) {
    if (days.isEmpty) return null;
    final now = DateTime.now();
    for (var k = 0; k <= 7; k++) {
      final t = DateTime(now.year, now.month, now.day + k, h, m);
      if (t.isAfter(now) && days.contains(t.weekday - 1)) return t;
    }
    return null;
  }

  String _when(DateTime t) {
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    final day = (t.year == now.year && t.month == now.month && t.day == now.day)
        ? 'heute'
        : (t.year == tomorrow.year && t.month == tomorrow.month && t.day == tomorrow.day)
            ? 'morgen'
            : wdDm(t);
    return '$day ${hhmm(t)}';
  }

  Future<void> _save(AppState app, int h, int m, Set<int> days, Set<int> on, int win) async {
    setState(() {
      _busy = true;
      _err = null;
      _info = null;
    });
    try {
      final onBand = await applyAlarm(app, h, m, days, win);
      if (!mounted) return;
      setState(() {
        _h = null;
        _m = null;
        _days = null;
        _win = null;
        _open = false; // Paket 24: folds again once saved
        if (!onBand) {
          _info = app.isConnected
              ? 'Gespeichert – Band hat noch nicht geantwortet'
              : 'Gespeichert – geht ans Band, sobald es verbunden ist';
        }
      });
    } catch (_) {
      if (mounted) setState(() => _err = 'Konnte den Wecker nicht speichern');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear(AppState app) async {
    if (!app.isConnected) {
      setState(() => _err = 'Band nicht verbunden – zum Ausschalten muss es erreichbar sein');
      return;
    }
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      await app.clearAlarm(); // cancel-all: clears the band and the schedule
      if (mounted) setState(() => _days = null);
    } catch (_) {
      if (mounted) setState(() => _err = 'Band nicht erreicht – Wecker ist noch aktiv');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

/// One time digit pair with up/down arrows (tap = [step], hold = repeat)
/// and vertical drag (1 per notch) — wraps around at [max].
class _TimeUnit extends StatefulWidget {
  final int value, max, step;
  final ValueChanged<int> onChanged;
  const _TimeUnit(
      {required this.value, required this.max, required this.step, required this.onChanged});
  @override
  State<_TimeUnit> createState() => _TimeUnitState();
}

class _TimeUnitState extends State<_TimeUnit> {
  Timer? _rep;
  double _drag = 0;
  late int _v = widget.value;

  @override
  void didUpdateWidget(_TimeUnit old) {
    super.didUpdateWidget(old);
    _v = widget.value;
  }

  @override
  void dispose() {
    _rep?.cancel();
    super.dispose();
  }

  void _by(int d) {
    _v = ((_v + d) % widget.max + widget.max) % widget.max;
    Buzz.pick();
    widget.onChanged(_v);
  }

  /// Arrow step: snaps to the step grid first (07:03 + 5 → 07:05).
  void _arrow(int dir) {
    final s = widget.step;
    final r = _v % s;
    _by(dir > 0 ? s - r : (r == 0 ? -s : -r));
  }

  Widget _btn(IconData icon, int dir) => GestureDetector(
        onTap: () => _arrow(dir),
        onLongPressStart: (_) =>
            _rep = Timer.periodic(const Duration(milliseconds: 110), (_) => _arrow(dir)),
        onLongPressEnd: (_) => _rep?.cancel(),
        child: SizedBox(
            width: 96, height: 34, child: Icon(icon, size: 26, color: O.ink3)),
      );

  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, children: [
        _btn(Icons.keyboard_arrow_up_rounded, 1),
        GestureDetector(
          onVerticalDragUpdate: (d) {
            _drag += d.delta.dy;
            while (_drag <= -14) {
              _drag += 14;
              _by(1);
            }
            while (_drag >= 14) {
              _drag -= 14;
              _by(-1);
            }
          },
          onVerticalDragEnd: (_) => _drag = 0,
          child: SizedBox(
            width: 96,
            child: Text(pad2(_v),
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 56, letterSpacing: -1.1,
                    fontWeight: FontWeight.w200,
                    height: 1.1,
                    color: O.ink,
                    fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback)),
          ),
        ),
        _btn(Icons.keyboard_arrow_down_rounded, -1),
      ]);
}

// ── Wind-down ────────────────────────────────────────────────────────────────

class _WindDown extends StatefulWidget {
  final OpggDay day;
  const _WindDown({required this.day});
  @override
  State<_WindDown> createState() => _WindDownState();
}

/// Wind-down (mockup): phase with countdown to wind-down start / bedtime,
/// a four-step routine (ticked per evening, not tracked), and a 4-minute
/// breathing exercise with the band's live pulse.
class _WindDownState extends State<_WindDown> {
  Timer? _tick;
  int? _breath; // epoch ms the breathing started
  AppState? _app;

  static String _dayKey() {
    // An evening's routine belongs to the night: before 6 am still counts as yesterday.
    final n = DateTime.now().subtract(const Duration(hours: 6));
    return 'opgg_wd_${n.year}${pad2(n.month)}${pad2(n.day)}';
  }

  bool get _open => _breath != null || Prefs.getString(_kWdOpen, '') == _dayKey();

  Set<String> get _done => Prefs.getString(_dayKey(), '').split(',').where((e) => e.isNotEmpty).toSet();

  void _toggle(String id) {
    final d = _done;
    d.contains(id) ? d.remove(id) : d.add(id);
    Prefs.setString(_dayKey(), d.join(','));
    Buzz.done(); // Paket 29d: abhaken
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _app = context.read<AppState>();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    if (_breath != null) _app?.releaseLiveHrView();
    super.dispose();
  }

  String _clock(Duration d) {
    final s = d.inSeconds.clamp(0, 359999);
    return '${pad2(s ~/ 3600)}:${pad2(s % 3600 ~/ 60)}:${pad2(s % 60)}';
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final now = DateTime.now();
    final wake = nextAlarm(app);
    final need = bedNeed(widget.day);
    final bed = wake?.subtract(Duration(minutes: need.round()));
    final start = bed?.subtract(const Duration(minutes: 45));

    final String phase, clock, sub;
    final Color dot;
    if (bed == null || start == null) {
      phase = 'Kein Wecker';
      clock = '--:--:--';
      sub = 'Stell einen Wecker, dann rechnet Phylax Wind-down und Bettzeit aus.';
      dot = O.grey;
    } else if (now.isBefore(start)) {
      phase = 'Bereit';
      clock = _clock(start.difference(now));
      sub = 'Wind-down ab ${hhmm(start)} · Bett um ${hhmm(bed)}';
      dot = O.grey;
    } else if (now.isBefore(bed)) {
      phase = 'Läuft';
      clock = _clock(bed.difference(now));
      sub = 'Noch bis zum Bett um ${hhmm(bed)}';
      dot = O.green;
    } else {
      phase = 'Schlafenszeit';
      clock = '00:00:00';
      sub = 'Ab ins Bett – der Wecker steht';
      dot = O.orange;
    }

    final calm = Energy.of(widget.day).calm;
    final bEl = _breath == null ? 0 : now.millisecondsSinceEpoch - _breath!;
    final bDone = bEl >= 240000;
    final inhale = (bEl ~/ 4000) % 2 == 0;
    final hr = app.isConnected ? app.liveHr : null;
    final done = _done;
    final routine = [
      ('lap', 'Laptop runterfahren',
          'Shutdown Timer${bed == null ? '' : ' · ${hhmm(bed.subtract(const Duration(minutes: 30)))}'}'),
      ('plan', 'Morgen planen', 'Aufgaben in Notion nach Energie sortieren'),
      ('phone', 'Handy weglegen', bed == null ? 'vor dem Schlafen' : 'ab ${hhmm(bed.subtract(const Duration(minutes: 15)))}'),
      ('br', 'Atmen', '4 min · Puls vom Band'),
    ];

    // Paket 24: folded like the training on Fitness until started.
    final folded = Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: wellDeco(),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Dot(dot),
          const SizedBox(width: 7),
          Text(phase, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: O.ink2)),
          const Spacer(),
          Text('Ruhe ${calm == null ? '—' : calm.round()}', style: O.small),
        ]),
        const SizedBox(height: 6),
        Text(sub, style: O.small),
        const SizedBox(height: 12),
        OButton('Wind-down starten', height: 50, onTap: () {
          Buzz.done();
          openWindDown();
          setState(() {});
        }),
      ]),
    );

    return AnimatedSize(
      duration: reducedMotion(context) ? Duration.zero : const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: !_open
          ? folded
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
        decoration: wellDeco(),
        child: Column(children: [
          Row(children: [
            Dot(dot),
            const SizedBox(width: 7),
            Text(phase, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: O.ink2)),
            const Spacer(),
            Text('Ruhe ${calm == null ? '—' : calm.round()}', style: O.small),
          ]),
          const SizedBox(height: 14),
          if (_breath == null) ...[
            Text(clock,
                style: TextStyle(
                    fontSize: 56, letterSpacing: -1.1,
                    fontWeight: FontWeight.w200,
                    height: 1,
                    fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback,
                    color: phase == 'Schlafenszeit' ? O.dim : O.ink)),
            const SizedBox(height: 8),
            Text(sub, style: O.small, textAlign: TextAlign.center),
          ] else ...[
            SizedBox(
              height: 130,
              child: Center(
                child: AnimatedScale(
                  scale: bDone ? .55 : (inhale ? 1 : .55),
                  duration: const Duration(milliseconds: 3800),
                  curve: Curves.easeInOut,
                  child: Container(
                    width: 104,
                    height: 104,
                    // Paket 14: breathing circle in the tab colour, not white.
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(center: const Alignment(0, -.3), colors: [
                        O.tone(TabAccent.of(context)),
                        Color.lerp(O.tone(TabAccent.of(context)), O.black, .35)!,
                      ]),
                      boxShadow: [
                        BoxShadow(color: O.tone(TabAccent.of(context)).withValues(alpha: .3), blurRadius: 40)
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Text(
                '${bDone ? 'Fertig' : inhale ? 'Einatmen' : 'Ausatmen'} · noch '
                '${(240 - bEl ~/ 1000).clamp(0, 240) ~/ 60}:${pad2((240 - bEl ~/ 1000).clamp(0, 240) % 60)}'
                '${hr == null ? '' : ' · Puls $hr'}',
                style: TextStyle(fontSize: 13, color: O.ink2)),
          ],
        ]),
      ),
      const SizedBox(height: 10),
      OButton(
        _breath == null ? 'Atemübung starten' : (bDone ? 'Fertig – abhaken' : 'Atmen beenden'),
        height: 58,
        primary: _breath == null || bDone,
        onTap: () {
          setState(() {
            if (_breath == null) {
              _breath = now.millisecondsSinceEpoch;
              _app?.retainLiveHrView();
            } else {
              if (bDone && !_done.contains('br')) _toggle('br');
              _breath = null;
              _app?.releaseLiveHrView();
            }
          });
        },
      ),
      const SizedBox(height: 18),
      SectionHead('Routine', hint: '${done.length.clamp(0, 4)}/4'),
      const SizedBox(height: 10),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        decoration: tileDeco(),
        child: Column(children: [
          for (var i = 0; i < routine.length; i++)
            Press(
              onTap: () => _toggle(routine[i].$1),
              child: Container(
                constraints: const BoxConstraints(minHeight: 52),
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration:
                    i == 0 ? null : BoxDecoration(border: Border(top: BorderSide(color: O.line))),
                child: Row(children: [
                  Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(
                      color: done.contains(routine[i].$1) ? O.tone(TabAccent.of(context)) : null, // Paket 14
                      border: done.contains(routine[i].$1) ? null : Border.all(color: O.ink3, width: 1.5),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: done.contains(routine[i].$1)
                        ? Icon(Icons.check, size: 14, color: O.ink)
                        : null,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(routine[i].$2,
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w500,
                              color: done.contains(routine[i].$1) ? O.muted : O.ink,
                              decoration: done.contains(routine[i].$1) ? TextDecoration.lineThrough : null)),
                      const SizedBox(height: 2),
                      Text(routine[i].$3, style: O.small),
                    ]),
                  ),
                ]),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 10),
      Text('Wird nicht getrackt – nur für dich, jeden Abend neu.', style: O.small),
      const SizedBox(height: 14),
      OButton('Wind-down beenden', primary: false, height: 48, onTap: () {
        Prefs.setString(_kWdOpen, '');
        if (_breath != null) {
          _breath = null;
          _app?.releaseLiveHrView();
        }
        setState(() {});
      }),
    ]),
    );
  }
}

/// Paket 24: the evening (day key) the wind-down was started on; it stays
/// open that evening, also after leaving the tab.
const _kWdOpen = 'opgg_wd_open';
void openWindDown() => Prefs.setString(_kWdOpen, _WindDownState._dayKey());

// ── Woche / Monat ─────────────────────────────────────────────────────────────

double _h(double m) => m / 60;
const _sleepSpec = TrendSpec('sleep', 'Schlafdauer', 'h', dec: 1, map: _h, goal: 8, goalLabel: '8 h');
const _deepSpec = TrendSpec('deep', 'Tiefschlaf', 'h', dec: 1, map: _h);
const _hrvSpec = TrendSpec('hrv', 'HRV nachts', 'ms');
const _rhrSpec = TrendSpec('resting_hr', 'Ruhepuls nachts', 'bpm');

class SleepPeriod extends StatelessWidget {
  final OpggDay day;
  final int n;
  const SleepPeriod({super.key, required this.day, required this.n});
  @override
  Widget build(BuildContext context) {
    final days = lastDays(periodDataDays(n));
    final sl = valuesFor(day, _sleepSpec, days); // hours
    final avg = avgOf(sl);
    final goalH = needOrGoal(day) / 60;
    // Paket 28 (F29): Schlafschuld is OpenStrap's own figure (current debt
    // against the learned need), no longer Delta's sum against tonight's
    // recommendation, which counted the debt twice.
    final debt = day.debtMin;
    return ListView(
      padding: pagePad(context),
      children: [
        PeriodHead(n,
            hint: '${wdDm(days.first)} – ${wdDm(days.last)}'),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
              child: SumTile('Ø Schlaf', avg == null ? '—' : de(avg, 1), 'h pro Nacht',
                  bar: avg == null ? null : avg / goalH, height: 118)),
          const SizedBox(width: 8),
          Expanded(
              child: SumTile('Schlafschuld', debt == null ? '—' : hMin(debt.round()),
                  debt == null ? 'OpenStrap lernt noch' : 'jetzt · laut OpenStrap',
                  height: 118)),
        ]),
        const SizedBox(height: 12),
        TrendCard(spec: _sleepSpec, days: days, values: sl),
        const SizedBox(height: 12),
        TrendCard(spec: _deepSpec, days: days, values: valuesFor(day, _deepSpec, days)),
        const SizedBox(height: 12),
        TrendCard(spec: _hrvSpec, days: days, values: valuesFor(day, _hrvSpec, days)),
        const SizedBox(height: 12),
        TrendCard(spec: _rhrSpec, days: days, values: valuesFor(day, _rhrSpec, days)),
      ],
    );
  }
}

/// Smart window of the weekday the armed alarm falls on (the band's alarm is
/// the window end). [fallback] when that weekday has no entry.
int armedWin(List<AlarmScheduleEntry> sched, DateTime armedAt, int fallback) =>
    sched.where((e) => e.weekday == armedAt.weekday - 1).firstOrNull?.smartWindowMinutes ?? fallback;
