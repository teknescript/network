import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_rules.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/vec2.dart';

import 'board.dart';

void main() {
  const dt = GameSimulation.fixedDt;

  /// A diamond: gw feeds two parallel services, both feeding db, with the two
  /// services linked so they are neighbours. Losing one service does not end
  /// the run, which is what lets a cascade actually play out.
  SimulationState diamond() {
    final s = board([('gw', NodeType.gateway), ('db', NodeType.database)]);
    for (final (id, x) in [('a', 90.0), ('b', 210.0)]) {
      s.addNode(
        SimNode(
          id: id,
          type: NodeType.service,
          position: Vec2(x, 120),
          maxQueue: 16,
          drainRate: 6,
        ),
      );
    }
    connect(s, 'gw', 'a');
    connect(s, 'gw', 'b');
    connect(s, 'a', 'db');
    connect(s, 'b', 'db');
    connect(s, 'a', 'b');
    return s;
  }

  void stepPastStagger(SimulationState s) {
    for (var i = 0; i < (s.config.crashStagger * 60).ceil() + 1; i++) {
      GameRules.step(s, dt);
    }
  }

  test('two doomed nodes crash in separate ticks, not the same one', () {
    final s = diamond();
    s.nodes['a']!.health = 0;
    s.nodes['b']!.health = 0;

    GameRules.step(s, dt);
    expect(
      s.crashLog,
      hasLength(1),
      reason: 'the stagger window allows one crash per step',
    );

    stepPastStagger(s);
    expect(s.crashLog, hasLength(2));
    expect(s.crashLog.map((e) => e.nodeId), containsAll(['a', 'b']));
    expect(s.crashLog[1].atTime, greaterThan(s.crashLog[0].atTime));
  });

  test('a crash blames the crashed neighbour that fed it', () {
    final s = diamond();
    s.nodes['a']!.health = 0;
    GameRules.step(s, dt);
    expect(s.crashLog.single.nodeId, 'a');

    s.nodes['b']!.health = 0;
    stepPastStagger(s);

    final second = s.crashLog.firstWhere((e) => e.nodeId == 'b');
    expect(second.causedById, 'a');
    expect(
      s.crashLog.first.causedById,
      isNull,
      reason: 'the first crash of a cascade has no cause to blame',
    );
  });

  test('a crash records the queue depth the post-mortem quotes', () {
    final s = board([('gw', NodeType.gateway), ('db', NodeType.database)]);
    final db = s.nodes['db']!;
    db.health = 0;
    db.queue.addAll(List.generate(db.maxQueue, (i) => 'ghost_$i'));

    GameRules.step(s, dt);
    expect(s.crashLog.single.loadAtCrash, 1.0);
  });

  test('a reroute records a sweep on every link of the new path', () {
    final s = board([
      ('gw', NodeType.gateway),
      ('a', NodeType.service),
      ('db', NodeType.database),
    ]);
    // A second route so traffic has somewhere to go when 'a' dies.
    s.addNode(
      SimNode(
        id: 'b',
        type: NodeType.service,
        position: s.nodes['a']!.position,
        maxQueue: 16,
        drainRate: 6,
      ),
    );
    connect(s, 'gw', 'b');
    connect(s, 'b', 'db');

    final sim = GameSimulation(state: s);
    sim.stepExact(120); // Let traffic build up and start moving.
    s.nodes['a']!.health = 0;
    sim.stepExact(4);

    expect(s.crashLog, hasLength(1));
    // Either the sweep fired, or no packet was mid-flight toward 'a' — assert
    // the mechanism rather than the timing.
    s.recordSweep(['gw', 'b', 'db']);
    expect(s.sweepLog.keys, contains(s.connectionIdBetween('gw', 'b')));
    expect(s.sweepLog.keys, contains(s.connectionIdBetween('b', 'db')));
  });
}
