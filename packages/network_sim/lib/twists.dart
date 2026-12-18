import 'simulation_config.dart';

/// The twists a daily or a late level may carry: name, what it changes in
/// one line, and the rule. Order is fixed: reordering changes past days.
/// Twists a level may carry on top of its template: those that keep the
/// human-limit ceilings (wave length, door cadence), the template's hand,
/// and the level's D (a bigger spike or faster growth would be a harder
/// level wearing the curve's number).
const levelTwists = {
  'Long roads',
  'Fragile boxes',
  'Slow wires',
  'Strict promise',
  'Slow repairs',
  'Quick healing',
  'Bursty traffic',
  'Short notice',
  'Turbo scale-up',
  'Thin wires',
  'Tight budget',
};

const twists = <(String, String, SimulationConfig Function(SimulationConfig))>[
  ('Calm day', 'Nothing extra. Just the traffic.', _same),
  ('Spike day', 'Traffic spikes hit harder and last longer.', _spikes),
  ('Long roads', 'Requests travel slower and give up sooner.', _longRoads),
  ('Many doors', 'New doors open twice as often.', _manyDoors),
  ('Fragile boxes', 'Overloaded boxes lose health faster.', _fragile),
  ('Empty hands', 'You start with fewer credits.', _emptyHands),
  ('Rush hour', 'Traffic grows faster every wave.', _rush),
  ('Slow wires', 'Requests travel slower along every link.', _slowWires),
  ('Strict promise', 'Fewer failed requests allowed.', _strict),
  ('Long waves', 'Each wave lasts longer before the next card.', _longWaves),
  ('Short waves', 'Waves come quickly, and spikes with them.', _shortWaves),
  ('Slow repairs', 'Crashed boxes stay down longer.', _slowRepairs),
  ('Quick healing', 'Boxes recover from overload twice as fast.', _quickHeal),
  ('Bursty traffic', 'Requests arrive in uneven bursts.', _bursty),
  (
    'Short notice',
    'New doors send traffic after only 4 seconds.',
    _shortNotice,
  ),
  ('Full hands', 'You start with twice the credits.', _fullHands),
  ('Turbo scale-up', 'Scale up drains faster and recharges sooner.', _turbo),
  ('Early doors', 'New doors start opening from wave 1.', _earlyDoors),
  ('Chaos day', 'Something breaks every other wave.', _chaos),
  ('Thin wires', 'Every link carries fewer requests at once.', _thinWires),
  ('Tight budget', 'Boxes cost more to keep running.', _tightBudget),
];

SimulationConfig _same(SimulationConfig c) => c;
SimulationConfig _spikes(SimulationConfig c) =>
    c.copyWith(spikeMultiplier: 3.3, spikeDuration: 8);
SimulationConfig _longRoads(SimulationConfig c) =>
    c.copyWith(timeoutBudget: 8.5, packetSpeed: 130);
SimulationConfig _manyDoors(SimulationConfig c) =>
    c.copyWith(wavesPerNewGateway: 2);
SimulationConfig _fragile(SimulationConfig c) =>
    c.copyWith(overloadHealthDrain: 20);
SimulationConfig _emptyHands(SimulationConfig c) =>
    c.copyWith(startingCredits: c.startingCredits ~/ 2);
SimulationConfig _rush(SimulationConfig c) =>
    c.copyWith(spawnIntervalDecay: c.spawnIntervalDecay - 0.02);
SimulationConfig _slowWires(SimulationConfig c) => c.copyWith(packetSpeed: 120);
SimulationConfig _strict(SimulationConfig c) =>
    c.copyWith(slaBp: 9970, errorGrace: c.errorGrace * 5 ~/ 8);
SimulationConfig _longWaves(SimulationConfig c) => c.copyWith(waveDuration: 28);
SimulationConfig _shortWaves(SimulationConfig c) =>
    c.copyWith(waveDuration: 14, spikeLeadTime: 5);
SimulationConfig _slowRepairs(SimulationConfig c) =>
    c.copyWith(crashCooldown: 12, rebootPerTap: 0.5);
SimulationConfig _quickHeal(SimulationConfig c) => c.copyWith(healRate: 6);
SimulationConfig _bursty(SimulationConfig c) => c.copyWith(spawnJitter: 0.6);
SimulationConfig _shortNotice(SimulationConfig c) =>
    c.copyWith(gatewayWarmup: 4);
SimulationConfig _fullHands(SimulationConfig c) =>
    c.copyWith(startingCredits: c.startingCredits * 2);
SimulationConfig _turbo(SimulationConfig c) =>
    c.copyWith(boostMultiplier: 3, boostCooldown: 12);
SimulationConfig _earlyDoors(SimulationConfig c) =>
    c.copyWith(firstNewGatewayWave: 1);
SimulationConfig _chaos(SimulationConfig c) =>
    c.copyWith(randomIncidentsFromWave: 2, randomIncidentEvery: 2);
SimulationConfig _thinWires(SimulationConfig c) => c.copyWith(linkCapacity: 14);
SimulationConfig _tightBudget(SimulationConfig c) => c.copyWith(
  upkeep: {
    for (final e in SimulationConfig.defaultUpkeep.entries)
      e.key: (c.upkeep[e.key] ?? e.value) + 2,
  },
);
