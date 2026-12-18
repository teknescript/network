import 'package:test/test.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/objectives.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_state.dart';

/// The v21 ring rules: budgetX = max(30000, (10000 - slaBp) * counted) +
/// extraGrace; the run fails when failed * 10000 > budgetX.
void main() {
  const dur = 20.0;

  /// A run in wave 2 with [counted] requests counted, [failed] of them failed.
  SimulationState run({
    int slaBp = 9500,
    int counted = 0,
    int failed = 0,
    Objective? goal,
  }) {
    final s = SimulationState(
      seed: 1,
      goal: goal,
      config: SimulationConfig(slaBp: slaBp, waveDuration: dur),
    );
    s.elapsedTime = dur;
    s.wave = 2;
    s.score = counted - failed;
    if (failed > 0) s.fail(FailureReason.noRoute, failed);
    return s;
  }

  GameSimulation step(SimulationState s) =>
      GameSimulation(state: s)..stepExact(1);

  test('handoff: 95% on 400 counted, ring 40% at 12, spent past 20', () {
    var s = run(counted: 400, failed: 12);
    expect(s.errorBudgetBp, 4000);
    expect(s.budgetSpent, isFalse);
    s = run(counted: 400, failed: 20);
    expect(s.errorBudgetBp, 0);
    expect(s.budgetSpent, isFalse);
    step(s);
    expect(s.isRunning, isTrue);
    s = run(counted: 400, failed: 21);
    expect(s.budgetSpent, isTrue);
    step(s);
    expect(s.status, GameStatus.gameOver);
  });

  test('floor: three failures survive on a short run, the fourth ends it', () {
    expect(run(failed: 1).errorBudgetBp, 6667);
    expect(run(failed: 2).errorBudgetBp, 3334);
    final s = run(failed: 3);
    expect(s.errorBudgetBp, 0);
    step(s);
    expect(s.isRunning, isTrue);
    s.fail(FailureReason.noRoute);
    step(s);
    expect(s.status, GameStatus.gameOver);
  });

  test('floor does not hide a real budget: 50 of 1000 ok, 51 fails', () {
    expect(run(counted: 1000, failed: 50).budgetSpent, isFalse);
    expect(run(counted: 1000, failed: 51).budgetSpent, isTrue);
  });

  test('wave 1 is free: failures there are not counted', () {
    final s = SimulationState(
      seed: 1,
      config: const SimulationConfig(waveDuration: dur),
    );
    s.elapsedTime = dur - 0.001;
    s.fail(FailureReason.noRoute, 50);
    expect(s.wave, 1);
    expect(s.budgetSpent, isFalse);
    expect(s.errorBudgetBp, 10000);
    step(s);
    expect(s.wave, 2);
    expect(s.isRunning, isTrue);
    expect(s.errorBudgetBp, 10000);
    s.fail(FailureReason.noRoute, 4);
    step(s);
    expect(s.status, GameStatus.gameOver);
  });

  test('a goal with waves is won only when its last wave ends', () {
    final s = run(goal: const SurviveWaves(2));
    final sim = GameSimulation(state: s);
    sim.stepExact(1);
    expect(s.isRunning, isTrue);
    while (s.isRunning) {
      sim.stepExact(1);
      if (s.tick > 5000) break;
    }
    expect(s.status, GameStatus.won);
    expect(s.wave, 3);
  });

  test('a budget failure on the last wave tick is a loss, not a win', () {
    final s = run(goal: const SurviveWaves(2));
    s.elapsedTime = 2 * dur - 0.001;
    s.fail(FailureReason.noRoute, 4);
    step(s);
    expect(s.wave, 3);
    expect(s.status, GameStatus.gameOver);
    expect(s.goalMissed, isFalse);
  });

  group('second chance', () {
    test('21 of 20: +40% of the budget, once, not ranked', () {
      final s = run(counted: 400, failed: 21);
      final sim = step(s);
      expect(s.status, GameStatus.gameOver);
      sim.submit(SecondChance(s.tick));
      expect(s.isRunning, isTrue);
      expect(s.extraGrace, 80000);
      expect(s.firstLifePoints, isNotNull);
      s.fail(FailureReason.noRoute, 7);
      sim.stepExact(1);
      expect(s.droppedPackets, 28);
      expect(s.isRunning, isTrue);
      s.fail(FailureReason.noRoute);
      sim.stepExact(1);
      expect(s.status, GameStatus.gameOver);
      sim.submit(SecondChance(s.tick));
      expect(s.status, GameStatus.gameOver, reason: 'once per run');
      expect(s.extraGrace, 80000);
    });

    test('no-op after EndRun and after a missed goal', () {
      final s = run(counted: 400, failed: 5);
      final sim = GameSimulation(state: s);
      sim.submit(EndRun(s.tick));
      expect(s.status, GameStatus.gameOver);
      sim.submit(SecondChance(s.tick));
      expect(s.status, GameStatus.gameOver);
      final m = run(goal: const SurviveWaves(2));
      m.status = GameStatus.gameOver;
      m.goalMissed = true;
      GameSimulation(state: m).submit(SecondChance(0));
      expect(m.status, GameStatus.gameOver);
    });

    test('a replay reproduces it', () {
      final sim = GameSimulation.seeded(3);
      startingBoard().forEach(sim.submit);
      while (!sim.isOver) {
        sim.stepExact(60);
      }
      final s = sim.state;
      sim.submit(SecondChance(s.tick));
      sim.stepExact(600);
      final again = GameSimulation.replay(3, sim.commandLog, untilTick: s.tick);
      expect(again.state.points, s.points);
      expect(again.state.extraGrace, s.extraGrace);
      expect(again.state.rankedPoints, s.rankedPoints);
    });
  });

  test('easing is ignored: easeBp 8000 plays the same as 10000', () {
    (int, int, int) play(int ease) {
      final sim = GameSimulation(
        state: SimulationState(seed: 5, config: SimulationConfig(easeBp: ease)),
      );
      startingBoard().forEach(sim.submit);
      sim.stepExact(2000);
      return (sim.state.score, sim.state.droppedPackets, sim.state.tick);
    }

    expect(play(8000), play(10000));
  });

  test('config: slaBp defaults to 97%, slo key still read', () {
    expect(const SimulationConfig().slaBp, 9700);
    expect(SimulationConfig.fromJson({'slaBp': 9990}).slaBp, 9990);
    expect(SimulationConfig.fromJson({'slo': 0.97}).slaBp, 9700);
    expect(SimulationConfig.fromJson({'errorGrace': 25}).errorGrace, 25);
  });
}
