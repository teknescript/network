import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/rules/capacity_rules.dart';
import 'package:network_sim/rules/failure_rules.dart';
import 'package:network_sim/rules/routing_rules.dart';

import 'board.dart';

void main() {
  const dt = GameSimulation.fixedDt;

  test('a gateway at full load never loses health or crashes', () {
    final s = board([('gw', NodeType.gateway), ('svc', NodeType.service)]);
    final gw = s.nodes['gw']!;
    gw.queue.addAll(List.generate(gw.capacity * 3, (i) => 'ghost_$i'));
    for (var i = 0; i < 60 * 30; i++) {
      CapacityRules.evaluate(s, dt);
      FailureRules.evaluate(s, dt);
    }
    expect(gw.health, 100);
    expect(gw.isCrashed, isFalse);
    expect(gw.status, NodeStatus.warning);
  });

  test(
    'a full queue turns the arriving request away and the client retries',
    () {
      final s = board([('gw', NodeType.gateway), ('svc', NodeType.service)]);
      final svc = s.nodes['svc']!;
      svc.queue.addAll(List.generate(svc.capacity, (i) => 'ghost_$i'));
      final packet = Packet(
        id: 'pkt',
        originId: 'gw',
        destinationId: 'svc',
        path: const ['gw', 'svc'],
        timeoutBudget: 8,
        progress: 0.999,
      );
      s.packets[packet.id] = packet;

      RoutingRules.advance(s, dt);

      expect(s.packets, isEmpty);
      expect(svc.queue.length, svc.capacity);
      expect(s.rejections, 1);
      expect(s.droppedPackets, 0, reason: 'a retried request is not lost');
      expect(svc.rejectedHere, 1);
      expect(svc.lastFailure, FailureReason.rejected);
      expect(s.retries, hasLength(1));
    },
  );
}
