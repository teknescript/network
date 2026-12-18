import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_frame.dart';
import 'package:network_sim/vec2.dart';

/// The board says why a request failed where it failed: the frame carries the
/// node, the reason and how long ago.
void main() {
  test('an unlinked gateway shows a no-road failure on itself', () {
    final sim = GameSimulation.seeded(1)
      ..submit(
        const PlaceNode(
          0,
          id: 'gw-1',
          type: NodeType.gateway,
          at: Vec2(80, 90),
          free: true,
        ),
      );
    sim.stepExact(60);

    final gw = sim.state.toFrame().nodes.single;
    expect(gw.failure, FailureReason.noRoute);
    expect(gw.failureAge, isNotNull);
    expect(gw.failureAge, lessThan(1.5));
  });

  test('a healthy board shows no failures', () {
    final sim = GameSimulation.seeded(1);
    startingBoard().forEach(sim.submit);
    sim.stepExact(120);
    expect(sim.state.toFrame().nodes.every((n) => n.failure == null), isTrue);
  });
}
