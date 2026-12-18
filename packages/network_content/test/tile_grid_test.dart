import 'package:test/test.dart';

import 'samples.dart';

import 'package:network_sim/entities.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/vec2.dart';

/// C11: the board is tiles. Every box sits on a tile's centre, one a tile.
void main() {
  const cfg = SimulationConfig();

  SimulationState started({bool strict = false}) {
    final s = SimulationState(seed: 1, strict: strict);
    for (final c in startingBoard()) {
      c.applyTo(s);
    }
    return s;
  }

  test('a point snaps to its tile centre, clamped at the top-left', () {
    expect((cfg.tile, cfg.tileColumns, cfg.tileRows), (48, 6, 8));
    expect(cfg.snapToTile(const Vec2(41, 41)), const Vec2(64, 64));
    expect(cfg.snapToTile(const Vec2(87.9, 135)), const Vec2(64, 112));
    expect(cfg.snapToTile(const Vec2(88, 136)), const Vec2(112, 160));
    expect(cfg.snapToTile(const Vec2(-500, 0)), const Vec2(64, 64));
    // Past the board's far edges the tiles carry on: the network spills.
    expect(cfg.snapToTile(const Vec2(500, 600)), const Vec2(496, 592));
    expect(SimulationConfig.fromJson({'tile': 32}).tile, 32);
  });

  test('a placement lands on its tile centre and pays', () {
    final s = started();
    final credits = s.credits;
    PlaceNode(
      1,
      id: 'api-2',
      type: NodeType.service,
      at: const Vec2(300, 410),
    ).applyTo(s);
    expect(s.nodes['api-2']!.position, const Vec2(304, 400));
    expect(s.credits, credits - s.placePrice(NodeType.service));
  });

  test('a taken tile places nothing and charges nothing', () {
    final s = started();
    final credits = s.credits;
    final gw = s.nodes['gw-1']!.position;
    PlaceNode(
      1,
      id: 'api-2',
      type: NodeType.service,
      at: gw + const Vec2(10, -10),
    ).applyTo(s);
    expect(s.nodes.containsKey('api-2'), isFalse);
    expect(s.credits, credits);
  });

  test('a taken tile throws on a strict replay', () {
    final s = started(strict: true);
    final gw = s.nodes['gw-1']!.position;
    expect(
      () =>
          PlaceNode(1, id: 'api-2', type: NodeType.service, at: gw).applyTo(s),
      throwsStateError,
    );
    expect(() => MoveNode(1, id: 'api-1', to: gw).applyTo(s), throwsStateError);
  });

  test('a move snaps, and a move onto a taken tile stays put', () {
    final s = started();
    MoveNode(1, id: 'db-1', to: const Vec2(250, 330)).applyTo(s);
    expect(s.nodes['db-1']!.position, const Vec2(256, 352));
    final api = s.nodes['api-1']!.position;
    MoveNode(2, id: 'db-1', to: api).applyTo(s);
    expect(s.nodes['db-1']!.position, const Vec2(256, 352));
  });

  test('new gateways open on free tile centres inside the board', () {
    final sim = GameSimulation.seeded(
      3,
      config: const SimulationConfig(firstNewGatewayWave: 1),
    );
    startingBoard().forEach(sim.submit);
    sim.stepExact(60 * 60 * 3);
    final doors = sim.state.gateways.toList();
    expect(doors.length, greaterThan(1));
    final tiles = <Vec2>{};
    for (final n in sim.state.nodes.values) {
      expect(cfg.snapToTile(n.position), n.position, reason: n.id);
      expect(tiles.add(n.position), isTrue, reason: '${n.id} shares a tile');
    }
    for (final g in doors.skip(1)) {
      expect(g.position.x, inInclusiveRange(cfg.boardLeft, cfg.boardRight));
      expect(g.position.y, inInclusiveRange(cfg.boardTop, cfg.boardBottom));
    }
  });

  test('every level\'s starting board puts each box on its own tile', () {
    for (final level in samples) {
      final s = SimulationState(seed: 1, config: level.config);
      final placed = <String>[];
      for (final c in level.board) {
        if (c is PlaceNode) placed.add(c.id);
        c.applyTo(s);
      }
      expect(
        s.nodes.keys.toSet(),
        placed.toSet(),
        reason: '${level.id}: a starting box lost its tile',
      );
    }
  });
}
