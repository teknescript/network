import 'package:network_sim/bots.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/incidents.dart';
import 'package:network_sim/objectives.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/upgrades.dart';
import 'package:test/test.dart';

void main() {
  final configs = <String, SimulationConfig>{
    'default': const SimulationConfig(),
    'endless': SimulationConfig.endless,
    'scalars': const SimulationConfig(
      baseSpawnInterval: 0.8806245660383749,
      packetSpeed: 140,
      errorGrace: 72,
      slaBp: 9900,
      quietUntilLinked: true,
      easeBp: 8000,
    ),
    'lists': SimulationConfig(
      upgradePool: [UpgradeId.values.first],
      shop: [NodeType.service, NodeType.database],
      incidents: [
        Incident(IncidentKind.crash, wave: 2),
        Incident(IncidentKind.ddos, wave: 3, at: 4, warn: 2),
      ],
      tierUpPrices: [10, 20, 30],
      tierPercent: [100, 120],
      prices: {'service': 12},
      upkeep: {'database': 1},
    ),
    'empty lists': const SimulationConfig(upgradePool: [], shop: []),
  };

  test('default config emits nothing', () {
    expect(const SimulationConfig().toJson(), isEmpty);
  });

  for (final e in configs.entries) {
    test('${e.key}: fromJson(toJson) round-trips', () {
      final json = e.value.toJson();
      final back = SimulationConfig.fromJson(json);
      expect(back.toJson(), json);
      // Same rules, same run.
      String run(SimulationConfig c) {
        final sim = startRun(
          seed: 5,
          config: c,
          goal: const Served(30),
          board: startingBoard(),
        );
        playRun(sim, maxSeconds: 120);
        final s = sim.state;
        return '${s.status} ${s.score} ${s.tick} ${s.wave}';
      }

      expect(run(back), run(e.value));
    });
  }
}
