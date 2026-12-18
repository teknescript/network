import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_rules.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/simulation_state.dart';

import 'board.dart';

void main() {
  test(
    'a node at zero health crashes, loses its queue and records a cause',
    () {
      final s = board([('gw', NodeType.gateway), ('db', NodeType.database)]);
      final db = s.nodes['db']!;
      db.health = 0;
      db.queue.addAll(['pkt_x', 'pkt_y']);

      GameRules.step(s, GameSimulation.fixedDt);

      expect(db.status, NodeStatus.crashed);
      expect(db.queue, isEmpty);
      expect(s.failureCause?.originNodeId, 'db');
    },
  );

  test('a crashed node recovers after its cooldown', () {
    // Two services, so losing one does not end the run before the cooldown.
    final s = board([
      ('gw', NodeType.gateway),
      ('svc', NodeType.service),
      ('db', NodeType.database),
    ]);
    s.nodes['db']!.health = 0;
    final sim = GameSimulation(state: s);

    sim.stepExact((s.config.crashCooldown * 60).ceil() + 2);
    expect(s.nodes['db']!.status, NodeStatus.recovering);

    sim.stepExact((s.config.crashCooldown * 30).ceil() + 2);
    expect(s.nodes['db']!.status, isNot(NodeStatus.crashed));
    expect(s.nodes['db']!.health, greaterThan(0));
  });

  test('traffic reroutes around a crash when an alternate path exists', () {
    final s = board([
      ('gw', NodeType.gateway),
      ('a', NodeType.service),
      ('db', NodeType.database),
    ]);
    connect(
      s,
      'gw',
      'b_link',
    ); // no such node: ignored, keeps the helper honest
    s.addNode(
      SimNode(
        id: 'b',
        type: NodeType.service,
        position: s.nodes['a']!.position,
        maxQueue: 16,
        drainRate: 6,
      ),
    );
    connect(s, 'gw', 'b');
    connect(s, 'b', 'db');

    expect(s.findPath('gw', 'db')!.length, 3);
    s.nodes['a']!.status = NodeStatus.crashed;
    s.invalidatePaths();
    expect(s.findPath('gw', 'db'), ['gw', 'b', 'db']);
  });

  test('a board that cannot answer anything spends its error budget', () {
    final s = board([('gw', NodeType.gateway), ('db', NodeType.database)]);
    final sim = GameSimulation(state: s);
    sim.stepExact(2);
    expect(sim.state.status, GameStatus.running, reason: 'grace first');
    sim.stepExact(60 * 90);
    expect(sim.state.status, GameStatus.gameOver);
    expect(sim.state.failuresBy[FailureReason.noRoute], greaterThan(0));
  });
}
