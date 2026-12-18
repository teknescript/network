import 'rules/capacity_rules.dart';
import 'rules/failure_rules.dart';
import 'rules/incident_rules.dart';
import 'rules/routing_rules.dart';
import 'rules/spawn_rules.dart';
import 'simulation_state.dart';

/// One simulation step. Order is load-bearing: traffic is created, moved, then
/// judged, and only then is failure decided on the resulting queues.
abstract final class GameRules {
  static SimulationState step(SimulationState s, double dt) {
    // Plan and the between-wave window stop the clock: nothing moves and
    // the tick stands still.
    if (!s.isRunning || s.planning || s.inLull) return s;
    SpawnRules.tick(s, dt);
    IncidentRules.tick(s, dt);
    RoutingRules.advance(s, dt);
    CapacityRules.evaluate(s, dt);
    FailureRules.evaluate(s, dt);
    for (final o in s.objectives) {
      if (!s.objectivesMet.contains(o.id) && o.isMet(s)) {
        s.objectivesMet.add(o.id);
      }
    }
    // Judged after failure, so a run that breaks on the tick it would have won
    // is a loss. A goal with waves is decided when they end (v20): a run
    // never plays on past them waiting for the rest of the goal.
    if (s.isRunning && s.goal != null) {
      final waveless = s.goal!.waves == null;
      if ((waveless || s.goalWavesDone) && s.goal!.isMet(s)) {
        s.status = GameStatus.won;
      } else if (s.goalWavesDone) {
        s.status = GameStatus.gameOver;
        s.goalMissed = true;
      }
    }
    s.tick++;
    s.revision++;
    return s;
  }
}
