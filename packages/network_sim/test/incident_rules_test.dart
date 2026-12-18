import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/incidents.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/upgrades.dart';
import 'package:network_sim/vec2.dart';

import 'board.dart';

void main() {
  SimulationState run(
    IncidentKind kind, {
    int ticks = 60 * 25,
    List<(String, NodeType)>? spec,
  }) {
    final s = board(
      spec ??
          [
            ('gw', NodeType.gateway),
            ('svc', NodeType.service),
            ('db', NodeType.database),
          ],
      config: SimulationConfig(
        firstNewGatewayWave: 99,
        errorGrace: 1000000000, // The run must outlive the incident.
        incidents: [Incident(kind, wave: 1, at: 2, warn: 1)],
      ),
    );
    GameSimulation(state: s).stepExact(ticks);
    return s;
  }

  test('an incident is announced, then fires, and is logged', () {
    final s = board(
      [
        ('gw', NodeType.gateway),
        ('svc', NodeType.service),
        ('db', NodeType.database),
      ],
      config: const SimulationConfig(
        firstNewGatewayWave: 99,
        errorGrace: 1000000000,
        incidents: [Incident(IncidentKind.crash, wave: 1, at: 2, warn: 1)],
      ),
    );
    final sim = GameSimulation(state: s);
    sim.stepExact(60 * 2 + 1);
    expect(s.pendingIncident, isNotNull, reason: 'announced at 2 s');
    expect(s.pendingIncident!.nodeId, 'svc');
    sim.stepExact(62);
    expect(s.pendingIncident, isNull);
    expect(s.incidentLog, hasLength(1));
    expect(s.nodes['svc']!.isCrashed, isTrue);
  });

  test('a link cut removes one link of the target', () {
    final s = run(IncidentKind.linkCut, ticks: 60 * 4);
    expect(s.connections, hasLength(1));
  });

  test('maintenance takes a database offline, then brings it back whole', () {
    final s = run(IncidentKind.maintenance, ticks: 60 * 4);
    final db = s.nodes['db']!;
    expect(db.inMaintenance, isTrue);
    expect(db.acceptsTraffic, isFalse);
    GameSimulation(state: s).stepExact((Incident.duration * 60).round() + 1);
    expect(db.inMaintenance, isFalse);
    expect(db.health, 100);
  });

  test('a bad deploy halves a service for a while', () {
    final s = run(IncidentKind.badDeploy, ticks: 60 * 4);
    final svc = s.nodes['svc']!;
    final full = svc.drainRate;
    expect(svc.effectiveDrain, full / 2);
    GameSimulation(state: s).stepExact((Incident.duration * 60).round() + 1);
    expect(svc.effectiveDrain, full);
  });

  test('a slow dependency halves a database for a while', () {
    final s = run(IncidentKind.slowDependency, ticks: 60 * 4);
    expect(s.nodes['db']!.effectiveDrain, s.nodes['db']!.drainRate / 2);
  });

  test('a cache stampede empties the cache for a while', () {
    final s = run(
      IncidentKind.cacheStampede,
      ticks: 60 * 4,
      spec: [
        ('gw', NodeType.gateway),
        ('svc', NodeType.service),
        ('cache', NodeType.cache),
        ('db', NodeType.database),
      ],
    );
    final cache = s.nodes['cache']!;
    expect(cache.stampeded, isTrue);
    expect(cache.hitRate, 0);
    GameSimulation(state: s).stepExact((Incident.duration * 60).round() + 1);
    expect(cache.stampeded, isFalse);
    expect(cache.hitRate, greaterThan(0));
  });

  test('an attack floods a door with junk; a rate limit drops it free', () {
    SimulationState play({required bool limited}) {
      final s = board(
        [
          ('gw', NodeType.gateway),
          ('svc', NodeType.service),
          ('db', NodeType.database),
        ],
        config: const SimulationConfig(
          firstNewGatewayWave: 99,
          errorGrace: 1000000000,
          startingCredits: 100,
          incidents: [Incident(IncidentKind.ddos, wave: 1, at: 2, warn: 1)],
        ),
      );
      if (limited) {
        InstallUpgrade(
          0,
          nodeId: 'gw',
          upgrade: UpgradeId.rateLimit,
        ).applyTo(s);
      }
      GameSimulation(state: s).stepExact(60 * 20);
      return s;
    }

    final open = play(limited: false);
    final limited = play(limited: true);
    expect(open.nodes['gw']!.underAttack, isTrue);
    expect(
      open.packets.values.any((p) => p.junk) || open.rejections > 0,
      isTrue,
      reason: 'junk took room',
    );
    expect(limited.packets.values.any((p) => p.junk), isFalse);
    expect(limited.score, greaterThanOrEqualTo(open.score));
  });

  test('a run with incidents replays to the same board', () {
    SimulationState play() {
      // Two of each: a drawn incident never hits the only box of its kind.
      final s = board(
        [
          ('gw', NodeType.gateway),
          ('svc', NodeType.service),
          ('db', NodeType.database),
        ],
        config: const SimulationConfig(
          firstNewGatewayWave: 99,
          randomIncidentsFromWave: 1,
          randomIncidentEvery: 1,
        ),
      );
      s.addNode(
        SimNode(
          id: 'svc2',
          type: NodeType.service,
          position: const Vec2(100, 100),
          maxQueue: 16,
          drainRate: 6,
        ),
      );
      s.addNode(
        SimNode(
          id: 'db2',
          type: NodeType.database,
          position: const Vec2(200, 100),
          maxQueue: 12,
          drainRate: 4.5,
        ),
      );
      connect(s, 'gw', 'svc2');
      connect(s, 'svc2', 'db2');
      connect(s, 'svc', 'db2');
      GameSimulation(state: s).stepExact(60 * 70);
      return s;
    }

    final a = play(), b = play();
    expect(
      a.incidentLog.map((e) => '${e.incident.kind}@${e.atTime}'),
      b.incidentLog.map((e) => '${e.incident.kind}@${e.atTime}'),
    );
    expect(a.incidentLog, isNotEmpty);
    expect(a.score, b.score);
  });

  test('Endless draws an incident every three waves from wave 6', () {
    const c = SimulationConfig.endless;
    expect(c.randomIncidentsFromWave, 6);
    expect(c.randomIncidentEvery, 3);
  });

  test('a full link holds the next packet in the queue behind it', () {
    final s = board([
      ('gw', NodeType.gateway),
      ('svc', NodeType.service),
    ], config: const SimulationConfig(linkCapacity: 2));
    final gw = s.nodes['gw']!;
    for (var i = 0; i < 5; i++) {
      s.packets['p$i'] = Packet(
        id: 'p$i',
        originId: 'gw',
        destinationId: 'svc',
        serviceId: 'svc',
        path: const ['gw', 'svc'],
        timeoutBudget: 8,
      );
      gw.queue.add('p$i');
    }
    gw.drainCredit = 5;
    GameSimulation(state: s).stepExact(1);
    final onWire = s.packets.values.where((p) => !gw.queue.contains(p.id));
    expect(onWire.length, 2);
    expect(gw.queue.length, greaterThanOrEqualTo(3));
  });

  test('a wave below zero credits, then another, loses the newest box', () {
    final s = board(
      [
        ('gw', NodeType.gateway),
        ('svc', NodeType.service),
        ('db', NodeType.database),
      ],
      config: const SimulationConfig(
        firstNewGatewayWave: 99,
        startingCredits: 30,
        baseSpawnInterval: 100, // Nothing served: no income.
        errorGrace: 1000000000,
      ),
    );
    // Bought in Plan, at its plain price.
    const EnterPlan(0).applyTo(s);
    PlaceNode(
      0,
      id: 'api-2',
      type: NodeType.service,
      // Clear of the chain's tiles: a taken tile places nothing.
      at: const Vec2(300, 300),
    ).applyTo(s);
    const RunWave(0).applyTo(s);
    expect(s.credits, 0, reason: 'the box cost its price');
    final sim = GameSimulation(state: s);
    sim.stepExact(60 * 20 + 1); // Wave 2: first bill, now broke.
    expect(s.credits, lessThan(0));
    expect(s.brokeSinceWave, 2);
    expect(s.nodes.containsKey('api-2'), isTrue);
    sim.stepExact(60 * 20); // Wave 3: still broke, the newest box goes.
    expect(s.nodes.containsKey('api-2'), isFalse);
    expect(s.repossessed, ['api-2']);
  });

  test('serving earns a credit', () {
    final s = board([
      ('gw', NodeType.gateway),
      ('svc', NodeType.service),
      ('db', NodeType.database),
    ], config: const SimulationConfig(firstNewGatewayWave: 99));
    final start = s.credits;
    GameSimulation(state: s).stepExact(60 * 10);
    expect(s.score, greaterThan(0));
    expect(s.credits, start + s.score);
  });
}
