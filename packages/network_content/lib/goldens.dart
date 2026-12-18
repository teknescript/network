import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_state.dart';

import 'level_data.dart';

/// What a golden pins: the end state a level's run is judged by.
Map<String, Object> goldenVerdict(LevelData l, SimulationState s) => {
  'status': s.status.name,
  'score': s.score,
  'failed': s.droppedPackets,
  'tick': s.tick,
  'stars': l.starsFor(s),
};

/// Replays [log] the way the server does: commands applied by tick, strict.
SimulationState replayGolden(
  LevelData l,
  List<PlayerCommand> log,
  int endTick,
) => GameSimulation.replay(
  l.seed,
  log,
  untilTick: endTick,
  config: l.runConfig,
  goal: l.goal,
  strict: true,
).state;
