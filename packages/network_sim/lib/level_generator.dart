import 'difficulty.dart';
import 'objectives.dart';
import 'player_command.dart';
import 'simulation_config.dart';
import 'templates.dart';
import 'twists.dart';
import 'upgrades.dart';

/// A level as data: its seed and the parameters D decided. The app adds the
/// words. Nothing here is hand-tuned; change [DifficultyCurve] and every
/// level moves with it.
class GeneratedLevel {
  const GeneratedLevel({
    required this.chapter,
    required this.level,
    required this.seed,
    required this.d,
    required this.config,
    required this.goalWaves,
    required this.doors,
    required this.maxNodesBonus,
    required this.template,
    this.twist,
    this.teaches,
  });

  final int chapter;

  /// 1-based inside the chapter.
  final int level;
  final int seed;

  /// Peak requests per second at the spike of the last required wave.
  final double d;
  final SimulationConfig config;
  final int goalWaves;

  /// Doors open by the last required wave.
  final int doors;

  /// Null when the bonus is "no crashes"; otherwise the node cap.
  final int? maxNodesBonus;

  /// The scenario this level plays.
  final LevelTemplate template;

  /// The twist's name and one-line note, on the late levels; null before.
  final (String, String)? twist;

  /// The template id this level introduces with a lesson, or null.
  final String? teaches;

  LevelBase get base => LevelBase(
    chapter: chapter,
    level: level,
    seed: seed,
    d: d,
    goalWaves: goalWaves,
    doors: doors,
    waveDuration: config.waveDuration,
  );

  Objective get goal => template.goal(base);
  String get goalText => template.goalText(base);

  String get brief => template.id == 'famousOutages'
      ? Templates.outageBrief(base)
      : template.briefFor(base).replaceAll('{p95}', '7');

  Objective get bonus =>
      maxNodesBonus == null ? const NoCrashes() : MaxNodes(maxNodesBonus!);

  List<PlayerCommand> board() => template.board();

  /// Taps a wave can demand: a card picked and placed and wired, a door
  /// linked, a box boosted.
  static const tapsPerWave = 10;

  /// Estimated taps per minute the level asks for.
  double get actionsPerMinute => tapsPerWave * 60 / config.waveDuration;

  /// Seconds between one new door and the next (infinite when doors never
  /// open).
  double get gatewayGap => doors > 1
      ? config.wavesPerNewGateway * config.waveDuration
      : double.infinity;

  Map<String, Object?> toJson() => {
    'chapter': chapter,
    'level': level,
    'seed': seed,
    'd': d,
    'template': template.id,
    if (twist != null) 'twist': twist!.$1,
    'goal': {'waves': goalWaves},
    'bonus': maxNodesBonus == null
        ? {'noCrashes': true}
        : {'maxNodes': maxNodesBonus},
    'config': {
      'baseSpawnInterval': config.baseSpawnInterval,
      'spawnIntervalDecay': config.spawnIntervalDecay,
      'waveDuration': config.waveDuration,
      'firstNewGatewayWave': config.firstNewGatewayWave,
      'wavesPerNewGateway': config.wavesPerNewGateway,
    },
  };
}

/// Levels from a seed and D. The spawn interval is solved so the peak load at
/// the last required wave is exactly D; everything else is chosen inside the
/// human-limit ceilings and clamped there.
abstract final class LevelGenerator {
  static const _decay = 0.9;
  static const _lateDecay = 0.96;
  static const _lateFrom = 8;

  /// Grace failures per request-second of D: a level sends about 0.3 D
  /// requests a second, so this is about 6% of its requests, on top of a
  /// floor of 40. The 99.5% SLA allows one failure in two hundred; the
  /// grace keeps the slack the old 95% target gave a long level.
  static const _graceShare = 0.018;

  static GeneratedLevel generate(
    DifficultyCurve curve,
    int chapter,
    int level,
  ) {
    final d = curve.d(chapter, level);
    final seed = chapter * 1000 + level;
    final template = ChapterPlan.forLevel(chapter, level);

    // Longer levels and more doors as D grows, under the ceilings.
    final goalWaves = (4 + d ~/ 6).clamp(4, 10);
    // At least two doors from chapter 2 on: a door the player has to link is
    // what makes doing nothing lose.
    final doors = (template.doors ?? (2 + d ~/ 12)).clamp(
      2,
      curve.maxStrugglingNodes,
    );

    // Taps per minute: the wave length is the only knob, so clamp it.
    final minWave = GeneratedLevel.tapsPerWave * 60 / curve.maxActionsPerMinute;
    final waveDuration = minWave > 20 ? minWave : 20.0;

    // Doors open from wave 2, spread so the last arrives by the goal wave,
    // never closer than the gateway-gap floor.
    final minPer = (curve.minGatewayGap / waveDuration).ceil();
    var per = doors > 1 ? ((goalWaves - 2) / (doors - 1)).ceil() : 99;
    if (doors > 1 && per < minPer) per = minPer;
    if (per < 1) per = 1;
    final firstDoorWave = doors > 1 ? 2 : 99;

    // Doors actually open by the goal wave under that cadence; a cadence
    // that would open one too many is slowed until it does not.
    int opened() => doors > 1 ? 1 + (goalWaves - firstDoorWave) ~/ per + 1 : 1;
    while (opened() > doors) {
      per++;
    }
    final openDoors = opened();

    // Per-door rate multiplier at the goal wave, relative to wave 1.
    final early = goalWaves < _lateFrom ? goalWaves : _lateFrom;
    var mult = 1.0;
    for (var i = 1; i < early; i++) {
      mult /= _decay;
    }
    for (var i = early; i < goalWaves; i++) {
      mult /= _lateDecay;
    }
    // D = openDoors * spike * mult / base  ->  base.
    var base = openDoors * template.spike * mult * 100 / (d * template.load);
    base = base.clamp(0.15, 4.0);

    final numbers = LevelBase(
      chapter: chapter,
      level: level,
      seed: seed,
      d: d,
      goalWaves: goalWaves,
      doors: openDoors,
      waveDuration: waveDuration,
    );
    var config = template.rules(
      SimulationConfig(
        baseSpawnInterval: base,
        spawnIntervalDecay: _decay,
        lateSpawnIntervalDecay: _lateDecay,
        lateDecayFromWave: _lateFrom,
        spikeMultiplier: template.spike,
        waveDuration: waveDuration,
        errorGrace: 40 + (d * goalWaves * waveDuration * _graceShare).floor(),
        firstNewGatewayWave: firstDoorWave,
        wavesPerNewGateway: per,
        upgradePool: Upgrades.poolFor(chapter),
        shop: ChapterPlan.shopFor(chapter),
      ),
      numbers,
    );
    if (chapter >= ChapterPlan.hazardsFrom) {
      config = config.copyWith(hazardsFromWave: 3, hazardEvery: 3);
    }
    // The late chapters hold the plateau: a twist on top of the template
    // is what tells one level from the next there.
    (String, String)? twist;
    if (chapter >= ChapterPlan.twistedFrom) {
      final pool = twists.where((t) => levelTwists.contains(t.$1)).toList();
      final (name, about, rule) = pool[seed % pool.length];
      config = rule(config);
      twist = (name, about);
    }
    assert(config.spikeLeadTime >= curve.minSpikeTelegraph);

    return GeneratedLevel(
      chapter: chapter,
      level: level,
      seed: seed,
      d: d,
      config: config,
      goalWaves: goalWaves,
      doors: openDoors,
      // Every third level asks for a lean board instead of a clean one.
      maxNodesBonus: level % 3 == 0 ? openDoors + 4 : null,
      template: template,
      twist: twist,
      teaches: ChapterPlan.teaches(chapter, level),
    );
  }

  static List<GeneratedLevel> all(DifficultyCurve curve) => [
    for (final (c, l) in curve.allLevels) generate(curve, c, l),
  ];
}
