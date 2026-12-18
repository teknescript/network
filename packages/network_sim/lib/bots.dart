import 'entities.dart';
import 'game_simulation.dart';
import 'incidents.dart';
import 'objectives.dart';
import 'player_command.dart';
import 'simulation_config.dart';
import 'upgrades.dart';
import 'vec2.dart';

/// Scripted players, pure Dart, so a level can be proven winnable headlessly
/// and the same bot can run from the command line (tool/bot_harness.dart).

/// A run as the game starts it: its seed, its rules, its board.
GameSimulation startRun({
  required int seed,
  required SimulationConfig config,
  required Objective? goal,
  required List<PlayerCommand> board,
}) {
  final sim = GameSimulation.seeded(seed, config: config, goal: goal);
  board.forEach(sim.submit);
  return sim;
}

/// Plays until the run is won or lost, or [maxSeconds] pass. [each] runs
/// every half second of game time, about as often as a person reacts.
GameSimulation playRun(
  GameSimulation sim, {
  void Function(GameSimulation)? each,
  int maxSeconds = 600,
}) {
  while (!sim.isOver && sim.state.elapsedTime < maxSeconds) {
    sim.stepExact(30);
    each?.call(sim);
  }
  return sim;
}

/// What a sensible first-time player does: keep every box wired the way
/// requests flow, buy the box the board needs most when the credits are
/// there, boost what is struggling, restart what crashed, and keep storage
/// close to the workers. Never spends Cycles.
///
/// [submit] takes the moves instead of the simulation, for a driver that plays
/// them through the screen.
void competent(GameSimulation sim, {void Function(PlayerCommand)? submit}) {
  final s = sim.state;
  // Boxes are bought in Plan (F-6), at their plain price: the first purchase
  // of a turn pauses into Plan, and the turn ends with "Run wave".
  var planned = s.planning;
  void send(PlayerCommand c) {
    if (c is PlaceNode && !planned) {
      planned = true;
      (submit ?? sim.submit)(EnterPlan(s.tick));
    }
    (submit ?? sim.submit)(c);
  }

  final cfg = s.config;
  int t() => s.tick;
  String con() => s.nextId('con');
  List<SimNode> of(NodeType type) =>
      s.nodes.values.where((n) => n.type == type).toList();
  SimNode? nearest(Vec2 at, NodeType type) {
    SimNode? best;
    for (final n in of(type)) {
      if (best == null ||
          n.position.distanceTo(at) < best.position.distanceTo(at)) {
        best = n;
      }
    }
    return best;
  }

  // Spots this turn's moves will fill. A driver sends the moves later, so the
  // board does not show them yet; two boxes on one spot is a drop the screen
  // refuses.
  final claimed = <Vec2>[];
  Vec2? claim(Vec2 near) {
    final at = _free(sim, near, also: claimed);
    if (at != null) claimed.add(at);
    return at;
  }

  // Credits this turn's purchases have spent: the board does not show them
  // yet either.
  var spent = 0;
  // Keep a wave of upkeep in hand: a box bought with the last credit is a
  // box the next bill takes back.
  bool canBuy(int price) => s.credits - spent - price >= s.upkeep;
  void buy(int price) => spent += price;
  bool sells(NodeType type) => cfg.shopTypes.contains(type);
  bool forSale(UpgradeId id) => cfg.upgradePool?.contains(id) ?? true;

  // Boxes bought this turn: a driver sends the moves later, so the board
  // does not know them yet, but their links are planned now.
  final bought = <String, (NodeType, bool)>{};
  (NodeType, bool)? typeOf(String id) {
    final n = s.nodes[id];
    if (n != null) return (n.type, n.isReplica);
    return bought[id];
  }

  void link(String from, String to) {
    if (from == to || s.areConnected(from, to)) return;
    if (s.nodes.containsKey(from) && s.nodes.containsKey(to)) {
      if (s.cannotConnect(from, to) != null) return;
    } else {
      final a = typeOf(from), b = typeOf(to);
      if (a == null || b == null) return;
      if (a.$1 == NodeType.database && b.$1 == NodeType.database) return;
      if (!canLink(a.$1, b.$1)) return;
    }
    send(ConnectNodes(t(), id: con(), fromId: from, toId: to));
  }

  Vec2 centroid(List<SimNode> nodes) {
    var x = 0.0, y = 0.0;
    for (final n in nodes) {
      x += n.position.x;
      y += n.position.y;
    }
    return Vec2(x / nodes.length, y / nodes.length);
  }

  // The hub every door goes through, once there are doors to balance: a
  // door wired straight to workers takes turns and cannot see which one is
  // free. Placed among the doors, so no door's road to it is long.
  final doors = of(NodeType.gateway);
  if (doors.length >= 2 &&
      of(NodeType.loadBalancer).isEmpty &&
      sells(NodeType.loadBalancer) &&
      canBuy(cfg.priceFor(NodeType.loadBalancer))) {
    final at = claim(centroid(doors));
    if (at != null) {
      buy(cfg.priceFor(NodeType.loadBalancer));
      final id = s.nextNodeId(NodeType.loadBalancer);
      bought[id] = (NodeType.loadBalancer, false);
      send(PlaceNode(t(), id: id, type: NodeType.loadBalancer, at: at));
      // Make before break: the hub reaches the workers and every door
      // reaches the hub before a door's old road is cut, so no request fails
      // for the seconds the rewiring takes.
      for (final svc in of(NodeType.service)) {
        link(id, svc.id);
      }
      for (final g in doors) {
        link(g.id, id);
      }
      for (final g in doors) {
        for (final cid in s.nodes[g.id]!.connectionIds.toList()) {
          if (s.connections[cid]!.other(g.id) != id) {
            send(RemoveConnection(t(), id: cid));
          }
        }
      }
    }
  }

  // Health checks on a hub as soon as it can afford them: a blind balancer
  // loses every request it sends to a dead box.
  for (final lb in of(NodeType.loadBalancer)) {
    if (lb.checksHealth) continue;
    if (!forSale(UpgradeId.healthChecks)) break;
    if (!canBuy(cfg.upgradePrice)) break;
    buy(cfg.upgradePrice);
    send(InstallUpgrade(t(), nodeId: lb.id, upgrade: UpgradeId.healthChecks));
  }

  // A rate limit on a door under attack, or about to be: junk is dropped
  // at the door instead of taking room everywhere.
  final threatened = s.pendingIncident?.incident.kind == IncidentKind.ddos
      ? s.pendingIncident!.nodeId
      : null;
  for (final g in doors) {
    if (g.limitsRate || !(g.underAttack || g.id == threatened)) continue;
    if (!forSale(UpgradeId.rateLimit) || !canBuy(cfg.upgradePrice)) break;
    buy(cfg.upgradePrice);
    send(InstallUpgrade(t(), nodeId: g.id, upgrade: UpgradeId.rateLimit));
  }

  // Storage about to go down with no other primary to answer: a second
  // database before the window opens, linked from every worker.
  final pending = s.pendingIncident;
  if (pending != null &&
      s.nodes[pending.nodeId]?.type == NodeType.database &&
      !s.nodes[pending.nodeId]!.isReplica &&
      of(NodeType.database).where((d) => !d.isReplica).length < 2 &&
      sells(NodeType.database) &&
      canBuy(cfg.priceFor(NodeType.database))) {
    final at = claim(
      of(NodeType.service).firstOrNull?.position ?? const Vec2(190, 250),
    );
    if (at != null) {
      buy(cfg.priceFor(NodeType.database));
      final id = s.nextNodeId(NodeType.database);
      bought[id] = (NodeType.database, false);
      send(PlaceNode(t(), id: id, type: NodeType.database, at: at));
      for (final svc in of(NodeType.service)) {
        link(svc.id, id);
      }
      for (final c in of(NodeType.cache)) {
        link(c.id, id);
      }
    }
  }

  // Credits to spare: one upgrade a turn on the box under the most
  // pressure, whatever is for sale for it. Throughput first.
  if (s.credits - spent >= cfg.upgradePrice * 3 + s.upkeep) {
    final candidates =
        s.nodes.values.where((n) => n.type != NodeType.gateway).toList()
          ..sort((a, b) => b.load.compareTo(a.load));
    for (final n in candidates) {
      final open =
          Upgrades.forScope(n.type)
              .where((u) => forSale(u.id) && !n.upgrades.contains(u.id))
              .toList()
            ..sort((a, b) => b.drainMultiplier.compareTo(a.drainMultiplier));
      if (open.isEmpty || n.load < 0.4) continue;
      buy(cfg.upgradePrice);
      send(InstallUpgrade(t(), nodeId: n.id, upgrade: open.first.id));
      break;
    }
  }

  // The box under the most pressure gets a sibling when the credits are
  // there. Storage first when it is the one filling up; a cache answers
  // reads cheaper than a second database once it is for sale.
  // The bottleneck is the box with the longest wait behind it, in seconds:
  // a full slow box hurts more than a full fast one. A door counts only
  // once an edge could answer at it: a full door with nothing for sale
  // behind it is a full worker's fault.
  final busiest = s.nodes.values
      .where((n) => n.type != NodeType.gateway || sells(NodeType.edge))
      .fold<SimNode?>(
        null,
        (b, n) => b == null || n.backlog > b.backlog ? n : b,
      );
  if (busiest != null && (busiest.backlog >= 1.0 || busiest.load >= 0.7)) {
    NodeType want = busiest.type;
    if (busiest.type == NodeType.database &&
        sells(NodeType.cache) &&
        of(NodeType.cache).isEmpty &&
        cfg.writeShare <= 0.3) {
      want = NodeType.cache;
    }
    if (busiest.type == NodeType.database &&
        sells(NodeType.queue) &&
        of(NodeType.queue).isEmpty &&
        cfg.writeShare > 0.3) {
      want = NodeType.queue;
    }
    // A backed-up queue means storage behind it cannot drain: more
    // workers on the queue first, then a second primary for the writes.
    if (busiest.type == NodeType.queue) {
      if (forSale(UpgradeId.moreWorkers) &&
          !busiest.upgrades.contains(UpgradeId.moreWorkers) &&
          canBuy(cfg.upgradePrice)) {
        buy(cfg.upgradePrice);
        send(
          InstallUpgrade(
            t(),
            nodeId: busiest.id,
            upgrade: UpgradeId.moreWorkers,
          ),
        );
      }
      want = NodeType.database;
    }
    if (busiest.type == NodeType.gateway) {
      // A door is full: an edge after it answers reads before they enter,
      // once edges are for sale. Else a worker for it.
      final fed = s.outgoing(busiest.id).any((n) => n.type == NodeType.edge);
      want = sells(NodeType.edge) && !fed ? NodeType.edge : NodeType.service;
    }
    // Reads dominate: a replica takes them off the primary. Writes
    // dominate: a second primary shares them.
    final replica = want == NodeType.database && cfg.writeShare <= 0.3;
    final primary = busiest.primaryId ?? busiest.id;
    final price = cfg.priceFor(want, replica: replica);
    if (sells(want) && canBuy(price)) {
      final anchor = switch (want) {
        NodeType.service =>
          of(NodeType.loadBalancer).firstOrNull ?? doors.firstOrNull,
        NodeType.cache ||
        NodeType.database ||
        NodeType.queue => of(NodeType.service).firstOrNull,
        _ => busiest,
      };
      final at = claim(anchor?.position ?? const Vec2(190, 250));
      if (at != null) {
        buy(price);
        final id = s.nextNodeId(want);
        bought[id] = (want, replica);
        send(
          PlaceNode(
            t(),
            id: id,
            type: want,
            at: at,
            primaryId: replica ? primary : null,
          ),
        );
        switch (want) {
          case NodeType.service:
            final hub = of(NodeType.loadBalancer).firstOrNull;
            if (hub != null) {
              link(hub.id, id);
            } else {
              for (final g in doors) {
                link(g.id, id);
              }
            }
            for (final c in of(NodeType.cache)) {
              link(id, c.id);
            }
            if (of(NodeType.cache).isEmpty) {
              for (final db in of(NodeType.database)) {
                link(id, db.id);
              }
            } else {
              for (final db in of(
                NodeType.database,
              ).where((d) => !d.isReplica)) {
                link(id, db.id);
              }
            }
          case NodeType.cache:
            for (final svc in of(NodeType.service)) {
              link(svc.id, id);
            }
            for (final db in of(NodeType.database)) {
              link(id, db.id);
            }
          case NodeType.database:
            for (final svc in of(NodeType.service)) {
              link(svc.id, id);
            }
            for (final c in of(NodeType.cache)) {
              link(c.id, id);
            }
            if (!replica) {
              for (final q in of(NodeType.queue)) {
                link(q.id, id);
              }
            }
          case NodeType.queue:
            for (final svc in of(NodeType.service)) {
              link(svc.id, id);
            }
            for (final db in of(NodeType.database).where((d) => !d.isReplica)) {
              link(id, db.id);
            }
          case NodeType.edge:
            // Between the door and what it fed: make before break.
            final fed = s.outgoing(busiest.id).toList();
            link(busiest.id, id);
            for (final n in fed) {
              link(id, n.id);
            }
            for (final cid in s.nodes[busiest.id]!.connectionIds.toList()) {
              final c = s.connections[cid]!;
              if (c.fromId == busiest.id && c.toId != id) {
                send(RemoveConnection(t(), id: cid));
              }
            }
          case _:
            break;
        }
      }
    }
  }

  // Every door reaches a worker, every worker reaches storage.
  final hub = of(NodeType.loadBalancer).firstOrNull;
  if (hub != null) {
    for (final svc in of(NodeType.service)) {
      link(hub.id, svc.id);
    }
  }
  for (final g in doors) {
    if (s.unlinkedGateways().contains(g.id)) {
      if (hub != null) {
        link(g.id, hub.id);
      } else {
        for (final svc in of(NodeType.service)) {
          link(g.id, svc.id);
        }
      }
    }
  }
  for (final svc in of(NodeType.service)) {
    final reaches = of(NodeType.database)
        .any((db) => s.findPath(svc.id, db.id) != null);
    if (!reaches) {
      final db = nearest(svc.position, NodeType.database);
      if (db != null) link(svc.id, db.id);
    }
  }
  for (final c in of(NodeType.cache)) {
    if (!of(NodeType.database).any((db) => s.findPath(c.id, db.id) != null)) {
      final db = nearest(c.position, NodeType.database);
      if (db != null) link(c.id, db.id);
    }
  }

  // Storage far from every worker costs requests to timeouts.
  for (final db in of(NodeType.database)) {
    final svc = nearest(db.position, NodeType.service);
    if (svc != null && db.position.distanceTo(svc.position) > 200) {
      final to = claim(Vec2(svc.position.x, svc.position.y + 96));
      if (to != null &&
          to.distanceTo(svc.position) < db.position.distanceTo(svc.position)) {
        send(MoveNode(t(), id: db.id, to: to));
      }
    }
  }

  // Scale up a box nearing full, not only one already red: a full queue
  // turns visitors away, so the moment to act is before it fills.
  // A known hole is patched and a leak restarted as soon as they show:
  // hazards only hit a box with a sibling, which covers the seconds off.
  for (final n in s.nodes.values.toList()) {
    if (n.isCrashed) {
      send(RebootTap(t(), id: n.id));
    } else if (whyNot(s, Verb.patch, n.id) == null) {
      send(Patch(t(), id: n.id));
    } else if (n.leaking && whyNot(s, Verb.restart, n.id) == null) {
      send(Restart(t(), id: n.id));
    } else if ((n.load >= 0.8 ||
            n.status == NodeStatus.warning ||
            n.status == NodeStatus.critical) &&
        s.elapsedTime >= n.boostReadyAt) {
      send(BoostNode(t(), id: n.id));
    }
  }
  // Built in Plan (or started there, from the brief), or done in the
  // between-wave window (OK on the card): run the wave.
  if (planned || s.inLull) (submit ?? sim.submit)(RunWave(s.tick));
}

/// A person playing through the screen, as the on-screen driver
/// (`integration_test/playthrough_test.dart`) does: look at the board, decide
/// what [competent] would, boost a box nearing full, then make the moves one
/// at a time while the clock runs. Each move costs the taps it takes on
/// screen, 300 ms a tap; the upgrade picker pauses the run, so the taps made
/// inside it are free. The headless [competent] player moves instantly,
/// which hides levels a person loses for lack of time.
///
/// It patches a CVE and restarts a leak the moment it sees one.
///
/// Human limits: a reaction every 500 ms of game time ([playRun]), 300 ms a
/// tap, and never a Cycle spent. It builds in Plan, as [competent] does:
/// two taps to pause into it, then its moves there cost no game time, as a
/// person laying out boxes with the clock stopped.
void human(GameSimulation sim) {
  final s = sim.state;
  if (sim.isOver) return;
  final moves = <PlayerCommand>[];
  competent(sim, submit: moves.add);
  // The box in trouble first, then building.
  int urgency(PlayerCommand c) => switch (c) {
    BoostNode() || RebootTap() || Patch() || Restart() => 0,
    _ => 1,
  };
  for (var u = 0; u < 2; u++) {
    for (final move in moves.where((m) => urgency(m) == u)) {
      if (sim.isOver) return;
      // In the between-wave window the clock stands still: taps are free,
      // and stepping would close the window before the move.
      if (!s.inLull) sim.stepExact(_tapsFor(move) * tapTicks);
      if (sim.isOver) return;
      // Stamped when the last tap lands, so the log replays as played.
      sim.submit(PlayerCommand.fromJson({...move.toJson(), 'tick': s.tick})!);
    }
  }
  // The driver looks again 300 ms after its last move.
  sim.stepExact(tapTicks);
}

/// 300 ms, the on-screen driver's pause after every tap, at 60 steps a second.
const tapTicks = 18;

/// Taps a move costs on screen while the run is live.
int _tapsFor(PlayerCommand move) => switch (move) {
  ConnectNodes() ||
  BoostNode() ||
  RebootTap() ||
  Patch() ||
  Restart() => 2, // Select, then tap.
  InstallUpgrade() => 2, // Select, "Upgrade"; the picker pauses the run.
  PlaceNode() || RemoveConnection() => 3, // Deselect, then two taps.
  MoveNode() => 4, // Deselect and a 500 ms drag.
  EnterPlan() => 2, // Pause, then Plan. In Plan the clock stands still.
  _ => 1,
};

/// The free tile closest to [near], or null when the reachable board is
/// full. Starts below the goal bar and ends above the node bar, where a
/// finger can reach it on a 4.7" phone. One box a tile, as on screen.
Vec2? _free(GameSimulation sim, Vec2 near, {List<Vec2> also = const []}) {
  final s = sim.state;
  final cfg = s.config;
  Vec2? best;
  for (var row = 0; cfg.tileCentre(0, row).y <= 500; row++) {
    if (cfg.tileCentre(0, row).y < 92) continue;
    for (var column = 0; cfg.tileCentre(column, 0).x <= 340; column++) {
      final at = cfg.tileCentre(column, row);
      if (s.nodeOnTile(at) != null || also.contains(at)) continue;
      if (best == null || at.distanceTo(near) < best.distanceTo(near)) {
        best = at;
      }
    }
  }
  return best;
}
