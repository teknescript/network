import 'dart:convert';

import 'objectives.dart';
import 'simulation_config.dart';
import 'twists.dart';

export 'twists.dart' show twists;

/// Today's challenge. The same for every player on the same UTC day: the date
/// picks the traffic, the twist and the goal.
class DailyChallenge {
  const DailyChallenge({
    required this.date,
    required this.twist,
    this.about = '',
    required this.config,
    required this.goal,
    this.board = 'daily',
  });

  /// yyyymmdd, UTC; for a weekly, yyyyww (the ISO week).
  final int date;

  /// Which board the score ranks on: `daily` or `weekly`.
  final String board;

  bool get isWeekly => board == 'weekly';

  /// What makes today different, in a few words ("Spike day").
  final String twist;

  /// What the twist changes, in a sentence or two, for the player.
  final String about;
  final SimulationConfig config;

  /// What clears the day. Met, the run ends as won, like a level.
  final Objective goal;

  /// [goal] for the player: "Survive 5 waves".
  String get goalText => dailyGoalText(goal);

  int get seed => date * 10 + (isWeekly ? 7 : 0);
}

/// The week's challenge: one seed for the ISO week, a longer run, one
/// attempt a day. Every player on the same UTC week gets the same one.
abstract final class Weekly {
  /// This ISO week as yyyyww, UTC: 2026-W41 is 202641.
  static int thisWeek([DateTime? now]) {
    final d = (now ?? DateTime.now()).toUtc();
    // ISO: the week holding the Thursday.
    final thursday = DateTime.utc(
      d.year,
      d.month,
      d.day,
    ).add(Duration(days: 4 - (d.weekday == 0 ? 7 : d.weekday)));
    final jan1 = DateTime.utc(thursday.year, 1, 1);
    final week = ((thursday.difference(jan1).inDays) / 7).floor() + 1;
    return thursday.year * 100 + week;
  }

  /// Waves a weekly asks for: longer than any daily.
  static const goalWaves = 12;

  static DailyChallenge forWeek(int week) {
    var state = week * 7919;
    int next(int bound) {
      state = (state * 1103515245 + 12345) & 0x7fffffff;
      return (state >> 8) % bound;
    }

    final (twist, about, rule) = twists[1 + next(twists.length - 1)];
    return DailyChallenge(
      date: week,
      twist: twist,
      about: about,
      config: rule(Daily._base),
      goal: const SurviveWaves(goalWaves),
      board: 'weekly',
    );
  }
}

String dailyGoalText(Objective goal) => switch (goal) {
  SurviveWaves(:final count) => 'Survive $count waves',
  Served(:final count) => 'Answer $count requests',
  MaxNodes(:final count) => 'at most $count boxes',
  NoCrashes() => 'No crashes',
  UnderBudget(:final credits) => 'Finish with $credits credits',
  P95Under(:final seconds) => 'Answer within ${seconds.toStringAsFixed(0)} s',
  SurvivedIncident() => 'Survive an incident',
  AllOf(:final all) => all.map(dailyGoalText).join(' with '),
};

abstract final class Daily {
  /// Today as yyyymmdd in UTC, so every player shares the same day.
  static int today([DateTime? now]) {
    final d = (now ?? DateTime.now()).toUtc();
    return d.year * 10000 + d.month * 100 + d.day;
  }

  /// A daily is a short run (about four minutes): traffic keeps its early
  /// growth all the way, where Endless slows it from wave 8.
  static const _base = SimulationConfig(lateDecayFromWave: 99);

  /// Hand-made challenges for chosen dates, from Remote Config. They replace
  /// the generated one for that date.
  static Map<int, DailyChallenge> overrides = {};

  /// Reads `{"20261225": {"twist": "Holiday rush", "about": "...",
  /// "config": {}, "goal": {"waves": 5}}}`; `about`, `config` and `goal` are
  /// optional (the goal falls back to the generated one).
  /// An entry this build cannot read is left out; that date stays generated.
  static void addOverrides(String file) {
    final json = jsonDecode(file) as Map<String, Object?>;
    for (final MapEntry(key: day, value: entry) in json.entries) {
      final date = int.tryParse(day);
      if (date == null || entry is! Map) continue;
      try {
        overrides[date] = DailyChallenge(
          date: date,
          twist: entry['twist'] as String,
          about: entry['about'] as String? ?? '',
          config: SimulationConfig.fromJson(
            ((entry['config'] as Map?) ?? const {}).cast<String, Object?>(),
          ),
          goal: entry['goal'] == null
              ? _generated(date).goal
              : objectiveFromJson(entry['goal']),
        );
      } on Object {
        continue;
      }
    }
  }

  static DailyChallenge forDay(int date) => overrides[date] ?? _generated(date);

  static DailyChallenge _generated(int date) {
    // The twist and the goal, drawn from the date. Hand-rolled rather than
    // dart:math Random, whose sequence a Dart upgrade may change: phones on
    // different app versions must still agree on the day.
    var state = date;
    int next(int bound) {
      state = (state * 1103515245 + 12345) & 0x7fffffff;
      return (state >> 8) % bound;
    }

    // A calm day about one day in five, so the list does not always bite.
    final pick = next(5) == 0 ? 0 : 1 + next(twists.length - 1);
    final goal = switch (next(3)) {
      0 => SurviveWaves(6 + next(3)),
      1 => Served(300 + 50 * next(5)),
      _ => AllOf([SurviveWaves(4 + next(2)), const MaxNodes(4)]),
    };
    final (twist, about, rule) = twists[pick];
    return DailyChallenge(
      date: date,
      twist: twist,
      about: about,
      config: rule(_base),
      goal: goal,
    );
  }
}
