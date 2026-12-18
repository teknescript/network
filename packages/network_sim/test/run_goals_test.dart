import 'package:test/test.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/objectives.dart';
import 'package:network_sim/run_goals.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_state.dart';

void main() {
  test('each run gets three different goals, the same for the same seed', () {
    final a = RunGoals.dealFor(7).map((o) => o.id).toList();
    expect(a.toSet(), hasLength(3));
    expect(RunGoals.dealFor(7).map((o) => o.id), a);
  });

  test('a level has its own goal, so it is dealt no run goals', () {
    expect(SimulationState(seed: 7).objectives, hasLength(3));
    expect(
      SimulationState(seed: 7, goal: const Served(10)).objectives,
      isEmpty,
    );
  });

  test('a clean wave grows the combo and multiplies points', () {
    final sim = GameSimulation(state: SimulationState(seed: 1));
    startingBoard().forEach(sim.submit);
    final s = sim.state;
    sim.stepExact((s.config.waveDuration * 60).ceil() + 1);
    expect(s.droppedPackets, 0, reason: 'wave one is easy');
    expect(s.combo, 1);
    final before = (s.score, s.points);
    sim.stepExact(120);
    final served = s.score - before.$1;
    expect(served, greaterThan(0));
    expect(s.points - before.$2, served * 2);
  });

  test('a second chance revives the run with 40% more budget', () {
    final s = SimulationState(seed: 1)
      ..wave = 2
      ..elapsedTime = const SimulationConfig().waveDuration;
    s.fail(FailureReason.noRoute, 500);
    final sim = GameSimulation(state: s)..stepExact(1);
    expect(sim.isOver, isTrue);
    final budget = s.budgetX;
    sim.submit(const SecondChance(0));
    expect(sim.isOver, isFalse);
    expect(s.extraGrace, budget * 4 ~/ 10);
  });

  test('a second chance never buys rank, and a replay keeps it so', () {
    final sim = GameSimulation.seeded(3);
    startingBoard().forEach(sim.submit);
    while (!sim.isOver) {
      sim.stepExact(60);
    }
    final s = sim.state;
    final firstLife = s.points;
    expect(firstLife, greaterThan(0));
    expect(s.firstLifePoints, isNull);
    expect(s.rankedPoints, firstLife);

    sim.submit(SecondChance(s.tick));
    sim.stepExact(600);
    expect(s.points, greaterThan(firstLife), reason: 'the run carries on');
    expect(s.rankedPoints, firstLife);

    final again = GameSimulation.replay(3, sim.commandLog, untilTick: s.tick);
    expect(again.state.points, s.points);
    expect(again.state.rankedPoints, firstLife);
  });
}
