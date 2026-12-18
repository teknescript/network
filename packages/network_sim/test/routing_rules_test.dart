import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/rules/routing_rules.dart';
import 'package:network_sim/rules/spawn_rules.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/vec2.dart';

import 'board.dart';

void main() {
  test('BFS finds the shortest path and skips crashed nodes', () {
    final s = board([
      ('gw', NodeType.gateway),
      ('a', NodeType.service),
      ('b', NodeType.service),
      ('db', NodeType.database),
    ]);
    // Add a shortcut so gw -> db is two hops, not three.
    connect(s, 'gw', 'db');
    expect(s.findPath('gw', 'db'), ['gw', 'db']);

    s.removeConnection('c_gw_db');
    expect(s.findPath('gw', 'db'), ['gw', 'a', 'b', 'db']);

    s.nodes['b']!.status = NodeStatus.crashed;
    s.invalidatePaths();
    expect(s.findPath('gw', 'db'), isNull);
  });

  test('unreachable destination returns null and is cached', () {
    final s = SimulationState(seed: 1);
    s.addNode(
      SimNode(
        id: 'gw',
        type: NodeType.gateway,
        position: Vec2.zero,
        maxQueue: 10,
        drainRate: 5,
      ),
    );
    s.addNode(
      SimNode(
        id: 'db',
        type: NodeType.database,
        position: const Vec2(100, 0),
        maxQueue: 10,
        drainRate: 5,
      ),
    );
    expect(s.findPath('gw', 'db'), isNull);

    connect(s, 'gw', 'db');
    expect(s.findPath('gw', 'db'), [
      'gw',
      'db',
    ], reason: 'adding a connection must invalidate the cached null');
  });

  test('a reroute chosen at release time sweeps the path it picked', () {
    // gw -> a -> db, plus gw -> b -> db. A packet queued at gw is pointed down
    // the 'a' leg; 'a' then dies, so gw must pick the 'b' leg as it releases.
    final s = board([
      ('gw', NodeType.gateway),
      ('a', NodeType.service),
      ('db', NodeType.database),
    ]);
    s.addNode(
      SimNode(
        id: 'b',
        type: NodeType.service,
        position: const Vec2(100, 100),
        maxQueue: 16,
        drainRate: 6,
      ),
    );
    connect(s, 'gw', 'b');
    connect(s, 'b', 'db');

    s.packets['p'] = Packet(
      id: 'p',
      originId: 'gw',
      destinationId: 'db',
      path: const ['gw', 'a', 'db'],
      timeoutBudget: 10,
    );
    final gw = s.nodes['gw']!;
    gw.queue.add('p');
    gw.drainCredit = 5;
    s.nodes['a']!.status = NodeStatus.crashed;
    s.invalidatePaths();
    s.sweepLog.clear();

    RoutingRules.advance(s, GameSimulation.fixedDt);

    expect(s.packets['p']!.path, ['gw', 'b', 'db'], reason: 'it went via b');
    expect(
      s.sweepLog.keys,
      contains(s.connectionIdBetween('gw', 'b')),
      reason: 'the pulse has to be on the leg the packet actually took',
    );
    expect(s.sweepLog.keys, contains(s.connectionIdBetween('b', 'db')));
    expect(
      s.sweepLog.keys,
      isNot(contains(s.connectionIdBetween('gw', 'a'))),
      reason: 'and not on the dead leg it was pointed at',
    );
  });

  test('requests are served, so score rises on a healthy board', () {
    final sim = GameSimulation(
      state: board([
        ('gw', NodeType.gateway),
        ('svc', NodeType.service),
        ('db', NodeType.database),
      ], seed: 3),
    );
    sim.stepExact(1800); // 30s
    expect(sim.state.score, greaterThan(0));
    expect(sim.state.status, GameStatus.running);
  });

  test('behind a balancer a request takes the quickest service: near, unless '
      'it is backed up', () {
    SimulationState twoServices() {
      final s = board([
        ('gw', NodeType.gateway),
        ('lb', NodeType.loadBalancer),
        ('near', NodeType.service),
        ('db', NodeType.database),
      ]);
      s.addNode(
        SimNode(
          id: 'far',
          type: NodeType.service,
          position: const Vec2(100, 400),
          maxQueue: 16,
          drainRate: 6,
        ),
      );
      connect(s, 'lb', 'far');
      connect(s, 'far', 'db');
      return s;
    }

    String firstService(SimulationState s) {
      final before = s.packets.keys.toSet();
      while (s.packets.keys.every(before.contains)) {
        SpawnRules.tick(s, GameSimulation.fixedDt);
      }
      return s.packets.values
          .firstWhere((p) => !before.contains(p.id))
          .serviceId!;
    }

    expect(firstService(twoServices()), 'near');

    // Forty requests already headed for the near one: ~7 s of waiting,
    // longer than the trip to the far one.
    final busy = twoServices();
    for (var i = 0; i < 40; i++) {
      busy.packets['q$i'] = Packet(
        id: 'q$i',
        originId: 'gw',
        destinationId: 'db',
        serviceId: 'near',
        path: const ['gw', 'lb', 'near', 'db'],
        timeoutBudget: 8,
        payloadSize: 0,
      );
    }
    expect(firstService(busy), 'far');
  });
}
