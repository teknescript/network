import 'entities.dart';
import 'seeded_random.dart';
import 'simulation_state.dart';

/// A small goal for one endless run. Three are dealt per run from the seed;
/// each one completed is a star.
class RunGoal {
  const RunGoal(this.id, this.text, this.isMet);

  final String id;

  /// Under 30 characters: shown on the pause card and the report.
  final String text;
  final bool Function(SimulationState s) isMet;
}

abstract final class RunGoals {
  static final all = <RunGoal>[
    RunGoal('serve300', 'Serve 300 requests', (s) => s.score >= 300),
    RunGoal('wave8', 'Reach wave 8', (s) => s.wave >= 8),
    RunGoal('combo3', 'Three clean waves in a row', (s) => s.bestCombo >= 3),
    RunGoal('boost3', 'Scale up 3 times', (s) => s.boosts >= 3),
    RunGoal(
      'db3',
      'Run 3 databases',
      (s) =>
          s.nodes.values.where((n) => n.type == NodeType.database).length >= 3,
    ),
    RunGoal(
      'upgrade2',
      'Install 2 upgrades',
      (s) => s.nodes.values.fold(0, (sum, n) => sum + n.upgrades.length) >= 2,
    ),
    RunGoal('incident', 'Survive an incident', (s) => s.hadIncident),
    RunGoal(
      'budget5',
      'Five waves in credit',
      (s) => s.wave >= 6 && s.credits >= 0 && s.brokeSinceWave == null,
    ),
    RunGoal(
      'replica',
      'A replica serving reads',
      (s) => s.nodes.values.any((n) => n.isReplica && n.lastServedAt != null),
    ),
    RunGoal(
      'balancer3',
      'A balancer for 3 doors',
      (s) => s.nodes.values.any(
        (lb) =>
            lb.type == NodeType.loadBalancer &&
            lb.connectionIds
                    .map((c) => s.nodes[s.connections[c]!.other(lb.id)])
                    .where((n) => n?.type == NodeType.gateway)
                    .length >=
                3,
      ),
    ),
    RunGoal(
      'cache',
      'A cache answering reads',
      (s) => s.nodes.values.any(
        (n) => n.type == NodeType.cache && n.lastServedAt != null,
      ),
    ),
    RunGoal(
      'fast',
      'p95 under 3 s at wave 5',
      (s) => s.wave >= 5 && s.p95 <= 3,
    ),
    RunGoal(
      'nocrash6',
      'No crash before wave 6',
      (s) =>
          s.wave >= 6 &&
          !s.crashLog.any((c) => c.atTime < 5 * s.config.waveDuration),
    ),
  ];

  /// Three objectives for [seed]. Drawn from their own generator, so dealing
  /// them never shifts the run's traffic.
  static List<RunGoal> dealFor(int seed) {
    final rng = SeededRandom(seed ^ 0x5bd1e995);
    final pool = [...all];
    return [
      for (var i = 0; i < 3; i++) pool.removeAt(rng.nextInt(pool.length)),
    ];
  }
}
