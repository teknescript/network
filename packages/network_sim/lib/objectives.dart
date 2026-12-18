import 'entities.dart';
import 'simulation_state.dart';

/// A goal a level sets, checked against the live board. Pure reads of
/// [SimulationState], so a level can be proven winnable in a headless test.
///
/// A level's primary goal ends the run as won the tick it is met; a bonus goal
/// is only judged once the run is over.
sealed class Objective {
  const Objective();

  bool isMet(SimulationState s);

  /// How far along the run is, for a goal that counts up; null otherwise.
  ({int done, int of})? progress(SimulationState s) => null;

  /// The waves the goal lasts, or null for a goal with no length. When they
  /// end the run is decided: won if the goal holds, lost if not (v20).
  int? get waves => null;
}

/// Answer [count] requests.
class Served extends Objective {
  const Served(this.count);

  final int count;

  @override
  bool isMet(SimulationState s) => s.score >= count;

  @override
  ({int done, int of}) progress(SimulationState s) =>
      (done: s.score.clamp(0, count), of: count);
}

/// Get through [count] whole waves.
class SurviveWaves extends Objective {
  const SurviveWaves(this.count);

  final int count;

  @override
  bool isMet(SimulationState s) => s.wave > count;

  @override
  int get waves => count;

  @override
  ({int done, int of}) progress(SimulationState s) =>
      (done: (s.wave - 1).clamp(0, count), of: count);
}

/// Never let a node crash.
class NoCrashes extends Objective {
  const NoCrashes();

  @override
  bool isMet(SimulationState s) => s.crashLog.isEmpty;
}

/// Run on at most [count] nodes the player can place. Gateways are not the
/// player's to place, so they do not count.
class MaxNodes extends Objective {
  const MaxNodes(this.count);

  final int count;

  @override
  bool isMet(SimulationState s) =>
      s.nodes.values.where((n) => n.type != NodeType.gateway).length <= count;
}

/// Finish with at least [credits] credits: the board paid for itself.
class UnderBudget extends Objective {
  const UnderBudget([this.credits = 0]);

  final int credits;

  @override
  bool isMet(SimulationState s) => s.credits >= credits;
}

/// Recent answers come back within [seconds] at the 95th percentile.
class P95Under extends Objective {
  const P95Under(this.seconds);

  final double seconds;

  @override
  bool isMet(SimulationState s) => s.latencies.isNotEmpty && s.p95 <= seconds;
}

/// Lived through at least one incident.
class SurvivedIncident extends Objective {
  const SurvivedIncident();

  @override
  bool isMet(SimulationState s) => s.hadIncident;
}

/// Every one of [all].
class AllOf extends Objective {
  const AllOf(this.all);

  final List<Objective> all;

  @override
  bool isMet(SimulationState s) => all.every((o) => o.isMet(s));

  @override
  ({int done, int of})? progress(SimulationState s) =>
      all.map((o) => o.progress(s)).nonNulls.firstOrNull;

  @override
  int? get waves => all.map((o) => o.waves).nonNulls.firstOrNull;
}

/// Reads a goal from a level file: `{"served": 20}`, `{"waves": 5}`,
/// `{"noCrashes": true}`, `{"maxNodes": 4}`, `{"budget": 0}`,
/// `{"p95": 4.0}`, `{"incident": true}` or `{"all": [...]}`.
Objective objectiveFromJson(Object? json) => switch (json) {
  {'served': final num n} => Served(n.toInt()),
  {'waves': final num n} => SurviveWaves(n.toInt()),
  {'noCrashes': true} => const NoCrashes(),
  {'maxNodes': final num n} => MaxNodes(n.toInt()),
  {'budget': final num n} => UnderBudget(n.toInt()),
  {'p95': final num n} => P95Under(n.toDouble()),
  {'incident': true} => const SurvivedIncident(),
  {'all': final List<Object?> all} => AllOf([
    for (final o in all) objectiveFromJson(o),
  ]),
  _ => throw FormatException('unknown goal: $json'),
};
