import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_state.dart';

import 'board.dart';

/// R3: a failed request is re-sent by its client after an exponential
/// backoff with seeded jitter. Retries are real load, so a failing box pulls
/// a storm onto itself; the cap keeps the storm finite; and because every
/// delay comes from the seeded RNG the whole thing replays byte for byte.
void main() {
  /// A board whose database can never keep up: one door firing fast into a
  /// database that drains almost nothing, so requests time out.
  GameSimulation drowning({SimulationConfig? config}) {
    final cfg = (config ?? const SimulationConfig()).copyWith(
      baseSpawnInterval: 0.2,
      spawnIntervalDecay: 1,
      timeoutBudget: 2,
      errorGrace: 1000000000,
      firstNewGatewayWave: 99,
    );
    final s = board([
      ('gw', NodeType.gateway),
      ('svc', NodeType.service),
      ('db', NodeType.database),
    ], config: cfg);
    s.nodes['db']!.queue.addAll(List.generate(18, (i) => 'ghost_$i'));
    return GameSimulation(state: s);
  }

  String fingerprint(SimulationState s) =>
      '${s.score}/${s.droppedPackets}/${s.retriesSent}/'
      '${s.retries.length}/${s.packets.length}/'
      '${s.elapsedTime.toStringAsFixed(6)}';

  test('retries happen, and the same seed gives the same storm', () {
    final a = drowning()..stepExact(1800);
    final b = drowning()..stepExact(1800);
    expect(a.state.retriesSent, greaterThan(0));
    expect(fingerprint(a.state), fingerprint(b.state));
  });

  test('a failing box amplifies its own load above 1x', () {
    final sim = drowning()..stepExact(1800);
    final s = sim.state;
    // Fresh requests the door created on its own schedule.
    final fresh =
        s.packets.values.where((p) => p.attempt == 0).length +
        s.score +
        s.droppedPackets -
        s.retriesSent;
    final amplification = (fresh + s.retriesSent) / fresh;
    expect(amplification, greaterThan(1.0));
  });

  test('no request is retried past the cap, and 0 turns retries off', () {
    final capped = drowning()..stepExact(1800);
    for (final p in capped.state.packets.values) {
      expect(p.attempt, lessThanOrEqualTo(capped.state.config.maxRetries));
    }
    for (final r in capped.state.retries) {
      expect(r.attempt, lessThanOrEqualTo(capped.state.config.maxRetries));
    }

    final off = drowning(config: const SimulationConfig(maxRetries: 0))
      ..stepExact(1800);
    expect(off.state.retriesSent, 0);
    expect(off.state.retries, isEmpty);
    expect(off.state.droppedPackets, greaterThan(0));
  });

  test('backoff doubles per attempt and jitter stays inside its band', () {
    final s = board([
      ('gw', NodeType.gateway),
      ('db', NodeType.database),
    ], config: const SimulationConfig(maxRetries: 3, retryJitter: 0.5));
    Packet lost(int attempt) => Packet(
      id: 'p$attempt',
      originId: 'gw',
      destinationId: 'db',
      path: ['gw', 'db'],
      timeoutBudget: 1,
      attempt: attempt,
    );
    for (var attempt = 0; attempt < 3; attempt++) {
      s.scheduleRetry(lost(attempt));
      final delay = s.retries.last.dueAt - s.elapsedTime;
      final nominal = s.config.retryBackoff * (1 << attempt);
      expect(delay, inInclusiveRange(nominal * 0.5, nominal * 1.5));
      expect(s.retries.last.attempt, attempt + 1);
    }
    s.scheduleRetry(lost(3));
    expect(s.retries.length, 3, reason: 'attempt 3 is the cap');
  });
}
