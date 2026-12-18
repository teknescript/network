import 'package:network_sim/objectives.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_state.dart';

const int maxHearts = 5;

/// Fifths of the error budget left (basis points), rounded up: one is lost
/// each time a fifth is spent and the last only when it is all gone. The
/// HUD shows the budget as a bar; this is what the sound and the second
/// star count.
int heartsFor(int budgetBp) =>
    ((budgetBp * maxHearts + 9999) ~/ 10000).clamp(0, maxHearts);

/// Fifths of the error budget the player must keep for the second star:
/// three, so more than 40% of it left.
const int heartsForSecondStar = 3;

/// One level as data: a starting board, the rules it changes, and what wins
/// it. Its words (title, brief, goal text, debrief) live in the app's
/// strings, keyed by [id].
class LevelData {
  const LevelData({
    required this.id,
    required this.chapter,
    required this.number,
    required this.config,
    required this.board,
    required this.goal,
    required this.bonus,
    this.seed = 1,
    this.lesson,
    this.targetBp,
  });

  /// Stable key for the save: never renumbered once shipped.
  final String id;
  final int chapter;

  /// Position across all chapters, from 1.
  final int number;

  /// Same traffic every attempt.
  final int seed;
  final SimulationConfig config;

  /// The board the level starts on, placed for free.
  final List<PlayerCommand> board;
  final Objective goal;

  /// The third star: judged once the level is won.
  final Objective bonus;

  /// A template's lesson by its key; the app maps it to teaching steps.
  final String? lesson;

  /// Error-budget target in basis points (0 to 10000 exclusive): the SLA the
  /// level's run is judged by. Null plays 9000 (see [runConfig]).
  final int? targetBp;

  /// The config a run of this level plays: [config] with the target as its
  /// SLA. Every level run is built from this, never from [config].
  SimulationConfig get runConfig => config.copyWith(slaBp: targetBp ?? 9000);

  static const _keys = {
    'id',
    'chapter',
    'number',
    'seed',
    'config',
    'board',
    'goal',
    'bonus',
    'lesson',
    'targetBp',
  };

  /// A key this build does not know refuses the level, as
  /// [SimulationConfig.fromJson] does.
  factory LevelData.fromJson(Map<String, Object?> json) {
    final unknown = json.keys.where((k) => !_keys.contains(k));
    if (unknown.isNotEmpty) {
      throw FormatException('unknown level keys: ${unknown.join(', ')}');
    }
    try {
      return LevelData(
        id: json['id'] as String,
        chapter: json['chapter'] as int,
        number: json['number'] as int,
        seed: json['seed'] as int? ?? 1,
        config: SimulationConfig.fromJson(
          (json['config'] as Map?)?.cast<String, Object?>() ?? const {},
        ),
        board: [
          for (final c in json['board'] as List)
            PlayerCommand.fromJson((c as Map).cast<String, Object?>()) ??
                (throw FormatException('unknown command: $c')),
        ],
        goal: objectiveFromJsonStrict(json['goal']),
        bonus: objectiveFromJsonStrict(json['bonus']),
        lesson: json['lesson'] as String?,
        targetBp: json['targetBp'] as int?,
      );
    } on TypeError catch (e) {
      throw FormatException('bad level: $e');
    }
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'chapter': chapter,
    'number': number,
    'seed': seed,
    if (config.toJson().isNotEmpty) 'config': config.toJson(),
    'board': [for (final c in board) c.toJson()],
    'goal': objectiveToJson(goal),
    'bonus': objectiveToJson(bonus),
    if (lesson != null) 'lesson': lesson,
    if (targetBp != null) 'targetBp': targetBp,
  };

  /// 0 if the level was not won. Otherwise one star for winning, a second for
  /// keeping over 40% of the error budget, and the third for also meeting
  /// the bonus.
  int starsFor(SimulationState s) {
    if (s.status != GameStatus.won) return 0;
    if (s.errorBudgetBp <= 4000) return 1;
    return bonus.isMet(s) ? 3 : 2;
  }
}

/// What is wrong with [l], one line each; empty when it is fit to ship.
List<String> validate(LevelData l) {
  final p = <String>[];
  if (l.id.isEmpty) p.add('id is empty');
  if (l.chapter < 1) p.add('chapter must be at least 1');
  if (l.number < 1) p.add('number must be at least 1');
  final bp = l.targetBp;
  if (bp != null && (bp <= 0 || bp >= 10000)) {
    p.add('targetBp must be between 1 and 9999');
  }
  // Only these end a run (the others are conditions on it): a goal without
  // one never wins or loses.
  bool ends(Objective o) => switch (o) {
    Served() || SurviveWaves() => true,
    AllOf(:final all) => all.any(ends),
    _ => false,
  };
  if (!ends(l.goal)) p.add('goal has no Served or SurviveWaves to end the run');
  for (final c in l.board) {
    switch (c) {
      case PlaceNode(:final id, :final free):
        if (id.isEmpty) p.add('board: a node has no id');
        if (!free) p.add('board: node $id is not free');
      case ConnectNodes(:final id, :final fromId, :final toId):
        if (id.isEmpty || fromId.isEmpty || toId.isEmpty) {
          p.add('board: link $id has an empty id');
        }
      default:
        p.add('board: ${c.runtimeType} is not a placement or a link');
    }
    if (c.tick != 0) p.add('board: ${c.runtimeType} is not at tick 0');
  }
  if (p.isEmpty) {
    // Every starting box must land on its own tile and every link on boxes.
    final s = SimulationState(seed: 1, config: l.runConfig);
    try {
      for (final c in l.board) {
        c.applyTo(s);
      }
      final placed = l.board.whereType<PlaceNode>().length;
      if (s.nodes.length != placed) p.add('board: a box lost its tile');
    } on Object catch (e) {
      p.add('board does not apply: $e');
    }
  }
  return p;
}

/// `{"served": 20}`, `{"waves": 5}`, `{"noCrashes": true}`, `{"maxNodes": 4}`,
/// `{"budget": 0}`, `{"p95": 4.0}`, `{"incident": true}`, `{"all": [...]}`.
Map<String, Object?> objectiveToJson(Objective o) => switch (o) {
  Served(:final count) => {'served': count},
  SurviveWaves(:final count) => {'waves': count},
  NoCrashes() => {'noCrashes': true},
  MaxNodes(:final count) => {'maxNodes': count},
  UnderBudget(:final credits) => {'budget': credits},
  P95Under(:final seconds) => {'p95': seconds},
  SurvivedIncident() => {'incident': true},
  AllOf(:final all) => {
    'all': [for (final x in all) objectiveToJson(x)],
  },
};

/// The inverse of [objectiveToJson]. Unlike [objectiveFromJson] it takes one
/// key and nothing else: an extra key or an unknown kind throws.
Objective objectiveFromJsonStrict(Object? json) {
  if (json is! Map || json.length != 1) {
    throw FormatException('bad goal: $json');
  }
  return switch (json.entries.single) {
    MapEntry(key: 'served', value: final int n) => Served(n),
    MapEntry(key: 'waves', value: final int n) => SurviveWaves(n),
    MapEntry(key: 'noCrashes', value: true) => const NoCrashes(),
    MapEntry(key: 'maxNodes', value: final int n) => MaxNodes(n),
    MapEntry(key: 'budget', value: final int n) => UnderBudget(n),
    MapEntry(key: 'p95', value: final num n) => P95Under(n.toDouble()),
    MapEntry(key: 'incident', value: true) => const SurvivedIncident(),
    MapEntry(key: 'all', value: final List<Object?> all) => AllOf([
      for (final o in all) objectiveFromJsonStrict(o),
    ]),
    _ => throw FormatException('bad goal: $json'),
  };
}
