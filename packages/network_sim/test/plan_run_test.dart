import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_rules.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/vec2.dart';
import 'package:network_sim/verify.dart';

/// F-6: the Plan and Run phases, the ghost test and the between-wave lull.
void main() {
  void step(SimulationState s, int ticks) {
    for (var i = 0; i < ticks; i++) {
      GameRules.step(s, GameSimulation.fixedDt);
    }
  }

  /// The starting board, no traffic, plenty of credits.
  SimulationState start({bool strict = false}) {
    final s = SimulationState(
      seed: 3,
      strict: strict,
      config: const SimulationConfig(gatewayWarmup: 999),
    )..credits = 500;
    for (final c in startingBoard()) {
      c.applyTo(s);
    }
    return s;
  }

  const cfg = SimulationConfig();
  final server = cfg.priceFor(NodeType.service);
  final emergency = (server * cfg.emergencyPercent + 99) ~/ 100;
  const spot = Vec2(300, 300);

  /// Everything the next tick depends on that a stray write could touch.
  String fingerprint(SimulationState s) =>
      '${s.tick}/${s.elapsedTime}/${s.credits}/${s.score}/'
      '${s.droppedPackets}/${s.wave}/${s.planning}/${s.spikeRemaining}/'
      '${s.packets.length}/${s.retries.length}/${s.crashLog.length}/'
      '${[for (final n in s.nodes.values) '${n.id}:${n.health}:${n.queue.length}:${n.lastFailureAt}:${n.spent}'].join('|')}';

  test('the phase commands round-trip their JSON tags', () {
    for (final c in const <PlayerCommand>[EnterPlan(4), RunWave(9)]) {
      expect(PlayerCommand.fromJson(c.toJson())!.toJson(), c.toJson());
    }
    expect(const EnterPlan(1).toJson()['type'], 'plan');
    expect(const RunWave(1).toJson()['type'], 'run');
  });

  test('Plan stops the clock; Run starts it again', () {
    final s = start();
    step(s, 10);
    const EnterPlan(10).applyTo(s);
    step(s, 100);
    expect((s.tick, s.planning), (10, true));
    const RunWave(10).applyTo(s);
    step(s, 5);
    expect((s.tick, s.planning), (15, false));
  });

  group('refunds', () {
    test('Plan: plain price, and all of it back with what was spent on '
        'the box (tier up)', () {
      final s = start();
      const EnterPlan(0).applyTo(s);
      PlaceNode(
        s.tick,
        id: 'api-2',
        type: NodeType.service,
        at: spot,
      ).applyTo(s);
      expect(s.credits, 500 - server);
      TierUp(s.tick, id: 'api-2').applyTo(s);
      expect(s.credits, 500 - server - cfg.tierUpPrices.first);
      RemoveNode(s.tick, id: 'api-2').applyTo(s);
      expect(s.credits, 500);
    });

    test('Plan: an older box comes back at its whole price', () {
      final s = start();
      PlaceNode(
        s.tick,
        id: 'api-2',
        type: NodeType.service,
        at: spot,
      ).applyTo(s);
      step(s, cfg.undoTicks);
      EnterPlan(s.tick).applyTo(s);
      final before = s.credits;
      RemoveNode(s.tick, id: 'api-2').applyTo(s);
      expect(s.credits - before, server);
    });

    test('Run: an emergency box costs x1.5, all back within the undo, '
        'half its price after', () {
      final s = start();
      expect(s.placePrice(NodeType.service), emergency);
      // Answered requests earn credits meanwhile: each refund is measured
      // on its own.
      int refund(String id) {
        final before = s.credits;
        RemoveNode(s.tick, id: id).applyTo(s);
        return s.credits - before;
      }

      PlaceNode(
        s.tick,
        id: 'api-2',
        type: NodeType.service,
        at: spot,
      ).applyTo(s);
      expect(s.credits, 500 - emergency);
      step(s, cfg.undoTicks - 1);
      expect(refund('api-2'), emergency);

      PlaceNode(
        s.tick,
        id: 'api-3',
        type: NodeType.service,
        at: spot,
      ).applyTo(s);
      step(s, cfg.undoTicks);
      expect(refund('api-3'), server ~/ 2);
    });

    test('the game\'s own boxes refund nothing', () {
      final s = start();
      const EnterPlan(0).applyTo(s);
      const RemoveNode(0, id: 'api-1').applyTo(s);
      expect(s.credits, 500);
    });
  });

  group('strict replay', () {
    test('refuses Plan twice, Run outside Plan, and a clock that ran in '
        'Plan', () {
      final s = start(strict: true);
      expect(() => const RunWave(0).applyTo(s), throwsStateError);
      const EnterPlan(0).applyTo(s);
      expect(() => const EnterPlan(0).applyTo(s), throwsStateError);
      expect(
        () => GameSimulation.replay(
          3,
          [
            ...startingBoard(),
            const EnterPlan(5),
            const PlaceNode(9, id: 'api-2', type: NodeType.service, at: spot),
          ],
          untilTick: 20,
          strict: true,
        ),
        throwsStateError,
      );
    });

    test('verifyRun reproduces a log with phase changes, refunds and '
        'surcharges exactly', () {
      const config = SimulationConfig(startingCredits: 400);
      final live = GameSimulation.seeded(11, config: config);
      startingBoard().forEach(live.submit);
      final s = live.state;
      void at(PlayerCommand Function(int t) c) => live.submit(c(s.tick));
      live.stepExact(300);
      at((t) => EnterPlan(t));
      at((t) => PlaceNode(t, id: 'api-2', type: NodeType.service, at: spot));
      at((t) => ConnectNodes(t, id: 'c1', fromId: 'gw-1', toId: 'api-2'));
      at((t) => ConnectNodes(t, id: 'c2', fromId: 'api-2', toId: 'db-1'));
      at((t) => PlaceNode(t, id: 'api-3', type: NodeType.service, at: spot2));
      at((t) => RemoveNode(t, id: 'api-3'));
      at((t) => RunWave(t));
      live.stepExact(600);
      at(
        (t) => PlaceNode(
          t,
          id: 'api-4',
          type: NodeType.service,
          at: const Vec2(400, 200),
        ),
      );
      live.stepExact(60);
      at((t) => RemoveNode(t, id: 'api-4'));
      live.stepExact(900);
      at((t) => EnterPlan(t));
      at((t) => RemoveNode(t, id: 'api-2'));
      at((t) => RunWave(t));
      live.stepExact(300);

      final rebuilt = GameSimulation.replay(
        11,
        live.commandLog,
        untilTick: s.tick,
        config: config,
        strict: true,
      ).state;
      expect(fingerprint(rebuilt), fingerprint(s));
      final verdict = verifyRun(
        seed: 11,
        config: config,
        log: live.commandLog,
        endTick: s.tick,
      );
      expect(
        (verdict.points, verdict.wave, verdict.tick),
        (s.points, s.wave, s.tick),
      );
    });
  });

  group('between-wave window (v19)', () {
    /// Steps until the window opens; the tick it opened on.
    int toWindow(SimulationState s) {
      while (!s.inLull) {
        step(s, 1);
      }
      return s.tick;
    }

    test('opens as every wave but the first begins and holds the clock '
        'until RunWave', () {
      final s = start();
      final at = toWindow(s);
      expect(s.wave, 2);
      expect(at, closeTo(cfg.waveDuration * 60, 1));
      step(s, 600);
      expect((s.tick, s.wave, s.inLull), (at, 2, true));
      RunWave(at).applyTo(s);
      step(s, 1);
      expect((s.tick, s.inLull), (at + 1, false));
      expect(toWindow(s), closeTo(cfg.waveDuration * 120, 1));
      expect(s.wave, 3);
    });

    test('no wall-clock time passes it, at any frame rate', () {
      for (final fps in [30, 60, 120]) {
        final sim = GameSimulation(state: start());
        final at = toWindow(sim.state);
        for (var i = 0; i < fps * 30; i++) {
          sim.update(1 / fps);
        }
        expect(sim.state.tick, at, reason: '$fps fps');
        sim.submit(RunWave(at));
        sim.update(1 / fps * 2.5);
        expect(sim.state.tick, greaterThan(at), reason: '$fps fps');
      }
    });

    test('Plan entered in the window stays frozen; Run wave leaves both', () {
      final s = start();
      final at = toWindow(s);
      EnterPlan(at).applyTo(s);
      final before = s.credits;
      PlaceNode(at, id: 'api-2', type: NodeType.service, at: spot).applyTo(s);
      expect(before - s.credits, server, reason: 'Plan price in the window');
      step(s, 100);
      expect(s.tick, at);
      RunWave(at).applyTo(s);
      expect((s.planning, s.inLull), (false, false));
      step(s, 3);
      expect(s.tick, at + 3);
    });

    test('strict replay refuses Run with the clock running and a command '
        'stamped past the window', () {
      final s = start(strict: true);
      expect(() => const RunWave(0).applyTo(s), throwsStateError);
      final at = toWindow(SimulationState(seed: 3, config: cfg));
      expect(
        () => GameSimulation.replay(
          3,
          [
            ...startingBoard(),
            PlaceNode(at + 5, id: 'api-2', type: NodeType.service, at: spot),
          ],
          untilTick: at + 10,
          strict: true,
        ),
        throwsStateError,
      );
    });

    test('a log that never sends RunWave replays to the window and stops '
        'there; the same log with it runs on', () {
      final live = GameSimulation.seeded(3);
      startingBoard().forEach(live.submit);
      while (!live.state.inLull) {
        live.update(1 / 60);
      }
      final at = live.state.tick;
      final held = GameSimulation.replay(
        3,
        live.commandLog,
        untilTick: at + 600,
        strict: true,
      ).state;
      expect((held.tick, held.inLull), (at, true));
      live.submit(RunWave(at));
      live.stepExact(120);
      final ran = GameSimulation.replay(
        3,
        live.commandLog,
        untilTick: at + 120,
        strict: true,
      ).state;
      expect(fingerprint(ran), fingerprint(live.state));
    });
  });

  group('ghost test', () {
    /// A run whose one worker cannot keep up with the spike.
    GameSimulation busy() {
      final sim = GameSimulation.seeded(
        5,
        config: const SimulationConfig(baseSpawnInterval: 0.08),
      );
      startingBoard().forEach(sim.submit);
      sim.stepExact(240);
      sim.submit(EnterPlan(sim.state.tick));
      sim.submit(
        PlaceNode(
          sim.state.tick,
          id: 'api-2',
          type: NodeType.service,
          at: spot,
        ),
      );
      return sim;
    }

    test('names the boxes that fail, with the tick each first does', () {
      final found = busy().ghostTest();
      expect(found, isNotEmpty);
      expect(found.map((f) => f.id), contains('api-1'));
      for (final f in found) {
        expect(f.tick, inInclusiveRange(1, GameSimulation.ghostTicks));
      }
      final ticks = [for (final f in found) f.tick];
      expect(ticks, [...ticks]..sort());
    });

    test('never touches the real run', () {
      final sim = busy(), twin = busy();
      final before = fingerprint(sim.state);
      final log = sim.commandLog.length;
      sim.ghostTest();
      expect(fingerprint(sim.state), before);
      expect(sim.commandLog.length, log);
      // The random stream too: both runs carry on alike.
      for (final g in [sim, twin]) {
        g.submit(RunWave(g.state.tick));
        g.stepExact(600);
      }
      expect(fingerprint(sim.state), fingerprint(twin.state));
    });
  });
}

const spot2 = Vec2(200, 120);
