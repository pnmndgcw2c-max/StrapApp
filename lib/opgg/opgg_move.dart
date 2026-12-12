// Paket 22 (Jonas, 06.12.): the top of Fitness "Heute".
//
// - `MoveCard`: steps of the day as a ring towards the Schrittziel (like the
//   Bilanz ring in Ernährung) and the kcal burned so far (OpenStrap's
//   estimate). "Ziel ›" sets the Schrittziel (Notion "Profil", and OpenStrap's
//   own step goal so its "Schrittziel erreicht" matches).
// - `WeekTrainings`: a small to-do list of the training routines this week.
//   Training routines are of kind "Training" (they never make tasks).

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/local_repository.dart' show kDefaultStepGoal;
import '../state/app_state.dart';
import 'opgg_charts.dart' show ChartTitle;
import 'opgg_data.dart';
import 'opgg_food.dart' show RingPainter, fmtThousands;
import 'opgg_routines.dart' show Routine, allRoutines, stateOf;
import 'opgg_style.dart';
import 'opgg_sync.dart';
import 'opgg_toast.dart';

/// Today's Schrittziel: Notion "Profil" first, then OpenStrap's profile.
int stepGoalOf(AppState app) =>
    NotionStore.instance.stepGoal?.round() ?? (app.user?['step_goal'] as num?)?.round() ?? kDefaultStepGoal;

int? _goalSent;

/// Paket 22: a Schrittziel changed in Notion also goes to OpenStrap's profile,
/// so its own "Schrittziel erreicht" uses the same number. Once per value.
void _syncGoalToBand(AppState app) {
  final n = NotionStore.instance.stepGoal?.round();
  final band = (app.user?['step_goal'] as num?)?.round();
  if (n == null || n == band || n == _goalSent) return;
  _goalSent = n;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    app.updateProfile({'step_goal': n}).catchError((_) => <String, dynamic>{});
  });
}

class MoveCard extends StatelessWidget {
  final OpggDay day;
  const MoveCard({super.key, required this.day});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    return ListenableBuilder(
      listenable: NotionStore.instance,
      builder: (context, _) {
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        final steps = day.today.steps.value ?? day.on('steps', today);
        final goal = stepGoalOf(app);
        _syncGoalToBand(app);
        final burned = day.today.caloriesTotal.value ?? day.on('calories_total', today);
        final active = day.today.calories.value;
        final accent = TabAccent.of(context);
        return Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          decoration: wellDeco(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const ChartTitle('Heute'),
                  const Spacer(),
                  Press(
                    onTap: () => openStepGoalSheet(context, goal),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        'Ziel ${fmtThousands(goal)} Schritte ›',
                        style: TextStyle(fontSize: 12, color: O.tone(accent)),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  SizedBox(
                    width: 112,
                    height: 112,
                    child: CustomPaint(
                      painter: RingPainter(
                        steps == null || goal <= 0 ? 0 : (steps / goal).clamp(0.0, 1.0),
                        O.tone(accent),
                      ),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              steps == null ? '—' : fmtThousands(steps),
                              style: TextStyle(
                                fontSize: 22, letterSpacing: -0.4,
                                fontWeight: FontWeight.w500,
                                color: O.ink,
                                fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback,
                              ),
                            ),
                            Text('Schritte', style: TextStyle(fontSize: 11, color: O.ink3)),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 18),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Noch bis zum Ziel', style: O.small),
                        _big(steps == null ? null : (goal - steps).clamp(0, goal), ''),
                        const SizedBox(height: 8),
                        Text('Verbrauch heute', style: O.small),
                        _big(burned, ' kcal'),
                        Text(
                          'Schätzung vom Band${active == null ? '' : ' · davon aktiv ${fmtThousands(active)}'}',
                          style: TextStyle(fontSize: 11, color: O.ink3),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _big(num? v, String unit) => Text(
    v == null ? '—' : '${fmtThousands(v)}$unit',
    style: TextStyle(fontSize: 20, letterSpacing: -0.3, fontWeight: FontWeight.w500, color: O.ink, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback),
  );
}

/// Paket 22: Schrittziel in steps of 500; goes to Notion "Profil" (10-s undo)
/// and to OpenStrap's profile.
Future<void> openStepGoalSheet(BuildContext context, int now) async {
  final accent = TabAccent.of(context), tab = TabAccent.tabOf(context);
  final app = context.read<AppState>();
  var v = now;
  final picked = await showModalBottomSheet<int>(
    context: context,
    backgroundColor: O.tile,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    builder: (c) => TabAccent(
      color: accent,
      tab: tab,
      child: StatefulBuilder(
        builder: (c, set) => SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Schrittziel pro Tag', style: O.body, textAlign: TextAlign.center),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _round(Icons.remove, v <= 1000 ? null : () => set(() => v -= 500)),
                    SizedBox(
                      width: 150,
                      child: Text(
                        fmtThousands(v),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 34, letterSpacing: -0.7,
                          fontWeight: FontWeight.w300,
                          color: O.ink,
                          fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback,
                        ),
                      ),
                    ),
                    _round(Icons.add, v >= 50000 ? null : () => set(() => v += 500)),
                  ],
                ),
                const SizedBox(height: 18),
                OButton('Übernehmen', height: 50, onTap: () => Navigator.of(c).pop(v)),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  if (picked == null || picked == now) return;
  final before = (app.user?['step_goal'] as num?)?.round();
  final undoNotion = NotionStore.instance.setStepGoal(picked);
  try {
    await app.updateProfile({'step_goal': picked});
  } catch (_) {}
  OToast.instance.show(
    'Schrittziel ${fmtThousands(picked)}',
    undo: () {
      undoNotion();
      if (before != null) app.updateProfile({'step_goal': before}).catchError((_) => <String, dynamic>{});
    },
  );
}

Widget _round(IconData i, VoidCallback? on) => Opacity(
  opacity: on == null ? 0.35 : 1,
  child: Press(
    shrink: true,
    onTap: on,
    child: Container(
      width: 46,
      height: 46,
      decoration: BoxDecoration(color: O.raised, shape: BoxShape.circle),
      child: Icon(i, size: 20, color: O.ink),
    ),
  ),
);

/// Paket 22: the training routines of this week as a small to-do list; open
/// ones first, done ones ticked. Tapping an open one picks its Einheit below.
class WeekTrainings extends StatelessWidget {
  final ValueChanged<String> onPick; // Einheit (Bezug) of the routine
  const WeekTrainings({super.key, required this.onPick});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: NotionStore.instance,
    builder: (context, _) {
      final rs = [
        for (final r in allRoutines())
          if (r.kind == 'Training' && r.active) r,
      ];
      final n = NotionStore.instance;
      final tpw = n.trainingsPerWeek?.round();
      final week = _thisWeek(n);
      if (rs.isEmpty && tpw == null) return const SizedBox.shrink();
      final rows = [for (final r in rs) (r: r, s: stateOf(r))]
        ..sort((a, b) {
          final da = a.s.got >= a.s.target, db = b.s.got >= b.s.target;
          return da == db ? a.r.name.compareTo(b.r.name) : (da ? 1 : -1);
        });
      final accent = TabAccent.of(context);
      return Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
        decoration: wellDeco(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const ChartTitle('Trainings diese Woche'),
                const Spacer(),
                Text(
                  tpw == null ? '$week' : '$week von $tpw',
                  style: TextStyle(fontSize: 12, color: O.ink2, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback),
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (rs.isEmpty)
              Padding(
                padding: EdgeInsets.symmetric(vertical: 6),
                child: Text('Noch keine Routine der Art „Training“. Anlegen im Tab Routinen.', style: O.small),
              ),
            for (final x in rows) _row(x.r, x.s.got, x.s.target, accent),
          ],
        ),
      );
    },
  );

  Widget _row(Routine r, int got, int target, Color accent) {
    final done = got >= target;
    return Press(
      onTap: done || r.ref == null ? null : () => onPick(r.ref!),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Icon(
              done ? Icons.check_circle_rounded : Icons.radio_button_unchecked,
              size: 20,
              color: done ? O.tone(accent) : O.ink3,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                r.name,
                overflow: TextOverflow.ellipsis,
                style: O.body.copyWith(color: done ? O.muted : O.ink),
              ),
            ),
            Text(
              '$got von $target',
              style: TextStyle(fontSize: 12, color: done ? O.muted : O.ink2, fontFeatures: O.tabular, fontFamily: O.rounded, fontFamilyFallback: O.roundedFallback),
            ),
          ],
        ),
      ),
    );
  }

  /// Trainings in Notion "Trainings" since Monday.
  static int _thisWeek(NotionStore n) {
    final now = DateTime.now();
    final mon = DateTime(now.year, now.month, now.day).subtract(Duration(days: now.weekday - 1));
    var c = 0;
    for (final x in n.mTrain.rows) {
      final at = x.start('Zeit');
      if (at != null && !at.isBefore(mon)) c++;
    }
    return c;
  }
}
