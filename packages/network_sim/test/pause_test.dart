import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_simulation.dart';

import 'board.dart';

void main() {
  test(
    'a paused simulation does not advance, and resuming does not catch up',
    () {
      final sim = GameSimulation(
        state: board([('gw', NodeType.gateway), ('svc', NodeType.service)]),
      );
      sim.update(1.0);
      final tickAtPause = sim.state.tick;
      expect(tickAtPause, greaterThan(0));

      sim.paused = true;
      for (var i = 0; i < 60; i++) {
        sim.update(GameSimulation.fixedDt);
      }
      expect(
        sim.state.tick,
        tickAtPause,
        reason: 'paused time does not advance',
      );

      // Resuming must not replay the pause: one frame in, one frame out.
      sim.paused = false;
      sim.update(GameSimulation.fixedDt);
      expect(sim.state.tick, tickAtPause + 1);
    },
  );

  test(
    'a long stall drops its backlog but an exact budget keeps its change',
    () {
      const dt = GameSimulation.fixedDt;

      final stalled = GameSimulation(
        state: board([('gw', NodeType.gateway), ('svc', NodeType.service)]),
      );
      // Far more than the cap: the backlog is dropped rather than caught up on.
      stalled.update(dt * 40);
      expect(stalled.state.tick, GameSimulation.maxStepsPerUpdate);
      stalled.update(dt);
      expect(
        stalled.state.tick,
        GameSimulation.maxStepsPerUpdate + 1,
        reason: 'the dropped backlog does not come back',
      );

      final exact = GameSimulation(
        state: board([('gw', NodeType.gateway), ('svc', NodeType.service)]),
      );
      // Exactly the cap plus half a tick: the half tick is change, not backlog.
      exact.update(dt * GameSimulation.maxStepsPerUpdate + dt / 2);
      expect(exact.state.tick, GameSimulation.maxStepsPerUpdate);
      exact.update(dt / 2);
      expect(
        exact.state.tick,
        GameSimulation.maxStepsPerUpdate + 1,
        reason: 'two half ticks make a whole one',
      );
    },
  );

  test('the run holds a post-mortem frame from the moment it ended', () {
    final s = board([('gw', NodeType.gateway), ('db', NodeType.database)]);
    s.wave = 2;
    s.elapsedTime = s.config.waveDuration;
    s.fail(FailureReason.noRoute, 1000);
    final sim = GameSimulation(state: s);

    sim.update(0.1);
    expect(sim.isOver, isTrue);
    final captured = sim.postMortem;
    expect(captured, isNotNull);
    expect(captured!.status, isNotNull);

    // Further updates must not overwrite the captured frame.
    sim.update(1.0);
    expect(sim.postMortem, same(captured));
  });
}
