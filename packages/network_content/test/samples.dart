import 'package:network_content/level_data.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/objectives.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/vec2.dart';

/// Hand-made, copied from the old game's Region 1 "Too busy" (text dropped).
final tooBusy = LevelData(
  id: 'r1-02',
  chapter: 1,
  number: 2,
  seed: 2,
  config: const SimulationConfig(
    maxRetries: 0,
    startingCredits: 30,
    shop: [NodeType.service],
    baseSpawnInterval: 0.125,
    spawnIntervalDecay: 1,
    waveDuration: 600,
    firstNewGatewayWave: 99,
    errorGrace: 400,
  ),
  board: [
    ...startingBoard(),
    const PlaceNode(
      0,
      id: 'db-2',
      type: NodeType.database,
      at: Vec2(300, 400),
      free: true,
    ),
    const ConnectNodes(0, id: 'start-3', fromId: 'api-1', toId: 'db-2'),
  ],
  goal: const Served(400),
  bonus: const NoCrashes(),
);

/// Baked, copied from old Region 2 `c3-01` and `c3-03` (text dropped).
const _architect = SimulationConfig(
  baseSpawnInterval: 0.8806245660383749,
  spawnIntervalDecay: 0.9,
  packetSpeed: 140.0,
  errorGrace: 72,
  upgradePool: [],
  shop: [NodeType.service, NodeType.database],
);

final architect1 = LevelData(
  id: 'c3-01',
  chapter: 3,
  number: 12,
  seed: 3001,
  config: _architect,
  board: startingBoard(),
  goal: const AllOf([SurviveWaves(6), P95Under(7.0)]),
  bonus: const NoCrashes(),
  lesson: 'architect',
);

final architect3 = LevelData(
  id: 'c3-03',
  chapter: 3,
  number: 14,
  seed: 3003,
  config: _architect,
  board: startingBoard(),
  goal: const AllOf([SurviveWaves(6), P95Under(7.0)]),
  bonus: const MaxNodes(7),
  targetBp: 9500,
);

final samples = [tooBusy, architect1, architect3];
