import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/rules/capacity_rules.dart';
import 'package:network_sim/upgrades.dart';

import 'board.dart';

void main() {
  const dt = GameSimulation.fixedDt;

  test('an overloaded queue drains health; an idle node heals', () {
    final s = board([('gw', NodeType.gateway), ('db', NodeType.database)]);
    final db = s.nodes['db']!;
    db.queue.addAll(List.generate(db.maxQueue, (i) => 'ghost_$i'));

    CapacityRules.evaluate(s, dt);
    expect(db.health, lessThan(100));
    expect(db.status, NodeStatus.warning);

    db.queue.clear();
    db.health = 50;
    CapacityRules.evaluate(s, dt);
    expect(db.health, greaterThan(50));
  });

  test('a stale request is dropped and charged to the node holding it', () {
    // Held by a service: a gateway is the users, and never loses health.
    final s = board([('svc', NodeType.service), ('db', NodeType.database)]);
    final gw = s.nodes['svc']!;
    final packet = Packet(
      id: 'pkt_stale',
      originId: 'svc',
      destinationId: 'db',
      path: const ['svc', 'db'],
      timeoutBudget: dt / 2, // Already out of time.
    );
    s.packets[packet.id] = packet;
    gw.queue.add(packet.id);

    CapacityRules.evaluate(s, dt);

    expect(s.packets, isEmpty);
    expect(gw.queue, isEmpty);
    expect(s.droppedPackets, 1);
    // Penalty applied, then the now-idle node begins healing in the same tick.
    expect(gw.health, lessThan(100));
    expect(gw.health, greaterThan(100 - s.config.timeoutHealthPenalty));
  });

  test('Longer TTL and Batching cost wait time where they hold it (F-7)', () {
    for (final (type, upgrade) in [
      (NodeType.cache, UpgradeId.longerTtl),
      (NodeType.queue, UpgradeId.batching),
    ]) {
      double budgetLeft({required bool upgraded}) {
        final s = board([('n', type), ('db', NodeType.database)]);
        final node = s.nodes['n']!;
        if (upgraded) node.upgrades.add(upgrade);
        final packet = Packet(
          id: 'pkt',
          originId: 'n',
          destinationId: 'db',
          path: const ['n', 'db'],
          timeoutBudget: 10,
        );
        s.packets[packet.id] = packet;
        node.queue.add(packet.id);
        for (var i = 0; i < 60; i++) {
          CapacityRules.evaluate(s, dt);
        }
        return packet.timeoutBudget;
      }

      final plain = budgetLeft(upgraded: false);
      final spec = Upgrades.byId(upgrade);
      expect(plain, closeTo(9, 1e-9), reason: '$upgrade: one second spent');
      expect(
        budgetLeft(upgraded: true),
        closeTo(10 - 1 / spec.timeoutMultiplier, 1e-9),
        reason: '$upgrade: the downside applies',
      );
    }
  });
}
