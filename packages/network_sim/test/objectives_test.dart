import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/objectives.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_state.dart';

import 'board.dart';

/// Levels rest on two things: a run with a goal can be won, and a run without
/// one (endless) never is.
void main() {
  GameSimulation wired({Objective? goal, SimulationConfig? config}) {
    final sim = GameSimulation.seeded(
      7,
      goal: goal,
      config: config ?? const SimulationConfig(),
    );
    startingBoard().forEach(sim.submit);
    return sim;
  }

  test('a run with a goal ends as won the tick the goal is met', () {
    final sim = wired(goal: const Served(5));
    while (!sim.isOver && sim.state.tick < 60 * 60) {
      sim.stepExact(1);
    }
    expect(sim.state.status, GameStatus.won);
    expect(sim.state.score, 5, reason: 'stops on the tick it is met');
  });

  test('a won run takes no more steps', () {
    final sim = wired(goal: const Served(1));
    while (!sim.isOver) {
      sim.stepExact(1);
    }
    final tick = sim.state.tick;
    sim.stepExact(30);
    expect(sim.state.tick, tick);
  });

  // Owner 2026-10-18 (D7): a level whose goal pairs its waves with a live
  // condition (answers within 7 s, in credit, at most N boxes) ran on past
  // its last wave when the condition did not hold that tick, until the
  // player failed or ended it. The waves are the level's length: when the
  // last one ends the run is decided.
  group('a wave goal decides the run when its waves end', () {
    GameSimulation playOut(Objective goal) {
      final sim = wired(
        goal: goal,
        config: const SimulationConfig(waveDuration: 5),
      );
      while (!sim.isOver && sim.state.tick < 60 * 60) {
        sim.stepExact(1);
      }
      return sim;
    }

    test('won the tick the last wave ends when the rest holds', () {
      final sim = playOut(const AllOf([SurviveWaves(2), P95Under(60)]));
      expect(sim.state.status, GameStatus.won);
      expect(sim.state.wave, 3);
      expect(sim.state.tick, 2 * 5 * 60);
    });

    test('lost the tick the last wave ends when the rest does not', () {
      final sim = playOut(const AllOf([SurviveWaves(2), P95Under(0.001)]));
      expect(sim.state.status, GameStatus.gameOver);
      expect(sim.state.goalMissed, isTrue);
      expect(sim.state.wave, 3, reason: 'never runs into a wave past the goal');
      expect(sim.state.tick, 2 * 5 * 60);
    });

    test('a decided run takes no more steps, and a second chance cannot '
        'reopen a missed goal', () {
      final sim = playOut(const AllOf([SurviveWaves(2), MaxNodes(0)]));
      final tick = sim.state.tick;
      sim.submit(SecondChance(tick));
      sim.stepExact(120);
      expect(sim.state.status, GameStatus.gameOver);
      expect(sim.state.tick, tick);
    });

    test('the wave that would follow the goal is not billed', () {
      final sim = wired(
        goal: const AllOf([SurviveWaves(1), UnderBudget()]),
        config: const SimulationConfig(waveDuration: 5),
      );
      expect(sim.state.upkeep, greaterThan(0));
      var before = sim.state.credits;
      while (!sim.isOver) {
        before = sim.state.credits;
        sim.stepExact(1);
      }
      expect(sim.state.status, GameStatus.won);
      expect(sim.state.credits, greaterThanOrEqualTo(before));
    });
  });

  test('an endless run is never won', () {
    final sim = wired();
    sim.stepExact(60 * 30);
    expect(sim.state.status, isNot(GameStatus.won));
  });

  test('a level can override the rules', () {
    final sim = wired(
      config: const SimulationConfig(waveDuration: 5, startingCredits: 200),
    );
    expect(sim.state.credits, 200);
    sim.stepExact(60 * 6);
    expect(sim.state.wave, greaterThan(1));
  });

  group('objectives', () {
    test('SurviveWaves counts finished waves', () {
      final s = board([('gw', NodeType.gateway)]);
      expect(const SurviveWaves(2).isMet(s), isFalse);
      s.wave = 3;
      expect(const SurviveWaves(2).isMet(s), isTrue);
    });

    test('MaxNodes ignores gateways', () {
      final s = board([
        ('gw', NodeType.gateway),
        ('api', NodeType.service),
        ('db', NodeType.database),
      ]);
      expect(const MaxNodes(2).isMet(s), isTrue);
      expect(const MaxNodes(1).isMet(s), isFalse);
    });

    test('NoCrashes and AllOf', () {
      final s = board([('gw', NodeType.gateway)]);
      expect(const AllOf([NoCrashes(), MaxNodes(0)]).isMet(s), isTrue);
      s.crashLog.add(const CrashEvent(nodeId: 'gw', atTime: 1, loadAtCrash: 1));
      expect(const AllOf([NoCrashes(), MaxNodes(0)]).isMet(s), isFalse);
    });

    test('P95Under needs answers and reads the 95th percentile', () {
      final s = board([('gw', NodeType.gateway)]);
      expect(const P95Under(3).isMet(s), isFalse, reason: 'nothing answered');
      s.latencies.addAll([1, 1, 1, 1, 1, 1, 1, 1, 1, 9]);
      expect(s.p95, 9);
      expect(const P95Under(3).isMet(s), isFalse);
      s.latencies.removeLast();
      expect(const P95Under(3).isMet(s), isTrue);
    });

    test('objectiveFromJson reads every shape', () {
      expect(objectiveFromJson({'p95': 4}), isA<P95Under>());
      expect(objectiveFromJson({'incident': true}), isA<SurvivedIncident>());
      expect(objectiveFromJson({'budget': 0}), isA<UnderBudget>());
    });
  });
}
