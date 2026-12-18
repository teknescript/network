import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/rules/routing_rules.dart';
import 'package:network_sim/simulation_frame.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/templates.dart';
import 'package:network_sim/vec2.dart';
import 'package:network_sim/verify.dart';

import 'board.dart';

/// F-3: the firewall (security gate) and monitoring (control wall).
void main() {
  group('links', () {
    test('a firewall sits between a gateway and the rest', () {
      expect(canLink(NodeType.gateway, NodeType.firewall), isTrue);
      expect(canLink(NodeType.firewall, NodeType.edge), isTrue);
      expect(canLink(NodeType.firewall, NodeType.loadBalancer), isTrue);
      expect(canLink(NodeType.firewall, NodeType.service), isTrue);
      for (final to in [
        NodeType.gateway,
        NodeType.firewall,
        NodeType.cache,
        NodeType.queue,
        NodeType.database,
        NodeType.monitoring,
      ]) {
        expect(canLink(NodeType.firewall, to), isFalse, reason: '$to');
      }
      for (final from in NodeType.values) {
        if (from == NodeType.gateway) continue;
        expect(canLink(from, NodeType.firewall), isFalse, reason: '$from');
      }
      expect(
        whyNoLink(NodeType.firewall, NodeType.gateway),
        'Requests flow the other way: link from a gateway to a firewall.',
      );
      expect(
        whyNoLink(NodeType.firewall, NodeType.database),
        'A firewall sits after a gateway and sends to an edge, a load '
        'balancer or a service.',
      );
      expect(
        whyNoLink(NodeType.service, NodeType.firewall),
        'Requests flow the other way: link from a firewall to a service.',
      );
      expect(
        whyNoLink(NodeType.cache, NodeType.firewall),
        'A cache fetches its misses from a database.',
      );
    });

    test('nothing links to or from monitoring', () {
      for (final t in NodeType.values) {
        expect(canLink(t, NodeType.monitoring), isFalse, reason: 'to $t');
        expect(canLink(NodeType.monitoring, t), isFalse, reason: 'from $t');
        expect(whyNoLink(t, NodeType.monitoring), contains('no links'));
        expect(whyNoLink(NodeType.monitoring, t), contains('no links'));
      }
      final s = board([('gw', NodeType.gateway), ('svc', NodeType.service)]);
      s.addNode(
        SimNode(
          id: 'mon',
          type: NodeType.monitoring,
          position: const Vec2(0, 200),
          maxQueue: 0,
          drainRate: 0,
        ),
      );
      expect(s.cannotConnect('svc', 'mon'), contains('no links'));
      expect(s.cannotConnect('mon', 'svc'), contains('no links'));
    });

    test('ids read fw-1 and mon-1', () {
      final s = board([]);
      expect(s.nextNodeId(NodeType.firewall), 'fw-1');
      expect(s.nextNodeId(NodeType.monitoring), 'mon-1');
    });
  });

  group('routing', () {
    test('requests go gateway -> firewall -> service and are answered', () {
      final s = board([
        ('gw', NodeType.gateway),
        ('fw', NodeType.firewall),
        ('svc', NodeType.service),
        ('db', NodeType.database),
      ]);
      expect(s.findPath('gw', 'svc'), ['gw', 'fw', 'svc']);
      expect(s.unlinkedGateways(), isEmpty);
      final sim = GameSimulation(state: s);
      sim.stepExact(60 * 10);
      expect(s.score, greaterThan(0));
      expect(s.droppedPackets, 0);
    });

    test('a balancer behind a firewall still picks the service', () {
      final s = board([
        ('gw', NodeType.gateway),
        ('fw', NodeType.firewall),
        ('lb', NodeType.loadBalancer),
        ('a', NodeType.service),
        ('db', NodeType.database),
      ]);
      s.addNode(
        SimNode(
          id: 'b',
          type: NodeType.service,
          position: const Vec2(300, 100),
          maxQueue: 16,
          drainRate: 6,
        ),
      );
      connect(s, 'lb', 'b');
      connect(s, 'b', 'db');
      GameSimulation(state: s).stepExact(60 * 10);
      expect(s.score, greaterThan(0));
    });
  });

  group('attack traffic', () {
    /// [n] junk requests one hop from the firewall, arriving this step.
    void incoming(SimulationState s, int n) {
      for (var i = 0; i < n; i++) {
        s.packets['j$i'] = Packet(
          id: 'j$i',
          originId: 'gw',
          destinationId: 'svc',
          serviceId: 'svc',
          path: ['gw', 'fw', 'svc'],
          timeoutBudget: 10,
          junk: true,
          progress: 0.999,
        );
      }
    }

    test('a firewall drops junk up to its cap; the rest gets through', () {
      final s = board([
        ('gw', NodeType.gateway),
        ('fw', NodeType.firewall),
        ('svc', NodeType.service),
        ('db', NodeType.database),
      ]);
      final fw = s.nodes['fw']!;
      fw.blockCredit = 3;
      incoming(s, 5);
      RoutingRules.advance(s, 1 / 60);
      expect(s.blocked, 3);
      expect(fw.queue.length, 2, reason: 'excess junk queues and goes on');
      expect(s.droppedPackets, 0, reason: 'blocked is not a failure');
    });

    test('the cap is one second of drain, refilled at the drain rate', () {
      final s = board([
        ('gw', NodeType.gateway),
        ('fw', NodeType.firewall),
        ('svc', NodeType.service),
      ]);
      final fw = s.nodes['fw']!;
      for (var i = 0; i < 120; i++) {
        RoutingRules.advance(s, 1 / 60);
      }
      expect(fw.blockCredit, closeTo(fw.effectiveDrain, 1e-9));
    });

    test('real requests are never blocked', () {
      final s = board([
        ('gw', NodeType.gateway),
        ('fw', NodeType.firewall),
        ('svc', NodeType.service),
      ]);
      s.nodes['fw']!.blockCredit = 10;
      s.packets['r'] = Packet(
        id: 'r',
        originId: 'gw',
        destinationId: 'svc',
        serviceId: 'svc',
        path: ['gw', 'fw', 'svc'],
        timeoutBudget: 10,
        progress: 0.999,
      );
      RoutingRules.advance(s, 1 / 60);
      expect(s.blocked, 0);
      expect(s.nodes['fw']!.queue, ['r']);
    });

    test('under attack, a firewall blocks junk a bare door lets in', () {
      int blockedWith(bool firewall) {
        final s = board([
          ('gw', NodeType.gateway),
          if (firewall) ('fw', NodeType.firewall),
          ('svc', NodeType.service),
          ('db', NodeType.database),
        ]);
        s.nodes['gw']!.ddosUntil = 1e9;
        GameSimulation(state: s).stepExact(60 * 10);
        return s.blocked;
      }

      expect(blockedWith(false), 0);
      expect(blockedWith(true), greaterThan(0));
    });
  });

  group('monitoring', () {
    test('carries nothing and turns on telemetry', () {
      final s = board([
        ('gw', NodeType.gateway),
        ('svc', NodeType.service),
        ('db', NodeType.database),
      ]);
      expect(s.telemetry, isFalse);
      expect(s.toFrame().telemetry, isFalse);
      final cfg = s.config;
      s.addNode(
        SimNode(
          id: 'mon',
          type: NodeType.monitoring,
          position: const Vec2(0, 200),
          maxQueue: cfg.capacityFor(NodeType.monitoring),
          drainRate: cfg.drainRateFor(NodeType.monitoring),
        ),
      );
      expect(s.telemetry, isTrue);
      final SimulationFrame frame = s.toFrame();
      expect(frame.telemetry, isTrue);
      GameSimulation(state: s).stepExact(60 * 10);
      final mon = s.nodes['mon']!;
      expect(mon.queue, isEmpty);
      expect(mon.lastServedAt, isNull);
      expect(s.packets.values.any((p) => p.path.contains('mon')), isFalse);
      s.removeNode('mon');
      expect(s.telemetry, isFalse);
    });
  });

  group('prices and shop', () {
    test('a gate costs 40, the wall is cheap with upkeep', () {
      final cfg = board([]).config;
      expect(cfg.priceFor(NodeType.firewall), 40);
      expect(cfg.upkeepFor(NodeType.firewall), 3);
      expect(cfg.priceFor(NodeType.monitoring), 20);
      expect(cfg.upkeepFor(NodeType.monitoring), 2);
    });

    test('both are sold from the first attack chapter', () {
      expect(ChapterPlan.shopFor(21), isNot(contains(NodeType.firewall)));
      expect(ChapterPlan.shopFor(21), isNot(contains(NodeType.monitoring)));
      expect(
        ChapterPlan.shopFor(22),
        containsAll([NodeType.firewall, NodeType.monitoring]),
      );
    });
  });

  test('a log with both parts replays strictly to the same verdict', () {
    final live = GameSimulation.seeded(7);
    startingBoard().forEach(live.submit);
    live.stepExact(60 * 12);
    final t = live.state.tick;
    for (final c in <PlayerCommand>[
      EnterPlan(t),
      PlaceNode(
        t,
        id: 'fw-1',
        type: NodeType.firewall,
        at: const Vec2(160, 160),
      ),
      PlaceNode(
        t,
        id: 'mon-1',
        type: NodeType.monitoring,
        at: const Vec2(400, 90),
      ),
      ConnectNodes(t, id: 'c-fw-in', fromId: 'gw-1', toId: 'fw-1'),
      ConnectNodes(t, id: 'c-fw-out', fromId: 'fw-1', toId: 'api-1'),
      RemoveConnection(t, id: 'start-1'),
      RunWave(t),
    ]) {
      live.submit(c);
    }
    live.stepExact(60 * 20);
    expect(live.state.findPath('gw-1', 'api-1'), ['gw-1', 'fw-1', 'api-1']);
    expect(live.state.telemetry, isTrue);

    final verdict = verifyRun(
      seed: 7,
      config: live.state.config,
      log: live.commandLog
          .map((c) => PlayerCommand.fromJson(c.toJson())!)
          .toList(),
      endTick: live.state.tick,
    );
    final s = live.state;
    expect(
      (verdict.rankedPoints, verdict.points, verdict.wave, verdict.over),
      (s.rankedPoints, s.points, s.wave, !s.isRunning),
    );
  });
}
