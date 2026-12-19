import 'dart:convert';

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

/// The server's entry: [replayGolden] after refusing a log that is not a
/// player's run of [l]. Throws [FormatException] with a short reason.
///
/// Refused: ticks out of order, [endTick] outside 0..[maxTicks], a log that
/// does not open with exactly the level's board, a free placement after it.
SimulationState verifyLevelRun(
  LevelData l,
  List<PlayerCommand> log,
  int endTick, {
  int maxTicks = 30000,
}) {
  if (endTick < 0 || endTick > maxTicks) {
    throw FormatException('endTick out of range: $endTick');
  }
  var last = 0;
  for (final c in log) {
    if (c.tick < last) throw FormatException('out of order at ${c.tick}');
    last = c.tick;
  }
  final n = l.board.length;
  if (log.length < n) throw const FormatException('board missing');
  for (var i = 0; i < n; i++) {
    if (jsonEncode(log[i].toJson()) != jsonEncode(l.board[i].toJson())) {
      throw FormatException('board differs at $i');
    }
  }
  for (final c in log.skip(n)) {
    if (c is PlaceNode && c.free) {
      throw FormatException('free box at ${c.tick}');
    }
  }
  return replayGolden(l, log, endTick);
}
