import 'game_rules.dart';
import 'objectives.dart';
import 'player_command.dart';
import 'simulation_config.dart';
import 'simulation_frame.dart';
import 'simulation_state.dart';

/// Fixed-timestep driver. The simulation always advances in 1/60s increments
/// regardless of device frame rate, so the same seed and the same player inputs
/// always produce the same run.
class GameSimulation {
  static const double fixedDt = 1 / 60;

  /// Guard against the spiral of death after a long stall (app backgrounded,
  /// GC pause): drop the backlog rather than trying to catch up.
  static const int maxStepsPerUpdate = 8;

  /// Plan's ghost test runs this many ticks: 5 s of the wave's peak.
  static const int ghostTicks = 300;

  final SimulationState state;
  final void Function(SimulationFrame frame)? onFrame;

  /// Every board edit this run, in order. Seed plus this log replays the run.
  final List<PlayerCommand> commandLog = [];

  /// The frame held at the instant the run ended. The game-over screen draws
  /// this, so the loss stays diagnosable from the last legible frame.
  SimulationFrame? postMortem;

  /// The single owner of whether time advances. The ticker keeps running while
  /// paused — it just stops feeding the simulation — so pausing cannot leave the
  /// ticker and the board disagreeing about the run's state.
  bool paused = false;

  double _accumulator = 0;
  String? selectedNodeId;

  GameSimulation({required this.state, this.onFrame});

  factory GameSimulation.seeded(
    int seed, {
    SimulationConfig config = const SimulationConfig(),
    Objective? goal,
    void Function(SimulationFrame)? onFrame,
  }) => GameSimulation(
    state: SimulationState(seed: seed, config: config, goal: goal),
    onFrame: onFrame,
  );

  /// Lost or won: either way the clock stops.
  bool get isOver => !state.isRunning;

  /// Apply a player edit and record it. The only way the board should ever be
  /// mutated from outside the simulation.
  void submit(PlayerCommand command) {
    commandLog.add(command);
    command.applyTo(state);
  }

  /// Rebuild a run from its seed and command log, stopping after [untilTick]
  /// steps.
  ///
  /// Used both by "replay the failure" and by resuming a saved run:
  /// re-simulating is exact, and costs nothing to store compared with keeping
  /// frames or a serialised entity graph around. The log is carried over, so a
  /// resumed run keeps accumulating one history rather than starting a second.
  static GameSimulation replay(
    int seed,
    List<PlayerCommand> log, {
    required int untilTick,
    SimulationConfig config = const SimulationConfig(),
    Objective? goal,
    bool strict = false,
  }) {
    final sim = GameSimulation(
      state: SimulationState(
        seed: seed,
        config: config,
        goal: goal,
        strict: strict,
      ),
    );
    sim.commandLog.addAll(log);
    var next = 0;
    void apply() {
      final c = log[next++];
      // Plan and the between-wave window stop the clock, so everything done
      // in them carries the tick they began on. A later stamp means the
      // clock ran while it stood still.
      if (strict &&
          (sim.state.planning || sim.state.inLull) &&
          c.tick != sim.state.tick) {
        throw StateError('${c.toJson()['type']} at ${c.tick} in Plan');
      }
      c.applyTo(sim.state);
    }

    for (var tick = 0; tick < untilTick; tick++) {
      while (next < log.length && log[next].tick <= tick) {
        apply();
      }
      GameRules.step(sim.state, fixedDt);
    }
    // Commands made at the stopping tick itself happened before the next
    // step: the live run had them, so the rebuild must too.
    while (next < log.length && log[next].tick <= untilTick) {
      apply();
    }
    // Commands stamped past the stopping tick have not happened yet for this
    // rebuild, so they must not linger in the log as if they had.
    sim.commandLog.removeWhere((c) => c.tick > untilTick);
    return sim;
  }

  void update(double realDeltaTime) {
    if (paused || isOver || state.planning || state.inLull) {
      // Drop whatever accumulated while stopped: resuming must not fast-forward
      // through the time the player spent thinking.
      _accumulator = 0;
      return;
    }
    _accumulator += realDeltaTime;
    var steps = 0;
    while (_accumulator >= fixedDt && steps < maxStepsPerUpdate) {
      _accumulator -= fixedDt;
      GameRules.step(state, fixedDt);
      steps++;
      // A wave ended: the rest of this frame's time is not the next wave's.
      if (state.inLull) _accumulator = 0;
    }
    // Only a real backlog is dropped. A budget that happened to land exactly on
    // the cap keeps its sub-tick remainder, so sustained load does not shave
    // time off the clock a fraction of a tick at a time.
    if (steps == maxStepsPerUpdate && _accumulator >= fixedDt) {
      _accumulator = 0;
    }
    // Building a frame is the expensive part of a step: only when something
    // will read it (the app renders from its own frame, see GameController).
    if (isOver || onFrame != null) {
      final frame = state.toFrame(selectedNodeId: selectedNodeId);
      if (isOver) postMortem ??= frame;
      onFrame?.call(frame);
    }
  }

  /// Plan's ghost test: the board as it stands, through [ticks] of the
  /// current wave's peak (its spike, started now), on a copy. Returns each
  /// box that failed a request or crashed, with the tick it first did,
  /// counted from the start of the test; earliest first.
  ///
  /// The copy is the run rebuilt from its seed and log, so it is exact and
  /// [state] is never touched. ponytail: costs a replay of the whole run so
  /// far; a deep copy of the state if a late-run test is ever too slow.
  List<({String id, int tick})> ghostTest({int ticks = ghostTicks}) {
    final copy = replay(
      state.seed,
      commandLog,
      untilTick: state.tick,
      config: state.config,
      goal: state.goal,
    ).state;
    copy.planning = false;
    copy.inLull = false;
    copy.spikeRemaining = copy.config.spikeDuration;
    final before = {for (final n in copy.nodes.values) n.id: n.lastFailureAt};
    final failed = <String, int>{};
    for (var t = 1; t <= ticks && copy.isRunning; t++) {
      GameRules.step(copy, fixedDt);
      for (final n in copy.nodes.values) {
        if (failed.containsKey(n.id)) continue;
        if (n.isCrashed || n.lastFailureAt != before[n.id]) failed[n.id] = t;
      }
    }
    return [for (final e in failed.entries) (id: e.key, tick: e.value)]..sort(
      (a, b) => a.tick != b.tick ? a.tick - b.tick : a.id.compareTo(b.id),
    );
  }

  /// Advance exactly [steps] fixed ticks. Tests and the bots use this so
  /// results never depend on wall-clock accumulation. A between-wave window
  /// is closed at once with a logged [RunWave], as the client's timer would
  /// (no tick passes in it either way); [GameRules.step] alone waits.
  void stepExact(int steps) {
    for (var i = 0; i < steps; i++) {
      if (state.inLull && !state.planning) submit(RunWave(state.tick));
      GameRules.step(state, fixedDt);
    }
  }
}
