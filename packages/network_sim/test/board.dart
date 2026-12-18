import 'package:network_sim/entities.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/vec2.dart';

/// Test helper: a state with the given nodes wired in a chain.
SimulationState board(
  List<(String, NodeType)> spec, {
  int seed = 42,
  SimulationConfig config = const SimulationConfig(),
}) {
  final s = SimulationState(seed: seed, config: config);
  var x = 0.0;
  for (final (id, type) in spec) {
    s.addNode(
      SimNode(
        id: id,
        type: type,
        position: Vec2(x, 0),
        maxQueue: s.config.capacityFor(type),
        drainRate: s.config.drainRateFor(type),
      ),
    );
    x += 100;
  }
  for (var i = 0; i < spec.length - 1; i++) {
    s.addConnection(
      Connection(id: 'c$i', fromId: spec[i].$1, toId: spec[i + 1].$1),
    );
  }
  return s;
}

void connect(SimulationState s, String a, String b) =>
    s.addConnection(Connection(id: 'c_${a}_$b', fromId: a, toId: b));
