import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_rules.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/level_generator.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/difficulty.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_frame.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/templates.dart';

import 'board.dart';

/// F-5: leak, CVE, patching and a lagging replica.
void main() {
  void step(SimulationState s, int ticks) {
    for (var i = 0; i < ticks; i++) {
      if (s.inLull) RunWave(s.tick).applyTo(s);
      GameRules.step(s, GameSimulation.fixedDt);
    }
  }

  group('leak', () {
    test('drains health while active and stops it healing', () {
      final s = board([('api', NodeType.service), ('db', NodeType.database)]);
      final api = s.nodes['api']!..leaking = true;
      step(s, 60);
      expect(api.health, closeTo(100 - s.config.leakDrain, 1e-6));
      expect(s.toFrame().nodes.firstWhere((n) => n.id == 'api').leaking, true);
      // An idle box heals; a leaking one does not.
      api.health = 50;
      s.nodes['db']!.health = 50;
      step(s, 60);
      expect(api.health, lessThan(50));
      expect(s.nodes['db']!.health, greaterThan(50));
    });

    test('a crash clears it, so it is never permanent', () {
      final s = board([
        ('api', NodeType.service),
      ], config: const SimulationConfig(slaBp: 0));
      final api = s.nodes['api']!..leaking = true;
      step(s, 60 * 40);
      expect(s.crashLog.map((c) => c.nodeId), contains('api'));
      expect(api.leaking, isFalse);
      step(s, 60 * 15);
      expect(api.status, NodeStatus.healthy);
      expect(api.leaking, isFalse);
    });
  });

  group('cve', () {
    test('counts down 12 seconds, then is exploited: junk floods the box', () {
      final s = board([('api', NodeType.service), ('db', NodeType.database)]);
      final api = s.nodes['api']!..cveDueTick = s.tick + s.config.cveTicks;
      expect(s.config.cveTicks, 720);
      SimulationFrame frame() => s.toFrame();
      double? left() =>
          frame().nodes.firstWhere((n) => n.id == 'api').cveSecondsLeft;
      expect(left(), closeTo(12, 1e-9));
      step(s, 719);
      expect(api.hasCve, isTrue);
      expect(api.queue, isEmpty);
      expect(left(), closeTo(1 / 60, 1e-9));
      step(s, 1);
      expect(api.hasCve, isFalse);
      expect(left(), isNull);
      // Every slot is attack junk (it starts draining the same step): real
      // requests are turned away until it drains, and none of it counts as
      // a failure.
      expect(api.queue.length, greaterThanOrEqualTo(api.capacity - 1));
      expect(api.queue.every((id) => s.packets[id]!.junk), isTrue);
      step(s, 30);
      expect(api.health, lessThan(100), reason: 'the flood overloads it');
      step(s, 60 * 6);
      expect(s.droppedPackets, 0);
      expect(api.queue, isEmpty);
    });

    test('spawns are seeded, halfway through a wave, on a spare box', () {
      const cfg = SimulationConfig(hazardsFromWave: 1, hazardEvery: 1);
      (String, bool, int?) draw(int seed) {
        final s = board(
          [
            ('gw', NodeType.gateway),
            ('api', NodeType.service),
            ('api2', NodeType.service),
            ('db', NodeType.database),
            ('lb', NodeType.loadBalancer),
          ],
          seed: seed,
          config: cfg,
        );
        step(s, (cfg.waveDuration / 2 * 60).round() - 2);
        expect(s.nodes.values.any((n) => n.leaking || n.hasCve), isFalse);
        step(s, 3);
        final hit = s.nodes.values.where((n) => n.leaking || n.hasCve);
        expect(hit, hasLength(1));
        final n = hit.single;
        // Never a door, never the only box of its kind.
        expect(n.type, NodeType.service);
        return (n.id, n.leaking, n.cveDueTick);
      }

      expect(draw(7), draw(7));
      final kinds = {for (var seed = 1; seed < 20; seed++) draw(seed).$2};
      expect(kinds, {true, false}, reason: 'both leaks and CVEs are drawn');
    });

    test('off by default; Endless and late chapters turn it on', () {
      expect(const SimulationConfig().hazardsFromWave, 0);
      expect(SimulationConfig.endless.hazardsFromWave, greaterThan(0));
      const curve = DifficultyCurve();
      expect(
        LevelGenerator.generate(
          curve,
          ChapterPlan.hazardsFrom - 1,
          1,
        ).config.hazardsFromWave,
        0,
      );
      expect(
        LevelGenerator.generate(
          curve,
          ChapterPlan.hazardsFrom,
          1,
        ).config.hazardsFromWave,
        greaterThan(0),
      );
      final json = SimulationConfig.fromJson({
        'hazardsFromWave': 4,
        'hazardEvery': 2,
        'leakDrain': 5,
        'cveTicks': 600,
      });
      expect(
        (json.hazardsFromWave, json.hazardEvery, json.leakDrain, json.cveTicks),
        (4, 2, 5.0, 600),
      );
    });
  });

  group('patching', () {
    test('is the offline window with its reason; both end together', () {
      final s = board([('api', NodeType.service)]);
      final api = s.nodes['api']!
        ..maintenanceUntil = 1
        ..patching = true;
      expect(api.acceptsTraffic, isFalse);
      final f = s.toFrame().nodes.single;
      expect((f.patching, f.inMaintenance), (true, true));
      step(s, 61);
      expect((api.patching, api.inMaintenance), (false, false));
      expect(api.acceptsTraffic, isTrue);
    });
  });

  group('lagging', () {
    test('a replica lags for replicaLag seconds after its primary writes', () {
      final s = board([('db', NodeType.database), ('r', NodeType.database)]);
      s.nodes['r']!.primaryId = 'db';
      SimulationFrame frame() => s.toFrame();
      expect(frame().nodes.firstWhere((n) => n.id == 'r').lagging, isFalse);
      s.nodes['db']!.lastWriteAt = s.elapsedTime;
      expect(frame().nodes.firstWhere((n) => n.id == 'r').lagging, isTrue);
      step(s, (s.config.replicaLag * 60).round() + 1);
      expect(frame().nodes.firstWhere((n) => n.id == 'r').lagging, isFalse);
    });
  });
}
