import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_rules.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/upgrades.dart';
import 'package:network_sim/vec2.dart';

import 'board.dart';

/// Every upgrade has to pay out AND charge. A gain with no measurable cost is
/// not a decision, so each test asserts both halves.
void main() {
  const dt = GameSimulation.fixedDt;
  const rich = SimulationConfig(startingCredits: 1000);

  SimNode db(SimulationState s) => s.nodes['db']!;

  SimulationState withUpgrade(UpgradeId id, {String on = 'db'}) {
    final s = board([
      ('gw', NodeType.gateway),
      ('svc', NodeType.service),
      ('db', NodeType.database),
    ], config: rich);
    InstallUpgrade(0, nodeId: on, upgrade: id).applyTo(s);
    return s;
  }

  test('two upgrades per box type, each with a gain and a cost', () {
    for (final type in NodeType.values) {
      // The 2.0 parts have no upgrades (tiers come with F-4).
      final none = type == NodeType.firewall || type == NodeType.monitoring;
      expect(
        Upgrades.forScope(type),
        hasLength(none ? 0 : 2),
        reason: type.name,
      );
    }
    for (final spec in Upgrades.all) {
      expect(spec.gain.$1, isNotEmpty, reason: '${spec.id} gain');
      expect(spec.cost.$1, isNotEmpty, reason: '${spec.id} cost');
      expect(spec.effect, isNotEmpty, reason: '${spec.id} effect sentence');
      final modifiesSomething =
          spec.drainMultiplier != 1.0 ||
          spec.capacityMultiplier != 1.0 ||
          spec.healthCeilingMultiplier != 1.0 ||
          spec.healthRegenMultiplier != 1.0 ||
          spec.timeoutMultiplier != 1.0 ||
          spec.cacheHitRate != 0.0 ||
          spec.edgeHitRate != 0.0 ||
          spec.breaksCircuit ||
          spec.checksHealth ||
          spec.limitsRate;
      expect(modifiesSomething, isTrue, reason: '${spec.id} changes nothing');
    }
  });

  test('every upgrade applies and reverts every stat its spec declares', () {
    for (final spec in Upgrades.all) {
      final s = board([
        ('gw', NodeType.gateway),
        ('edge', NodeType.edge),
        ('lb', NodeType.loadBalancer),
        ('svc', NodeType.service),
        ('cache', NodeType.cache),
        ('db', NodeType.database),
      ], config: rich);
      s.addNode(
        SimNode(
          id: 'queue',
          type: NodeType.queue,
          position: const Vec2(0, 100),
          maxQueue: 96,
          drainRate: 3,
        ),
      );
      final on = switch (spec.scope) {
        NodeType.gateway => 'gw',
        NodeType.edge => 'edge',
        NodeType.loadBalancer => 'lb',
        NodeType.service => 'svc',
        NodeType.cache => 'cache',
        NodeType.queue => 'queue',
        NodeType.database => 'db',
        NodeType.firewall || NodeType.monitoring => throw StateError(
          'no upgrade scopes ${spec.scope}',
        ),
      };
      final node = s.nodes[on]!;
      final base = (
        capacity: node.capacity,
        ceiling: node.healthCeiling,
        regen: node.healthRegenMultiplier,
        timeout: node.timeoutMultiplier,
        drain: node.effectiveDrain,
        cache: node.hitRate,
        edge: node.edgeHitRate,
      );
      final credits = s.credits;

      InstallUpgrade(0, nodeId: on, upgrade: spec.id).applyTo(s);
      expect(node.upgrades, [spec.id], reason: '${spec.id} did not install');
      expect(s.credits, credits - s.config.upgradePrice);

      final why = '${spec.id}';
      if (spec.capacityMultiplier != 1.0) {
        expect(node.capacity, isNot(base.capacity), reason: '$why capacity');
      }
      if (spec.healthCeilingMultiplier != 1.0) {
        expect(node.healthCeiling, isNot(base.ceiling), reason: '$why ceiling');
      }
      if (spec.timeoutMultiplier != 1.0) {
        expect(
          node.timeoutMultiplier,
          isNot(base.timeout),
          reason: '$why timeout',
        );
      }
      if (spec.drainMultiplier != 1.0) {
        expect(node.effectiveDrain, isNot(base.drain), reason: '$why drain');
      }
      if (spec.cacheHitRate != 0.0) {
        expect(node.hitRate, greaterThan(base.cache), reason: '$why cache');
      }
      if (spec.edgeHitRate != 0.0) {
        expect(node.edgeHitRate, greaterThan(base.edge), reason: '$why edge');
      }
      if (spec.breaksCircuit) expect(node.breaksCircuit, isTrue, reason: why);
      if (spec.checksHealth) expect(node.checksHealth, isTrue, reason: why);
      if (spec.limitsRate) expect(node.limitsRate, isTrue, reason: why);

      UninstallUpgrade(0, nodeId: on, upgrade: spec.id).applyTo(s);
      expect(node.upgrades, isEmpty, reason: '$why did not uninstall');
      expect(node.capacity, base.capacity, reason: '$why capacity reverts');
      expect(node.healthCeiling, base.ceiling, reason: '$why ceiling reverts');
      expect(node.timeoutMultiplier, base.timeout, reason: '$why timeout');
      expect(node.effectiveDrain, base.drain, reason: '$why drain reverts');
      expect(node.hitRate, base.cache, reason: '$why cache reverts');
      expect(node.edgeHitRate, base.edge, reason: '$why edge reverts');
      expect(
        s.credits,
        credits - s.config.upgradePrice + s.config.upgradePrice ~/ 2,
        reason: 'refund',
      );
    }
  });

  test('cycling install and remove cannot stack an upgrade', () {
    final s = withUpgrade(UpgradeId.dbIndex);
    final once = db(s).effectiveDrain;
    for (var i = 0; i < 20; i++) {
      UninstallUpgrade(i, nodeId: 'db', upgrade: UpgradeId.dbIndex).applyTo(s);
      InstallUpgrade(i, nodeId: 'db', upgrade: UpgradeId.dbIndex).applyTo(s);
    }
    expect(db(s).upgrades, [UpgradeId.dbIndex]);
    expect(db(s).effectiveDrain, once, reason: 'the gain does not compound');
  });

  test('an index trades queue room for drain rate', () {
    final plain = board([('gw', NodeType.gateway), ('db', NodeType.database)]);
    final upgraded = withUpgrade(UpgradeId.dbIndex);
    expect(db(upgraded).effectiveDrain, greaterThan(db(plain).effectiveDrain));
    expect(db(upgraded).capacity, lessThan(db(plain).capacity));
  });

  test('a circuit breaker sheds a stranded request instead of holding it', () {
    final s = board([
      ('gw', NodeType.gateway),
      ('svc', NodeType.service),
    ], config: rich);
    InstallUpgrade(
      0,
      nodeId: 'svc',
      upgrade: UpgradeId.circuitBreaker,
    ).applyTo(s);
    final svc = s.nodes['svc']!;

    // A request sitting on svc whose onward path no longer exists.
    s.packets['p'] = Packet(
      id: 'p',
      originId: 'gw',
      destinationId: 'gone',
      path: const ['svc', 'gone'],
      timeoutBudget: 10,
    );
    svc.queue.add('p');
    svc.drainCredit = 5;

    GameRules.step(s, dt);
    expect(s.packets.containsKey('p'), isFalse);
    expect(s.droppedPackets, greaterThan(0));
  });

  test('installing rejects the wrong node type and refuses duplicates', () {
    final s = withUpgrade(UpgradeId.dbIndex, on: 'svc');
    expect(s.nodes['svc']!.upgrades, isEmpty, reason: 'database-scoped');
    final credits = s.credits;
    InstallUpgrade(0, nodeId: 'db', upgrade: UpgradeId.dbIndex).applyTo(s);
    InstallUpgrade(0, nodeId: 'db', upgrade: UpgradeId.dbIndex).applyTo(s);
    expect(db(s).upgrades, [UpgradeId.dbIndex]);
    expect(s.credits, credits - s.config.upgradePrice, reason: 'paid once');
  });

  test('strict replay refuses an upgrade outside the pool or the budget', () {
    final poor = SimulationState(
      seed: 1,
      config: const SimulationConfig(startingCredits: 0),
      strict: true,
    );
    poor.addNode(
      SimNode(
        id: 'db',
        type: NodeType.database,
        position: Vec2.zero,
        maxQueue: 12,
        drainRate: 4.5,
      ),
    );
    expect(
      () => InstallUpgrade(
        0,
        nodeId: 'db',
        upgrade: UpgradeId.dbIndex,
      ).applyTo(poor),
      throwsStateError,
    );
    final locked = SimulationState(
      seed: 1,
      config: const SimulationConfig(
        startingCredits: 100,
        upgradePool: [UpgradeId.connectionPooling],
      ),
      strict: true,
    );
    locked.addNode(poor.nodes['db']!);
    expect(
      () => InstallUpgrade(
        0,
        nodeId: 'db',
        upgrade: UpgradeId.dbIndex,
      ).applyTo(locked),
      throwsStateError,
    );
  });

  test('an upgraded run still replays byte-identically', () {
    const log = <PlayerCommand>[
      PlaceNode(0, id: 'gw', type: NodeType.gateway, at: Vec2(80, 90)),
      PlaceNode(0, id: 'db', type: NodeType.database, at: Vec2(240, 240)),
      ConnectNodes(0, id: 'c0', fromId: 'gw', toId: 'db'),
      InstallUpgrade(120, nodeId: 'db', upgrade: UpgradeId.connectionPooling),
      InstallUpgrade(240, nodeId: 'db', upgrade: UpgradeId.dbIndex),
      UninstallUpgrade(600, nodeId: 'db', upgrade: UpgradeId.dbIndex),
    ];

    String fingerprint(SimulationState s) => [
      s.score,
      s.droppedPackets,
      s.tick,
      s.credits,
      for (final n in s.nodes.values)
        '${n.id}:${n.health.toStringAsFixed(6)}:${n.queue.length}:'
            '${n.upgrades.join(",")}',
    ].join('/');

    final a = GameSimulation.replay(31, log, untilTick: 1200, config: rich);
    final b = GameSimulation.replay(31, log, untilTick: 1200, config: rich);
    expect(fingerprint(a.state), fingerprint(b.state));
    expect(a.state.nodes['db']!.upgrades, [UpgradeId.connectionPooling]);
  });
}
