import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_rules.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_frame.dart';
import 'package:network_sim/upgrades.dart';

import 'board.dart';

/// The frame is the only thing the painter can see, so a field the projection
/// forgets to fill is an animation that silently never plays. These assert the
/// wiring, not the drawing.
void main() {
  const dt = GameSimulation.fixedDt;

  test('a crashed node reports its crash age', () {
    final s = board([
      ('gw', NodeType.gateway),
      ('svc', NodeType.service),
      ('db', NodeType.database),
    ]);
    s.nodes['db']!.health = 0;
    GameRules.step(s, dt);
    GameRules.step(s, dt);

    final node = s.toFrame().nodes.firstWhere((n) => n.id == 'db');
    expect(node.status, NodeStatus.crashed);
    expect(node.crashAge, isNotNull);
    expect(node.crashAge, greaterThanOrEqualTo(0));
  });

  test('a healthy node reports no crash age or upgrade age', () {
    final s = board([('gw', NodeType.gateway), ('svc', NodeType.service)]);
    final node = s.toFrame().nodes.first;
    expect(node.crashAge, isNull);
    expect(node.upgradeAge, isNull);
  });

  test('installing an upgrade reports an upgrade age and a notch count', () {
    final s = board([('gw', NodeType.gateway), ('db', NodeType.database)]);
    s.elapsedTime = 12.0;
    InstallUpgrade(
      0,
      nodeId: 'db',
      upgrade: UpgradeId.connectionPooling,
    ).applyTo(s);
    s.elapsedTime = 12.1;

    final node = s.toFrame().nodes.firstWhere((n) => n.id == 'db');
    expect(node.upgradeCount, 1);
    expect(node.upgradeAge, closeTo(0.1, 1e-9));
  });

  test('a rerouted link reports its sweep age', () {
    final s = board([('gw', NodeType.gateway), ('svc', NodeType.service)]);
    s.elapsedTime = 5.0;
    s.recordSweep(['gw', 'svc']);
    s.elapsedTime = 5.1;

    final link = s.toFrame().connections.single;
    expect(link.sweepAge, closeTo(0.1, 1e-9));
  });

  test('capacity in the frame reflects installed upgrades', () {
    final s = board([('gw', NodeType.gateway), ('db', NodeType.edge)]);
    final before = s.toFrame().nodes.firstWhere((n) => n.id == 'db').maxQueue;
    InstallUpgrade(0, nodeId: 'db', upgrade: UpgradeId.prefetch).applyTo(s);
    final after = s.toFrame().nodes.firstWhere((n) => n.id == 'db').maxQueue;

    expect(after, lessThan(before), reason: 'a query cache costs capacity');
  });
}
