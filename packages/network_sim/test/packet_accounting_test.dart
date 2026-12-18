import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/game_rules.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/vec2.dart';

import 'board.dart';

/// Every request that leaves the board has to leave a record. A packet that
/// simply stops existing is a scoreboard that does not add up, and — when its id
/// is left behind in a queue — a node charged health for work it is not holding.
void main() {
  const dt = GameSimulation.fixedDt;

  SimulationState chain() => board([
    ('gw', NodeType.gateway),
    ('svc', NodeType.service),
    ('db', NodeType.database),
  ]);

  void queue(SimulationState s, String nodeId, String id, List<String> path) {
    s.packets[id] = Packet(
      id: id,
      originId: path.first,
      destinationId: path.last,
      path: path,
      timeoutBudget: 10,
    );
    s.nodes[nodeId]!.queue.add(id);
  }

  test('removing a node counts what it destroys as dropped', () {
    final s = chain();
    queue(s, 'gw', 'p1', const ['gw', 'svc', 'db']);
    queue(s, 'svc', 'p2', const ['svc', 'db']);
    final before = s.droppedPackets;

    RemoveNode(0, id: 'db').applyTo(s);

    expect(s.packets, isEmpty, reason: 'both were routed through db');
    expect(
      s.droppedPackets,
      before + 2,
      reason: 'requests that vanish are dropped requests',
    );
  });

  test('removing a node clears its packets from other nodes queues', () {
    final s = chain();
    queue(s, 'gw', 'p1', const ['gw', 'svc', 'db']);

    RemoveNode(0, id: 'db').applyTo(s);

    expect(
      s.nodes['gw']!.queue,
      isEmpty,
      reason: 'a dead id left in a queue reports depth the node is not holding',
    );
    expect(s.nodes['gw']!.load, 0);
  });

  test('a phantom queue entry cannot burn a healthy node down', () {
    final s = chain();
    final gw = s.nodes['gw']!;
    // Fill the gateway past its overload threshold with requests that all die
    // with db, then take db away.
    for (var i = 0; i < gw.maxQueue; i++) {
      queue(s, 'gw', 'p$i', const ['gw', 'svc', 'db']);
    }
    RemoveNode(0, id: 'db').applyTo(s);
    final health = gw.health;

    for (var i = 0; i < 60; i++) {
      GameRules.step(s, dt);
    }
    expect(
      gw.health,
      health,
      reason: 'an empty queue is not overloaded, so nothing drains',
    );
  });

  test('a request with another road to its destination is rerouted', () {
    // gw -> a -> db and gw -> b -> db. A packet queued at gw heading down the
    // 'a' leg must take the 'b' leg when 'a' is removed, not be destroyed.
    final s = board([
      ('gw', NodeType.gateway),
      ('a', NodeType.service),
      ('db', NodeType.database),
    ]);
    s.addNode(
      SimNode(
        id: 'b',
        type: NodeType.service,
        position: const Vec2(100, 100),
        maxQueue: 16,
        drainRate: 6,
      ),
    );
    connect(s, 'gw', 'b');
    connect(s, 'b', 'db');
    queue(s, 'gw', 'p1', const ['gw', 'a', 'db']);
    final dropped = s.droppedPackets;
    s.sweepLog.clear();

    RemoveNode(0, id: 'a').applyTo(s);

    expect(s.packets.containsKey('p1'), isTrue, reason: 'it survives');
    expect(s.packets['p1']!.path, ['gw', 'b', 'db']);
    expect(s.packets['p1']!.hop, 0);
    expect(s.nodes['gw']!.queue, [
      'p1',
    ], reason: 'a queued request stays queued; only the road ahead changes');
    expect(s.droppedPackets, dropped, reason: 'nothing was lost');
    expect(
      s.sweepLog.keys,
      contains(s.connectionIdBetween('gw', 'b')),
      reason: 'the player is shown where it went',
    );
  });

  test('a request loses its destination and is still counted', () {
    final s = chain();
    queue(s, 'gw', 'p1', const ['gw', 'svc', 'db']);
    final dropped = s.droppedPackets;

    // db is the destination, so there is no other road to take.
    RemoveNode(0, id: 'db').applyTo(s);

    expect(s.packets, isEmpty);
    expect(s.droppedPackets, dropped + 1);
    expect(s.nodes['gw']!.queue, isEmpty);
  });

  test('a request already past the removed node is left alone', () {
    final s = chain();
    queue(s, 'svc', 'p1', const ['gw', 'svc', 'db']);
    s.packets['p1']!.hop = 1; // It has already left gw.
    final dropped = s.droppedPackets;

    RemoveNode(0, id: 'gw').applyTo(s);

    expect(s.packets['p1']!.path, ['gw', 'svc', 'db'], reason: 'untouched');
    expect(s.packets['p1']!.hop, 1);
    expect(s.droppedPackets, dropped);
  });

  test('a live run loses exactly what the removal destroyed', () {
    final s = chain();
    final sim = GameSimulation(state: s);
    sim.stepExact(900);
    expect(s.packets, isNotEmpty, reason: 'there is traffic to lose');

    final score = s.score;
    final dropped = s.droppedPackets;
    // Still needs the database: not a response already past it.
    final doomed = s.packets.values
        .where((p) => p.path.indexOf('db') >= p.hop)
        .length;

    sim.submit(RemoveNode(s.tick, id: 'db'));

    expect(s.score, score, reason: 'a removal serves nothing');
    expect(s.droppedPackets, dropped + doomed);
    // No queue anywhere still names a packet that no longer exists.
    for (final node in s.nodes.values) {
      for (final id in node.queue) {
        expect(s.packets.containsKey(id), isTrue, reason: '$id in ${node.id}');
      }
    }
  });
}
