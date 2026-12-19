import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:network_content/goldens.dart';
import 'package:network_content/level_data.dart';
import 'package:network_sim/bots.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_frame.dart';
import 'package:network_sim/vec2.dart';
import 'package:network_sim/verify.dart' show rulesVersion;

/// How a finished run ended: what the server's replay will say, and the
/// payload a claim would carry. Nothing is sent anywhere in this PR.
class RunResult {
  const RunResult(this.verdict, this.claim);

  final Map<String, Object> verdict;
  final Map<String, Object?> claim;
}

class RunState {
  const RunState(
    this.frame, {
    this.planning = false,
    this.inLull = false,
    this.result,
  });

  final SimulationFrame frame;

  /// The clock is stopped: in Plan, or in the window between waves.
  final bool planning;
  final bool inLull;
  final RunResult? result;
}

/// One run of one level. Built the way the goldens build it (seed, run
/// config, goal, starting board), so its log replays on the server.
class RunCubit extends Cubit<RunState> {
  RunCubit(this.level, this.contentVersion)
    : sim = startRun(
        seed: level.seed,
        config: level.runConfig,
        goal: level.goal,
        board: level.board,
      ),
      super(const RunState(SimulationFrame.empty)) {
    _emit();
  }

  final LevelData level;
  final int contentVersion;
  final GameSimulation sim;

  /// A ticker's frame time; the simulation steps at its own fixed 60/s.
  void tick(double dt) {
    if (sim.isOver) return;
    sim.update(dt);
    _emit();
  }

  /// Every move below is checked first: the server replays strictly and
  /// refuses a log with a move the rules would refuse.
  void place(NodeType type, Vec2 at) {
    final s = sim.state;
    if (sim.isOver || !s.config.shopTypes.contains(type)) return;
    if (s.nodeOnTile(at) != null) return;
    if (s.credits < s.config.priceFor(type)) return;
    if (!s.planning) sim.submit(EnterPlan(s.tick));
    sim.submit(PlaceNode(s.tick, id: s.nextNodeId(type), type: type, at: at));
    _emit();
  }

  /// First tap selects a box, the second links it to the first.
  void tapNode(String id) {
    final s = sim.state;
    final from = sim.selectedNodeId;
    if (sim.isOver) return;
    if (from == null || from == id) {
      sim.selectedNodeId = from == id ? null : id;
    } else {
      sim.selectedNodeId = null;
      for (final (a, b) in [(from, id), (id, from)]) {
        if (s.cannotConnect(a, b) == null) {
          sim.submit(
            ConnectNodes(s.tick, id: s.nextId('con'), fromId: a, toId: b),
          );
          break;
        }
      }
    }
    _emit();
  }

  void remove(String id) {
    if (sim.isOver || !sim.state.nodes.containsKey(id)) return;
    sim.selectedNodeId = null;
    sim.submit(RemoveNode(sim.state.tick, id: id));
    _emit();
  }

  void runWave() {
    final s = sim.state;
    if (sim.isOver || !(s.planning || s.inLull)) return;
    sim.submit(RunWave(s.tick));
    _emit();
  }

  void end() {
    if (sim.isOver) return;
    sim.submit(EndRun(sim.state.tick));
    _emit();
  }

  /// The `competent` bot plays on to a verdict, in no real time.
  void botPlays() {
    sim.selectedNodeId = null;
    playRun(sim, each: (s) => s.isOver ? null : competent(s));
    _emit();
  }

  void _emit() {
    final s = sim.state;
    emit(
      RunState(
        s.toFrame(selectedNodeId: sim.selectedNodeId),
        planning: s.planning,
        inLull: s.inLull,
        result: sim.isOver ? (state.result ?? _result()) : null,
      ),
    );
  }

  RunResult _result() => RunResult(goldenVerdict(level, sim.state), {
    'mode': 'level',
    'levelId': level.id,
    'seed': level.seed,
    'log': [for (final c in sim.commandLog) c.toJson()],
    'endTick': sim.state.tick,
    'rulesVersion': rulesVersion,
    'contentVersion': contentVersion,
  });
}
