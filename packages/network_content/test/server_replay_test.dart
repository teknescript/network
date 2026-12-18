import 'package:test/test.dart';
import 'package:network_sim/bots.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/verify.dart';

/// The Phase 1 gate: the server's replay scores a run exactly as the phone
/// did. 1,000 bot runs across Endless and the Daily.
void main() {
  test('1,000 bot runs replay to the same verdict', () {
    var finished = 0;
    for (var i = 0; i < 1000; i++) {
      final daily = i % 2 != 0;
      final mode = daily ? 'daily' : 'endless';
      final date = daily ? 20261001 + i % 28 : null;
      final config = configFor(mode: mode, date: date);
      final goal = goalFor(mode: mode, date: date);
      final seed = daily ? date! * 10 : 1000 + i;

      final live = GameSimulation.seeded(seed, config: config, goal: goal);
      startingBoard().forEach(live.submit);
      // A bounded run: long enough for waves, cards and crashes.
      while (!live.isOver && live.state.tick < 60 * 150) {
        live.stepExact(30);
        if (!live.isOver) competent(live);
      }
      if (live.isOver) finished++;

      final verdict = verifyRun(
        seed: seed,
        config: config,
        goal: goal,
        log: live.commandLog
            .map((c) => PlayerCommand.fromJson(c.toJson())!)
            .toList(),
        endTick: live.state.tick,
      );
      final s = live.state;
      expect(
        (verdict.rankedPoints, verdict.points, verdict.wave, verdict.over),
        (s.rankedPoints, s.points, s.wave, !s.isRunning),
        reason: 'run $i ($mode, seed $seed)',
      );
    }
    // The gate means little if every run is still going at the cut-off.
    expect(finished, greaterThan(0));
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('a run ended from the pause card replays to the same end', () {
    final live = GameSimulation.seeded(3);
    startingBoard().forEach(live.submit);
    live.stepExact(900);
    live.submit(EndRun(live.state.tick));
    final verdict = verifyRun(
      seed: 3,
      config: live.state.config,
      log: live.commandLog,
      endTick: live.state.tick,
    );
    expect(verdict.over, isTrue);
    expect(verdict.rankedPoints, live.state.rankedPoints);
  });
}
