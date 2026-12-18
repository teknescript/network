import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/vec2.dart';

/// Replay is the reason commands are logged at all: seed plus log must rebuild
/// the run exactly, or "replay the failure" shows a different run than the one
/// the player lost.
void main() {
  String fingerprint(SimulationState s) {
    final nodes = s.nodes.values
        .map(
          (n) =>
              '${n.id}:${n.health.toStringAsFixed(6)}:'
              '${n.status.name}:${n.queue.length}:${n.position}',
        )
        .join('|');
    return '${s.score}/${s.droppedPackets}/${s.tick}/$nodes';
  }

  List<PlayerCommand> script() => const [
    PlaceNode(0, id: 'gw', type: NodeType.gateway, at: Vec2(80, 90)),
    PlaceNode(0, id: 'svc', type: NodeType.service, at: Vec2(240, 240)),
    ConnectNodes(0, id: 'c0', fromId: 'gw', toId: 'svc'),
    PlaceNode(300, id: 'db', type: NodeType.database, at: Vec2(120, 400)),
    ConnectNodes(320, id: 'c1', fromId: 'svc', toId: 'db'),
    MoveNode(600, id: 'db', to: Vec2(160, 420)),
  ];

  test('replaying a command log reproduces the run exactly', () {
    final live = GameSimulation(state: SimulationState(seed: 21));
    var next = 0;
    final log = script();
    for (var tick = 0; tick < 1200; tick++) {
      while (next < log.length && log[next].tick <= tick) {
        live.submit(log[next]);
        next++;
      }
      live.stepExact(1);
    }

    final replayed = GameSimulation.replay(
      21,
      live.commandLog,
      untilTick: 1200,
    );
    expect(fingerprint(replayed.state), fingerprint(live.state));
  });

  test('replaying to an earlier tick stops there', () {
    final replayed = GameSimulation.replay(21, script(), untilTick: 400);
    expect(replayed.state.tick, 400);
    expect(replayed.state.nodes.keys, containsAll(['gw', 'svc', 'db']));
    expect(replayed.state.nodes.containsKey('c1'), isFalse);
  });

  test('submit records every edit in order', () {
    final sim = GameSimulation(state: SimulationState(seed: 1));
    sim.submit(
      const PlaceNode(0, id: 'gw', type: NodeType.gateway, at: Vec2.zero),
    );
    sim.submit(const RemoveNode(5, id: 'gw'));
    expect(sim.commandLog.map((c) => c.runtimeType), [PlaceNode, RemoveNode]);
    expect(sim.state.nodes, isEmpty);
  });
}
