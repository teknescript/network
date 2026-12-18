import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/upgrades.dart';
import 'package:network_sim/vec2.dart';

import 'board.dart';

/// Where routing decisions live: a gateway takes turns, a balancer chooses,
/// and a balancer without health checks chooses blindly.
void main() {
  // No new doors: an unlinked one would spend the error budget and end the
  // run before the sample is big enough.
  const quiet = SimulationConfig(firstNewGatewayWave: 99);

  SimulationState twoServices({required bool balancer}) {
    final s = board([
      ('gw', NodeType.gateway),
      if (balancer) ('lb', NodeType.loadBalancer),
      ('a', NodeType.service),
      ('db', NodeType.database),
    ], config: quiet);
    s.addNode(
      SimNode(
        id: 'b',
        type: NodeType.service,
        position: const Vec2(200, 120),
        maxQueue: s.config.capacityFor(NodeType.service),
        drainRate: s.config.drainRateFor(NodeType.service),
      ),
    );
    connect(s, balancer ? 'lb' : 'gw', 'b');
    connect(s, 'b', 'db');
    // Service a is already backed up with real work (under the overload
    // line, so it stays up); a client cannot know.
    for (var i = 0; i < 12; i++) {
      s.packets['q$i'] = Packet(
        id: 'q$i',
        originId: 'gw',
        destinationId: 'a',
        serviceId: 'a',
        path: balancer ? const ['gw', 'lb', 'a'] : const ['gw', 'a'],
        timeoutBudget: 8,
      );
      s.nodes['a']!.queue.add('q$i');
    }
    return s;
  }

  /// Services chosen for every request spawned over [ticks].
  Map<String, int> chosen(SimulationState s, int ticks) {
    final sim = GameSimulation(state: s);
    final seen = s.packets.keys.toSet();
    final out = <String, int>{};
    for (var i = 0; i < ticks; i++) {
      sim.stepExact(1);
      for (final p in s.packets.values) {
        if (!seen.add(p.id)) continue;
        if (p.serviceId == null) continue;
        out[p.serviceId!] = (out[p.serviceId!] ?? 0) + 1;
      }
    }
    return out;
  }

  test('a gateway wired to two services takes turns, whatever their load', () {
    final picks = chosen(twoServices(balancer: false), 600);
    expect(picks['a'], greaterThan(0));
    expect((picks['a']! - picks['b']!).abs(), lessThanOrEqualTo(1));
  });

  test('a balancer sends new work to the service that answers soonest', () {
    // While a's backlog lasts, everything goes to b.
    final picks = chosen(twoServices(balancer: true), 90);
    expect(picks['b'], greaterThan(0));
    expect(picks['a'], isNull);
  });

  test('about one request in five is a write', () {
    final s = board([
      ('gw', NodeType.gateway),
      ('svc', NodeType.service),
      ('db', NodeType.database),
    ], config: quiet);
    var writes = 0, all = 0;
    final seen = <String>{};
    final sim = GameSimulation(state: s);
    for (var i = 0; i < 6000; i++) {
      sim.stepExact(1);
      for (final p in s.packets.values) {
        if (seen.add(p.id)) {
          all++;
          if (p.kind == RequestKind.write) writes++;
        }
      }
    }
    expect(all, greaterThan(120));
    expect(writes / all, closeTo(0.2, 0.06));
  });

  test('a replica links to its primary, answers reads only; writes reach the '
      'primary', () {
    final s = board([
      ('gw', NodeType.gateway),
      ('svc', NodeType.service),
      ('db', NodeType.database),
    ], config: quiet);
    PlaceNode(
      0,
      id: 'db-2',
      type: NodeType.database,
      at: const Vec2(200, 100),
      primaryId: 'db',
    ).applyTo(s);
    expect(s.nodes['db-2']!.isReplica, isTrue);
    expect(s.connections['db-2-primary']!.toId, 'db');
    expect(s.credits, 60 - s.placePrice(NodeType.database, replica: true));
    connect(s, 'svc', 'db-2');

    final sim = GameSimulation(state: s);
    var readsAtReplica = 0, writesAtPrimary = 0;
    for (var i = 0; i < 3000; i++) {
      sim.stepExact(1);
      for (final p in s.packets.values) {
        if (p.leg != PacketLeg.request || p.serviceId != null) continue;
        if (p.kind == RequestKind.write) {
          expect(p.destinationId, 'db');
          writesAtPrimary++;
        }
        if (p.destinationId == 'db-2') readsAtReplica++;
      }
    }
    expect(readsAtReplica, greaterThan(0));
    expect(writesAtPrimary, greaterThan(0));
  });

  test('a blind balancer sends to a dead box and loses the request; health '
      'checks skip it', () {
    SimulationState play({required bool checks}) {
      final s = twoServices(balancer: true);
      s.packets.clear();
      s.nodes['a']!.queue.clear();
      if (checks) {
        s.credits = 1000;
        InstallUpgrade(
          0,
          nodeId: 'lb',
          upgrade: UpgradeId.healthChecks,
        ).applyTo(s);
      }
      s.nodes['a']!.status = NodeStatus.crashed;
      s.nodes['a']!.crashCooldown = 1e9;
      s.invalidatePaths();
      GameSimulation(state: s).stepExact(600);
      return s;
    }

    final blind = play(checks: false);
    final checked = play(checks: true);
    expect(blind.failuresBy[FailureReason.dropped], greaterThan(0));
    expect(checked.failuresBy[FailureReason.dropped], 0);
    expect(checked.score, greaterThan(blind.score));
  });

  test('an edge answers a share of reads before they come in', () {
    final plain = board([
      ('gw', NodeType.gateway),
      ('svc', NodeType.service),
      ('db', NodeType.database),
    ], config: quiet);
    final edged = board([
      ('gw', NodeType.gateway),
      ('edge', NodeType.edge),
      ('svc', NodeType.service),
      ('db', NodeType.database),
    ], config: quiet);
    GameSimulation(state: plain).stepExact(1800);
    GameSimulation(state: edged).stepExact(1800);
    expect(edged.nodes['edge']!.lastServedAt, isNotNull);
    expect(edged.nodes['db']!.lastServedAt, isNotNull, reason: 'misses go on');
    expect(edged.score, greaterThan(0));
  });
}
