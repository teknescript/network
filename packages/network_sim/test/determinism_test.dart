import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/simulation_state.dart';

import 'board.dart';

/// The whole design rests on this: same seed, same input sequence, same run.
/// Replay-the-failure, and any future daily challenge, are only honest if this
/// holds byte for byte.
void main() {
  String fingerprint(SimulationState s) {
    final nodes = s.nodes.values
        .map(
          (n) =>
              '${n.id}:${n.health.toStringAsFixed(6)}:'
              '${n.status.name}:${n.queue.length}',
        )
        .join('|');
    return '${s.score}/${s.droppedPackets}/${s.wave}/'
        '${s.elapsedTime.toStringAsFixed(6)}/$nodes';
  }

  SimulationState run(int seed, int steps) {
    final sim = GameSimulation(
      state: board([
        ('gw', NodeType.gateway),
        ('lb', NodeType.loadBalancer),
        ('svc', NodeType.service),
        ('db', NodeType.database),
      ], seed: seed),
    );
    sim.stepExact(steps);
    return sim.state;
  }

  test('same seed produces an identical state after 3600 steps', () {
    expect(fingerprint(run(7, 3600)), fingerprint(run(7, 3600)));
  });

  test('different seeds diverge', () {
    expect(fingerprint(run(7, 3600)), isNot(fingerprint(run(8, 3600))));
  });

  test('stepping in chunks matches stepping all at once', () {
    final whole = run(11, 1200);
    final chunked = GameSimulation(
      state: board([
        ('gw', NodeType.gateway),
        ('lb', NodeType.loadBalancer),
        ('svc', NodeType.service),
        ('db', NodeType.database),
      ], seed: 11),
    );
    for (var i = 0; i < 12; i++) {
      chunked.stepExact(100);
    }
    expect(fingerprint(chunked.state), fingerprint(whole));
  });
}
