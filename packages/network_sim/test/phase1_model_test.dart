import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/vec2.dart';
import 'package:network_sim/verify.dart';

import 'board.dart';

/// NETWORK 2.0, Phase 1: the system model. One check per rule in
/// docs/plan/network-2.0.md §2.2.
void main() {
  const quiet = SimulationConfig(
    firstNewGatewayWave: 99,
    errorGrace: 1000000000,
  );

  group('S2/S3 directed links, strict tiers', () {
    test('legal links follow the request path; the reverse is refused', () {
      expect(canLink(NodeType.gateway, NodeType.edge), isTrue);
      expect(canLink(NodeType.edge, NodeType.loadBalancer), isTrue);
      expect(canLink(NodeType.loadBalancer, NodeType.service), isTrue);
      expect(canLink(NodeType.service, NodeType.cache), isTrue);
      expect(canLink(NodeType.service, NodeType.queue), isTrue);
      expect(canLink(NodeType.cache, NodeType.database), isTrue);
      expect(canLink(NodeType.queue, NodeType.service), isTrue);
      expect(canLink(NodeType.service, NodeType.gateway), isFalse);
      expect(canLink(NodeType.loadBalancer, NodeType.database), isFalse);
      expect(canLink(NodeType.gateway, NodeType.database), isFalse);
      expect(whyNoLink(NodeType.service, NodeType.gateway), contains('other'));
    });

    test('paths follow the arrows; responses walk them backwards', () {
      final s = board([
        ('gw', NodeType.gateway),
        ('svc', NodeType.service),
        ('db', NodeType.database),
      ]);
      expect(s.findPath('gw', 'db'), ['gw', 'svc', 'db']);
      expect(s.findPath('db', 'gw'), isNull);
      expect(s.findPath('db', 'gw', backwards: true), ['db', 'svc', 'gw']);
    });

    test(
      'only a replica may link storage to storage, and only its primary',
      () {
        final s = board([('a', NodeType.database), ('b', NodeType.database)]);
        s.connections.clear();
        s.nodes['a']!.connectionIds.clear();
        s.nodes['b']!.connectionIds.clear();
        expect(s.cannotConnect('a', 'b'), isNotNull);
        s.nodes['a']!.primaryId = 'b';
        expect(s.cannotConnect('a', 'b'), isNull);
        expect(s.cannotConnect('b', 'a'), isNotNull);
      },
    );
  });

  group('S4 round trip', () {
    test('a request is served when its response reaches the door, and the '
        'wait covers both legs', () {
      final s = board([
        ('gw', NodeType.gateway),
        ('svc', NodeType.service),
        ('db', NodeType.database),
      ], config: quiet);
      final sim = GameSimulation(state: s);
      var sawResponse = false;
      while (s.score == 0 && s.tick < 3600) {
        sim.stepExact(1);
        if (s.packets.values.any((p) => p.isResponse)) sawResponse = true;
      }
      expect(s.score, 1);
      expect(sawResponse, isTrue);
      // Two legs of 200 at 160 and 320 dp/s: at least 1.8 s on the road.
      expect(s.latencies.single, greaterThan(1.8));
      expect(s.p95, s.latencies.single);
    });
  });

  group('S5 reads and writes', () {
    test('a cache answers a share of reads; a write makes it staler', () {
      final s = board([
        ('gw', NodeType.gateway),
        ('svc', NodeType.service),
        ('cache', NodeType.cache),
        ('db', NodeType.database),
      ], config: quiet);
      final sim = GameSimulation(state: s);
      final cache = s.nodes['cache']!;
      var wentStale = false;
      for (var i = 0; i < 60 * 30; i++) {
        sim.stepExact(1);
        if (cache.hitRate < 0.6) wentStale = true;
      }
      expect(cache.lastServedAt, isNotNull, reason: 'hits');
      expect(s.nodes['db']!.lastServedAt, isNotNull, reason: 'misses, writes');
      expect(s.nodes['db']!.lastWriteAt, isNotNull);
      expect(wentStale, isTrue, reason: 'writes cost hits');
    });

    test('a queue answers a write at once and drains the job to storage', () {
      final s = board([
        ('gw', NodeType.gateway),
        ('svc', NodeType.service),
        ('queue', NodeType.queue),
      ], config: quiet);
      s.addNode(
        SimNode(
          id: 'db',
          type: NodeType.database,
          position: const Vec2(100, 100),
          maxQueue: 12,
          drainRate: 4.5,
        ),
      );
      connect(s, 'queue', 'svc');
      connect(s, 'svc', 'db');
      final sim = GameSimulation(state: s);
      var sawJob = false;
      for (var i = 0; i < 60 * 40; i++) {
        sim.stepExact(1);
        if (s.packets.values.any((p) => p.isJob)) sawJob = true;
      }
      expect(sawJob, isTrue);
      expect(s.nodes['queue']!.lastServedAt, isNotNull, reason: 'acks');
      expect(s.nodes['db']!.lastWriteAt, isNotNull, reason: 'jobs land');
      expect(s.failuresBy[FailureReason.noRoute], 0);
    });
  });

  group('S6 rejects', () {
    test('a full box bounces the request; only the last refusal counts', () {
      final s = board([
        ('gw', NodeType.gateway),
        ('svc', NodeType.service),
      ], config: const SimulationConfig(maxRetries: 2));
      final svc = s.nodes['svc']!;
      Packet p(int attempt) => Packet(
        id: 'p$attempt',
        originId: 'gw',
        destinationId: 'svc',
        path: const ['gw', 'svc'],
        timeoutBudget: 8,
        attempt: attempt,
      );
      s.reject(p(0), svc);
      s.reject(p(1), svc);
      expect(s.rejections, 2);
      expect(s.retries, hasLength(2));
      expect(s.droppedPackets, 0, reason: 'retried, not failed');
      s.reject(p(2), svc);
      expect(s.droppedPackets, 1);
      expect(s.failuresBy[FailureReason.rejected], 1);
      expect(s.retries, hasLength(2), reason: 'no retry past the cap');
    });
  });

  group('S12/S13 shop and credits', () {
    test('a box costs its price; strict replay refuses what it cannot pay', () {
      final s = SimulationState(
        seed: 1,
        config: const SimulationConfig(startingCredits: 50),
      );
      const EnterPlan(0).applyTo(s);
      PlaceNode(
        0,
        id: 'api-1',
        type: NodeType.service,
        at: Vec2.zero,
      ).applyTo(s);
      expect(s.credits, 50 - s.config.priceFor(NodeType.service));
      expect(s.nodes['api-1']!.placedAt, isNotNull);
      const RunWave(0).applyTo(s);
      // In Run, past the undo grace.
      s.tick = s.config.undoTicks;
      RemoveNode(s.tick, id: 'api-1').applyTo(s);
      expect(s.credits, 35, reason: 'half the price back');

      final strict = SimulationState(
        seed: 1,
        config: const SimulationConfig(startingCredits: 10),
        strict: true,
      );
      expect(
        () => PlaceNode(
          0,
          id: 'db-1',
          type: NodeType.database,
          at: Vec2.zero,
        ).applyTo(strict),
        throwsStateError,
      );
      final locked = SimulationState(
        seed: 1,
        config: const SimulationConfig(
          startingCredits: 100,
          shop: [NodeType.service],
        ),
        strict: true,
      );
      expect(
        () => PlaceNode(
          0,
          id: 'db-1',
          type: NodeType.database,
          at: Vec2.zero,
        ).applyTo(locked),
        throwsStateError,
      );
      expect(locked.config.shopTypes, [NodeType.service]);
    });

    test('a free placement costs nothing and refunds nothing', () {
      final s = SimulationState(seed: 1);
      final before = s.credits;
      PlaceNode(
        0,
        id: 'db-1',
        type: NodeType.database,
        at: Vec2.zero,
        free: true,
      ).applyTo(s);
      RemoveNode(1, id: 'db-1').applyTo(s);
      expect(s.credits, before);
    });

    test('rules version is 20 and the log round-trips its direction', () {
      expect(rulesVersion, 20);
      const c = ConnectNodes(3, id: 'x', fromId: 'a', toId: 'b');
      final back = PlayerCommand.fromJson(c.toJson()) as ConnectNodes;
      expect((back.fromId, back.toId), ('a', 'b'));
    });
  });

  group('S7 capacities', () {
    test('are infra-shaped', () {
      const c = SimulationConfig();
      expect(c.capacityFor(NodeType.edge), 64);
      expect(c.capacityFor(NodeType.queue), 96);
      expect(c.capacityFor(NodeType.database), 12);
      expect(c.capacityFor(NodeType.database, replica: true), 24);
      expect(c.drainRateFor(NodeType.loadBalancer), 48);
    });
  });
}
