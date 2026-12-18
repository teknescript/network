import 'package:test/test.dart';
import 'package:network_sim/bots.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_state.dart';

/// Balance guard rails, run against the real rules with scripted players.
/// They pin the shape of the difficulty curve, not exact numbers: doing
/// nothing must lose, and playing sensibly must get somewhere.
void main() {
  GameSimulation start(int seed) {
    final sim = GameSimulation(
      state: SimulationState(seed: seed, config: SimulationConfig.endless),
    );
    startingBoard().forEach(sim.submit);
    return sim;
  }

  int playUntilOver(GameSimulation sim, {void Function()? each}) {
    while (!sim.isOver && sim.state.wave <= 40) {
      sim.stepExact(60);
      each?.call();
    }
    return sim.state.wave;
  }

  test('an untouched starting board loses once a new gateway appears', () {
    for (final seed in [1, 2, 3]) {
      expect(playUntilOver(start(seed)), lessThanOrEqualTo(5), reason: '$seed');
    }
  });

  test('the competent bot gets well past the first gateway', () {
    for (final seed in [1, 2, 3]) {
      final sim = start(seed);
      expect(
        playUntilOver(sim, each: () => competent(sim)),
        greaterThanOrEqualTo(10),
        reason: 'seed $seed',
      );
    }
  });
}
