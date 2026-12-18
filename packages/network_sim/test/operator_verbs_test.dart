import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_rules.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_frame.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/vec2.dart';
import 'package:network_sim/verify.dart';

/// F-4: repair, restart, patch, failover, tier up and clone as commands.
void main() {
  void step(SimulationState s, int ticks) {
    for (var i = 0; i < ticks; i++) {
      GameRules.step(s, GameSimulation.fixedDt);
    }
  }

  /// Set while [refused] builds its board: that board is a server replay.
  var strictBoard = false;

  /// The starting board, no traffic yet.
  SimulationState start({int credits = 500, List<NodeType>? shop}) {
    final s = SimulationState(
      seed: 3,
      strict: strictBoard,
      config: SimulationConfig(gatewayWarmup: 999, shop: shop),
    )..credits = credits;
    for (final c in startingBoard()) {
      c.applyTo(s);
    }
    return s;
  }

  /// [c] refused: on the board [make] builds as a strict replay, it throws.
  void refused(PlayerCommand Function() c, SimulationState Function() make) {
    strictBoard = true;
    final s = make();
    strictBoard = false;
    expect(s.strict, isTrue);
    expect(() => c().applyTo(s), throwsStateError);
  }

  /// [c] refused in a live game: nothing changes.
  void noOp(PlayerCommand c, SimulationState s) {
    final credits = s.credits;
    final health = {for (final n in s.nodes.values) n.id: n.health};
    final links = s.connections.keys.toSet();
    c.applyTo(s);
    expect(s.credits, credits);
    expect({for (final n in s.nodes.values) n.id: n.health}, health);
    expect(s.connections.keys.toSet(), links);
  }

  test('every verb round-trips its JSON tag', () {
    final all = <PlayerCommand>[
      const Repair(4, id: 'api-1'),
      const Restart(5, id: 'api-1'),
      const Patch(6, id: 'api-1'),
      const Failover(7, id: 'db-2'),
      const TierUp(8, id: 'api-1'),
      const Clone(9, fromId: 'api-1', id: 'api-2', at: Vec2(64, 88)),
    ];
    expect(all.map((c) => c.toJson()['type']), [
      'repair',
      'restart',
      'patch',
      'failover',
      'tierUp',
      'clone',
    ]);
    for (final c in all) {
      expect(PlayerCommand.fromJson(c.toJson())!.toJson(), c.toJson());
    }
  });

  group('repair', () {
    test('costs 15% of the price, rounded up, and heals to the ceiling', () {
      final s = start();
      final api = s.nodes['api-1']!..health = 40;
      // 15% of a 30c server is 4.5: 5. Of a 40c database, 6.
      expect(s.config.repairCost(NodeType.service), 5);
      expect(s.config.repairCost(NodeType.database), 6);
      expect(s.config.repairCost(NodeType.database, replica: true), 5);
      const Repair(0, id: 'api-1').applyTo(s);
      expect(api.health, api.healthCeiling);
      expect(s.credits, 495);
    });

    test('is refused at full health, when down, on a door, unpaid', () {
      refused(() => const Repair(0, id: 'api-1'), start);
      noOp(const Repair(0, id: 'api-1'), start());
      SimulationState down() =>
          start()..nodes['api-1']!.status = NodeStatus.crashed;
      refused(() => const Repair(0, id: 'api-1'), down);
      noOp(const Repair(0, id: 'api-1'), down());
      refused(
        () => const Repair(0, id: 'gw-1'),
        () => start()..nodes['gw-1']!.health = 10,
      );
      refused(
        () => const Repair(0, id: 'api-1'),
        () => start(credits: 4)..nodes['api-1']!.health = 10,
      );
    });
  });

  group('restart', () {
    test('free, 120 ticks offline, clears a leak', () {
      final s = start();
      final api = s.nodes['api-1']!..leaking = true;
      const Restart(0, id: 'api-1').applyTo(s);
      expect(s.credits, 500);
      expect(api.leaking, isFalse);
      expect(api.acceptsTraffic, isFalse);
      expect(api.patching, isFalse);
      step(s, 119);
      expect(api.acceptsTraffic, isFalse);
      step(s, 2);
      expect(api.acceptsTraffic, isTrue);
    });

    test('a crashed box is rebooted, not restarted; never twice', () {
      SimulationState down() =>
          start()..nodes['api-1']!.status = NodeStatus.crashed;
      refused(() => const Restart(0, id: 'api-1'), down);
      SimulationState offline() =>
          start()..nodes['api-1']!.maintenanceUntil = 5;
      refused(() => const Restart(0, id: 'api-1'), offline);
      refused(() => const Restart(0, id: 'gw-1'), start);
      // A crashed box still takes the old reboot tap.
      final s = down()..nodes['api-1']!.crashCooldown = 8;
      const RebootTap(0, id: 'api-1').applyTo(s);
      expect(s.nodes['api-1']!.crashCooldown, 7);
    });
  });

  group('patch', () {
    test('free, 180 ticks offline as patching, clears the CVE', () {
      final s = start();
      final api = s.nodes['api-1']!..cveDueTick = 700;
      const Patch(0, id: 'api-1').applyTo(s);
      expect(s.credits, 500);
      expect(
        (api.hasCve, api.patching, api.acceptsTraffic),
        (false, true, false),
      );
      expect(
        s.toFrame().nodes.firstWhere((n) => n.id == 'api-1').patching,
        isTrue,
      );
      step(s, 179);
      expect(api.patching, isTrue);
      step(s, 2);
      expect((api.patching, api.acceptsTraffic), (false, true));
      // The CVE never fired.
      step(s, 720);
      expect(api.queue.where((id) => s.packets[id]?.junk ?? false), isEmpty);
    });

    test('needs a CVE and a box that is up', () {
      refused(() => const Patch(0, id: 'api-1'), start);
      noOp(const Patch(0, id: 'api-1'), start());
      refused(
        () => const Patch(0, id: 'api-1'),
        () => start()
          ..nodes['api-1']!.cveDueTick = 700
          ..nodes['api-1']!.status = NodeStatus.crashed,
      );
    });
  });

  group('failover', () {
    SimulationState withReplicas() {
      final s = start();
      const Clone(0, fromId: 'db-1', id: 'db-2', at: Vec2(160, 380)).applyTo(s);
      const Clone(0, fromId: 'db-1', id: 'db-3', at: Vec2(220, 380)).applyTo(s);
      return s;
    }

    test('promotes a replica; the old primary and replicas follow it', () {
      final s = withReplicas();
      expect(s.nodes['db-2']!.primaryId, 'db-1');
      const Failover(0, id: 'db-2').applyTo(s);
      final promoted = s.nodes['db-2']!;
      expect(promoted.isReplica, isFalse);
      expect(promoted.serves(RequestKind.write), isTrue);
      expect(s.nodes['db-1']!.primaryId, 'db-2');
      expect(s.nodes['db-3']!.primaryId, 'db-2');
      expect(s.areConnected('db-1', 'db-2'), isTrue);
      expect(s.areConnected('db-3', 'db-2'), isTrue);
      expect(s.areConnected('db-3', 'db-1'), isFalse);
      // The worker that wrote to the old primary reaches the new one.
      expect(s.findPath('api-1', 'db-2'), ['api-1', 'db-2']);
      expect(s.cannotConnect('db-1', 'db-2'), 'Already connected');
    });

    test('only a live replica', () {
      refused(() => const Failover(0, id: 'db-1'), withReplicas);
      noOp(const Failover(0, id: 'db-1'), withReplicas());
      refused(
        () => const Failover(0, id: 'db-2'),
        () => withReplicas()..nodes['db-2']!.status = NodeStatus.crashed,
      );
      refused(() => const Failover(0, id: 'api-1'), withReplicas);
    });
  });

  group('tier up', () {
    test('T1 -> T2 -> T3 at 40c then 60c, 150% then 200%', () {
      final s = start();
      final api = s.nodes['api-1']!;
      expect((api.tier, api.capacity, api.effectiveDrain), (1, 16, 6.0));
      const TierUp(0, id: 'api-1').applyTo(s);
      expect((api.tier, api.capacity, api.effectiveDrain), (2, 24, 9.0));
      expect(s.credits, 460);
      const TierUp(0, id: 'api-1').applyTo(s);
      expect((api.tier, api.capacity, api.effectiveDrain), (3, 32, 12.0));
      expect(s.credits, 400);
      expect(s.toFrame().nodes.firstWhere((n) => n.id == 'api-1').tier, 3);
    });

    test('not past T3, not unpaid, not a door or monitoring', () {
      SimulationState top() => start()
        ..nodes['api-1']!.tier = 3
        ..nodes['api-1']!.tierPercent = 200;
      refused(() => const TierUp(0, id: 'api-1'), top);
      noOp(const TierUp(0, id: 'api-1'), top());
      refused(() => const TierUp(0, id: 'api-1'), () => start(credits: 39));
      refused(() => const TierUp(0, id: 'gw-1'), start);
      SimulationState watched() => start()
        ..addNode(
          SimNode(
            id: 'mon-1',
            type: NodeType.monitoring,
            position: const Vec2(400, 90),
            maxQueue: 0,
            drainRate: 0,
          ),
        );
      refused(() => const TierUp(0, id: 'mon-1'), watched);
    });
  });

  group('clone', () {
    test('copies a box with its links, in one command, at T1', () {
      final s = start();
      s.nodes['api-1']!.tier = 2;
      const Clone(
        0,
        fromId: 'api-1',
        id: 'api-2',
        at: Vec2(300, 240),
      ).applyTo(s);
      final api2 = s.nodes['api-2']!;
      expect(api2.type, NodeType.service);
      expect(api2.tier, 1);
      expect(s.findPath('gw-1', 'api-2'), ['gw-1', 'api-2']);
      expect(s.findPath('api-2', 'db-1'), ['api-2', 'db-1']);
      // In Run: the emergency price.
      expect(s.credits, 500 - s.placePrice(NodeType.service));
      expect(s.connections.keys, containsAll(['api-2-l0', 'api-2-l1']));
    });

    test('a database clone is a replica of its primary', () {
      final s = start();
      const Clone(0, fromId: 'db-1', id: 'db-2', at: Vec2(160, 380)).applyTo(s);
      expect(s.nodes['db-2']!.primaryId, 'db-1');
      expect(s.credits, 500 - s.placePrice(NodeType.database, replica: true));
      // A replica's clone copies the same primary.
      const Clone(0, fromId: 'db-2', id: 'db-3', at: Vec2(220, 380)).applyTo(s);
      expect(s.nodes['db-3']!.primaryId, 'db-1');
      expect(s.findPath('api-1', 'db-3'), ['api-1', 'db-3']);
    });

    test('not onto a taken tile, not a door, not off the shop', () {
      refused(
        () => const Clone(0, fromId: 'api-1', id: 'api-2', at: Vec2(120, 360)),
        start,
      );
      final s = start();
      const Clone(
        0,
        fromId: 'api-1',
        id: 'api-2',
        at: Vec2(120, 360),
      ).applyTo(s);
      expect(s.nodes.containsKey('api-2'), isFalse);
      refused(
        () => const Clone(0, fromId: 'gw-1', id: 'gw-2', at: Vec2(300, 90)),
        start,
      );
      refused(
        () => const Clone(0, fromId: 'api-1', id: 'api-2', at: Vec2(300, 240)),
        () => start(shop: const [NodeType.database]),
      );
    });
  });

  test('a run using all six verbs replays to the same verdict, strictly', () {
    const config = SimulationConfig(
      hazardsFromWave: 1,
      hazardEvery: 1,
      slaBp: 0,
    );
    final live = GameSimulation.seeded(11, config: config);
    startingBoard().forEach(live.submit);
    final s = live.state;
    void now(PlayerCommand Function(int t) c) => live.submit(c(s.tick));
    void until(bool Function() done) {
      for (var i = 0; i < 60 * 600 && !done(); i++) {
        live.stepExact(1);
      }
      expect(done(), isTrue);
    }

    // Spares, so hazards have a box to hit, bought in Plan.
    now((t) => EnterPlan(t));
    now(
      (t) => Clone(t, fromId: 'api-1', id: 'api-2', at: const Vec2(300, 240)),
    );
    now((t) => Clone(t, fromId: 'db-1', id: 'db-2', at: const Vec2(160, 380)));
    now((t) => RunWave(t));
    var leaks = 0, cves = 0, repairs = 0;
    until(() {
      for (final n in s.nodes.values) {
        if (whyNot(s, Verb.patch, n.id) == null) {
          now((t) => Patch(t, id: n.id));
          cves++;
        }
        if (n.leaking &&
            n.health < 90 &&
            whyNot(s, Verb.restart, n.id) == null) {
          if (whyNot(s, Verb.repair, n.id) == null &&
              s.credits >= s.config.repairCost(n.type, replica: n.isReplica)) {
            now((t) => Repair(t, id: n.id));
            repairs++;
          }
          now((t) => Restart(t, id: n.id));
          leaks++;
        }
      }
      return leaks > 0 && cves > 0 && repairs > 0 || !s.isRunning;
    });
    expect(s.isRunning, isTrue);
    until(() => s.credits >= 40 && whyNot(s, Verb.tierUp, 'api-1') == null);
    now((t) => TierUp(t, id: 'api-1'));
    until(() => whyNot(s, Verb.failover, 'db-2') == null);
    now((t) => Failover(t, id: 'db-2'));
    live.stepExact(60 * 10);

    final log = live.commandLog
        .map((c) => PlayerCommand.fromJson(c.toJson())!)
        .toList();
    expect(
      log.map((c) => c.toJson()['type']).toSet(),
      containsAll([
        'repair',
        'restart',
        'patch',
        'failover',
        'tierUp',
        'clone',
      ]),
    );
    final verdict = verifyRun(
      seed: 11,
      config: config,
      log: log,
      endTick: s.tick,
    );
    expect(
      (verdict.rankedPoints, verdict.points, verdict.wave, verdict.over),
      (s.rankedPoints, s.points, s.wave, !s.isRunning),
    );
    // An edited log, a patch with nothing to patch, is refused.
    final forged = [...log, Patch(s.tick, id: 'gw-1')];
    expect(
      () => verifyRun(seed: 11, config: config, log: forged, endTick: s.tick),
      throwsStateError,
    );
  });
}
