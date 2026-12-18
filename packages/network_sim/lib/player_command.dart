import 'entities.dart';
import 'simulation_state.dart';
import 'upgrades.dart';
import 'vec2.dart';

/// One discrete thing the player did, stamped with the tick it happened on.
///
/// Every board edit goes through a command so the run is reproducible: seed plus
/// this log replays the run exactly, which is what "replay the failure" needs
/// now and what server-side score validation needs. Ids are recorded rather
/// than regenerated, so a replay cannot drift if id allocation ever changes.
sealed class PlayerCommand {
  const PlayerCommand(this.tick);

  final int tick;

  void applyTo(SimulationState state);

  /// Serialised so an unfinished run can be resumed after the app is killed.
  /// The discriminator is the command's own name, not its index, so reordering
  /// this file cannot turn a saved "place node" into a "remove node".
  Map<String, Object?> toJson();

  /// Returns null for a command this build does not recognise, so a run saved by
  /// a newer version degrades to "cannot continue" rather than replaying
  /// something it does not understand.
  static PlayerCommand? fromJson(Map<String, Object?> json) {
    final tick = (json['tick'] as num?)?.toInt() ?? 0;
    final id = json['nodeId'] as String? ?? json['id'] as String? ?? '';
    return switch (json['type'] as String?) {
      'place' => _placeCommand(json, tick, id),
      'connect' => ConnectNodes(
        tick,
        id: id,
        fromId: json['fromId'] as String,
        toId: json['toId'] as String,
      ),
      'remove' => RemoveNode(tick, id: id),
      'disconnect' => RemoveConnection(tick, id: id),
      'move' => MoveNode(
        tick,
        id: id,
        to: Vec2.fromJson((json['to'] as List).cast<Object?>()),
      ),
      'install' || 'uninstall' => _upgradeCommand(json, tick, id),
      'boost' => BoostNode(tick, id: id),
      'reboot' => RebootTap(tick, id: id),
      'repair' => Repair(tick, id: id),
      'restart' => Restart(tick, id: id),
      'patch' => Patch(tick, id: id),
      'failover' => Failover(tick, id: id),
      'tierUp' => TierUp(tick, id: id),
      'clone' => Clone(
        tick,
        fromId: json['fromId'] as String,
        id: id,
        at: Vec2.fromJson((json['at'] as List).cast<Object?>()),
      ),
      'plan' => EnterPlan(tick),
      'run' => RunWave(tick),
      'second' => SecondChance(tick),
      'end' => EndRun(tick),
      _ => null,
    };
  }

  /// An unknown node type refuses the log rather than guessing: a guessed
  /// type would rebuild a board the player never built.
  static PlayerCommand? _placeCommand(
    Map<String, Object?> json,
    int tick,
    String id,
  ) {
    final type = NodeType.values
        .where((t) => t.name == json['nodeType'])
        .firstOrNull;
    if (type == null) return null;
    return PlaceNode(
      tick,
      id: id,
      type: type,
      at: Vec2.fromJson((json['at'] as List).cast<Object?>()),
      free: json['free'] == true,
      primaryId: json['primary'] as String?,
    );
  }

  static PlayerCommand? _upgradeCommand(
    Map<String, Object?> json,
    int tick,
    String nodeId,
  ) {
    final upgrade = UpgradeId.values
        .where((u) => u.name == json['upgrade'])
        .firstOrNull;
    if (upgrade == null) return null;
    return json['type'] == 'install'
        ? InstallUpgrade(tick, nodeId: nodeId, upgrade: upgrade)
        : UninstallUpgrade(tick, nodeId: nodeId, upgrade: upgrade);
  }
}

/// Buys a box. Credits are spent here, inside the simulation, so a replay
/// reproduces the balance exactly. The UI checks the price is affordable
/// before submitting; a command always applies, so an old log can never
/// half-replay.
///
/// [at] snaps to its tile's centre. A tile holds one box: a placement on a
/// taken tile places and charges nothing (and throws on a strict replay).
class PlaceNode extends PlayerCommand {
  const PlaceNode(
    super.tick, {
    required this.id,
    required this.type,
    required this.at,
    this.free = false,
    this.primaryId,
  });

  final String id;
  final NodeType type;
  final Vec2 at;

  /// Placed by the game (the starting board), not bought.
  final bool free;

  /// A read replica of this database. Linked to it on placement.
  final String? primaryId;

  @override
  Map<String, Object?> toJson() => {
    'type': 'place',
    'tick': tick,
    'id': id,
    'nodeType': type.name,
    'at': at.toJson(),
    if (free) 'free': true,
    if (primaryId != null) 'primary': primaryId,
  };

  @override
  void applyTo(SimulationState state) {
    final config = state.config;
    final tile = config.snapToTile(at);
    // The same box again (a log that carries the starting board) is the same
    // board, not a clash.
    final taken = state.nodeOnTile(tile);
    if (taken != null && taken.id != id) {
      if (state.strict) throw StateError('tile $tile taken by ${taken.id}');
      return;
    }
    final replica = primaryId != null && state.nodes.containsKey(primaryId);
    final node = SimNode(
      id: id,
      type: type,
      position: tile,
      maxQueue: config.capacityFor(type, replica: replica),
      drainRate: config.drainRateFor(type, replica: replica),
    )..primaryId = replica ? primaryId : null;
    if (!free) {
      if (state.strict && !config.shopTypes.contains(type)) {
        throw StateError('${type.name} not for sale');
      }
      final price = state.placePrice(type, replica: replica);
      state.pay(price);
      node
        ..placedAt = state.elapsedTime
        ..placedTick = state.tick
        ..spent = price;
    }
    state.addNode(node);
    if (replica) {
      state.addConnection(
        Connection(id: '$id-primary', fromId: id, toId: primaryId!),
      );
    }
  }
}

/// Draws a link from [fromId] to [toId]: the way requests will flow.
class ConnectNodes extends PlayerCommand {
  const ConnectNodes(
    super.tick, {
    required this.id,
    required this.fromId,
    required this.toId,
  });

  final String id;
  final String fromId;
  final String toId;

  @override
  Map<String, Object?> toJson() => {
    'type': 'connect',
    'tick': tick,
    'id': id,
    'fromId': fromId,
    'toId': toId,
  };

  @override
  void applyTo(SimulationState state) =>
      state.addConnection(Connection(id: id, fromId: fromId, toId: toId));
}

/// Decommissions a box. Within [SimulationConfig.undoTicks] of buying it,
/// everything spent on it comes back (the undo, and Plan's "bought by
/// mistake"); after that its whole price in Plan, half of it in Run.
class RemoveNode extends PlayerCommand {
  const RemoveNode(super.tick, {required this.id});

  final String id;

  @override
  Map<String, Object?> toJson() => {'type': 'remove', 'tick': tick, 'id': id};

  @override
  void applyTo(SimulationState state) {
    final node = state.nodes[id];
    if (node?.placedTick case final placed?) {
      final price = state.config.priceFor(node!.type, replica: node.isReplica);
      state.credits += state.tick - placed < state.config.undoTicks
          ? node.spent
          : state.planning
          ? price
          : price ~/ 2;
    }
    state.removeNode(id);
  }
}

/// Deletes one link. Requests already on the wire finish crossing; requests
/// queued to cross it reroute at release time if another path exists and wait
/// otherwise — the same rule a crashed neighbour follows.
class RemoveConnection extends PlayerCommand {
  const RemoveConnection(super.tick, {required this.id});

  final String id;

  @override
  Map<String, Object?> toJson() => {
    'type': 'disconnect',
    'tick': tick,
    'id': id,
  };

  @override
  void applyTo(SimulationState state) => state.removeConnection(id);
}

/// Buys a modifier for one node. Recorded like any other edit so a replay
/// reproduces an upgraded run, and so score validation can check that the
/// upgrades claimed were ones the player had unlocked.
class InstallUpgrade extends PlayerCommand {
  const InstallUpgrade(
    super.tick, {
    required this.nodeId,
    required this.upgrade,
  });

  final String nodeId;
  final UpgradeId upgrade;

  @override
  Map<String, Object?> toJson() => {
    'type': 'install',
    'tick': tick,
    'nodeId': nodeId,
    'upgrade': upgrade.name,
  };

  @override
  void applyTo(SimulationState state) {
    final node = state.nodes[nodeId];
    if (node == null) return;
    if (node.type != Upgrades.byId(upgrade).scope) return;
    if (node.upgrades.contains(upgrade)) return;
    if (state.strict &&
        !(state.config.upgradePool?.contains(upgrade) ?? true)) {
      throw StateError('${upgrade.name} not for sale');
    }
    state.pay(state.config.upgradePrice);
    node.spent += state.config.upgradePrice;
    node.upgrades.add(upgrade);
    node.lastUpgradeAt = state.elapsedTime;
    // Capacity and routing preferences can both change, so cached paths and the
    // render frame are both stale.
    state.invalidatePaths();
  }
}

/// Removes a modifier. Half its price comes back.
class UninstallUpgrade extends PlayerCommand {
  const UninstallUpgrade(
    super.tick, {
    required this.nodeId,
    required this.upgrade,
  });

  final String nodeId;
  final UpgradeId upgrade;

  @override
  Map<String, Object?> toJson() => {
    'type': 'uninstall',
    'tick': tick,
    'nodeId': nodeId,
    'upgrade': upgrade.name,
  };

  @override
  void applyTo(SimulationState state) {
    final node = state.nodes[nodeId];
    if (node == null) return;
    if (!node.upgrades.remove(upgrade)) return;
    state.credits += state.config.upgradePrice ~/ 2;
    node.spent -= state.config.upgradePrice ~/ 2;
    // Losing capacity can leave a queue over its new limit; CapacityRules reads
    // the smaller number on the next tick and starts charging for it.
    state.invalidatePaths();
  }
}

/// Moves a box to the centre of [to]'s tile. A taken tile leaves it where
/// it was (and throws on a strict replay).
class MoveNode extends PlayerCommand {
  const MoveNode(super.tick, {required this.id, required this.to});

  final String id;
  final Vec2 to;

  @override
  Map<String, Object?> toJson() => {
    'type': 'move',
    'tick': tick,
    'id': id,
    'to': to.toJson(),
  };

  @override
  void applyTo(SimulationState state) {
    final node = state.nodes[id];
    if (node == null) {
      if (state.strict) throw StateError('move of $id');
      return;
    }
    final tile = state.config.snapToTile(to);
    final taken = state.nodeOnTile(tile);
    if (taken != null && taken.id != id) {
      if (state.strict) throw StateError('tile $tile taken by ${taken.id}');
      return;
    }
    node.position = tile;
    // Roads changed length: repaint, and drop paths timed on the old ones.
    state.invalidatePaths();
  }
}

/// Doubles a node's drain for a few seconds, then it must cool down. The
/// emergency scale-up: one tap, in the moment, on the node that is drowning.
class BoostNode extends PlayerCommand {
  const BoostNode(super.tick, {required this.id});

  final String id;

  @override
  Map<String, Object?> toJson() => {'type': 'boost', 'tick': tick, 'id': id};

  @override
  void applyTo(SimulationState state) {
    final node = state.nodes[id];
    final now = state.elapsedTime;
    if (node == null || !node.acceptsTraffic || now < node.boostReadyAt) {
      return;
    }
    node.boostUntil = now + state.config.boostDuration;
    state.boosts++;
    node.boostReadyAt = now + state.config.boostCooldown;
  }
}

/// One tap on a crashed node: restarting it by hand brings it back sooner.
class RebootTap extends PlayerCommand {
  const RebootTap(super.tick, {required this.id});

  final String id;

  @override
  Map<String, Object?> toJson() => {'type': 'reboot', 'tick': tick, 'id': id};

  @override
  void applyTo(SimulationState state) {
    final node = state.nodes[id];
    if (node == null || !node.isCrashed) return;
    node.crashCooldown -= state.config.rebootPerTap;
  }
}

/// The operator's verbs on one box (F-4). Each is legal or not by the box's
/// state alone; credits are checked where they are spent ([SimulationState.pay]).
enum Verb { repair, restart, patch, failover, tierUp, clone }

/// Null when [verb] may be done to [id] now; otherwise why not, in a plain
/// sentence. A command refused here throws on a strict replay and does
/// nothing otherwise; the screen offers only the verbs this allows.
String? whyNot(SimulationState s, Verb verb, String id) {
  final n = s.nodes[id];
  if (n == null) return 'No such box';
  final door = n.type == NodeType.gateway;
  final down = n.isCrashed || n.status == NodeStatus.recovering;
  final carries = !door && n.type != NodeType.monitoring;
  return switch (verb) {
    _ when door => 'Gateways are the users: nothing to do to them.',
    Verb.repair when down => 'It is down: tap it to restart it faster.',
    Verb.repair when n.health >= n.healthCeiling => 'Already at full health.',
    Verb.restart ||
    Verb.patch ||
    Verb.tierUp when !carries => 'Monitoring carries no traffic.',
    Verb.restart ||
    Verb.patch when down || n.inMaintenance => 'It is offline already.',
    Verb.patch when !n.hasCve => 'No known hole to patch.',
    Verb.failover when !n.isReplica => 'Only a replica can take over.',
    Verb.failover when !n.acceptsTraffic =>
      'It is offline: it cannot take over.',
    Verb.tierUp when n.tier >= s.config.tierPercent.length =>
      'Already top tier.',
    Verb.tierUp when down => 'It is down: wait for it to come back.',
    Verb.clone when !s.config.shopTypes.contains(n.type) =>
      'Not for sale in this level.',
    _ => null,
  };
}

/// Applies [verb] to [id] if [whyNot] allows it: throws on a strict replay
/// when it does not, so an edited log cannot rank. True when it applies.
bool _legal(SimulationState s, Verb verb, String id) {
  final why = whyNot(s, verb, id);
  if (why == null) return true;
  if (s.strict) throw StateError('${verb.name} $id: $why');
  return false;
}

/// Heals a box to its ceiling for [SimulationConfig.repairPercent] of its
/// price, rounded up.
class Repair extends PlayerCommand {
  const Repair(super.tick, {required this.id});

  final String id;

  @override
  Map<String, Object?> toJson() => {'type': 'repair', 'tick': tick, 'id': id};

  @override
  void applyTo(SimulationState state) {
    if (!_legal(state, Verb.repair, id)) return;
    final n = state.nodes[id]!;
    final cost = state.config.repairCost(n.type, replica: n.isReplica);
    state.pay(cost);
    n.spent += cost;
    n.health = n.healthCeiling;
    state.repairs++;
  }
}

/// Free: the box goes offline for [SimulationConfig.restartTicks] and comes
/// back without its leak. A crashed box is not restarted, it is rebooted
/// ([RebootTap]).
class Restart extends PlayerCommand {
  const Restart(super.tick, {required this.id});

  final String id;

  @override
  Map<String, Object?> toJson() => {'type': 'restart', 'tick': tick, 'id': id};

  @override
  void applyTo(SimulationState state) {
    if (!_legal(state, Verb.restart, id)) return;
    state.nodes[id]!
      ..leaking = false
      ..maintenanceUntil =
          state.elapsedTime + state.config.restartTicks / ticksPerSecond;
    state.invalidatePaths();
  }
}

/// Free: the box goes offline for [SimulationConfig.patchTicks], patching,
/// and its CVE is gone. Only a box with a CVE.
class Patch extends PlayerCommand {
  const Patch(super.tick, {required this.id});

  final String id;

  @override
  Map<String, Object?> toJson() => {'type': 'patch', 'tick': tick, 'id': id};

  @override
  void applyTo(SimulationState state) {
    if (!_legal(state, Verb.patch, id)) return;
    state.nodes[id]!
      ..cveDueTick = null
      ..patching = true
      ..maintenanceUntil =
          state.elapsedTime + state.config.patchTicks / ticksPerSecond;
    state.invalidatePaths();
  }
}

/// Promotes a replica to primary. The old primary steps down to a replica
/// of it (it answers reads again once it is back), the old primary's other
/// replicas follow the new one, and every box that sent the old primary
/// work is also linked to the new one so writes still have a road.
class Failover extends PlayerCommand {
  const Failover(super.tick, {required this.id});

  final String id;

  @override
  Map<String, Object?> toJson() => {'type': 'failover', 'tick': tick, 'id': id};

  @override
  void applyTo(SimulationState state) {
    if (!_legal(state, Verb.failover, id)) return;
    final promoted = state.nodes[id]!;
    final oldId = promoted.primaryId!;
    void untie(String from) {
      final cid = state.connectionIdBetween(from, oldId);
      if (cid != null) state.removeConnection(cid);
    }

    void tie(String from) => state.addConnection(
      Connection(id: '$from-primary', fromId: from, toId: id),
    );

    untie(id);
    promoted.primaryId = null;
    final old = state.nodes[oldId];
    if (old != null) {
      final senders = [
        for (final cid in old.connectionIds.toList()..sort())
          if (state.connections[cid] case final c? when c.toId == oldId)
            c.fromId,
      ];
      final replicas = [
        for (final n in state.nodes.values)
          if (n.primaryId == oldId) n.id,
      ]..sort();
      for (final r in replicas) {
        untie(r);
        state.nodes[r]!.primaryId = id;
        tie(r);
      }
      old.primaryId = id;
      tie(oldId);
      for (final from in senders) {
        if (state.nodes[from]?.type == NodeType.database) continue;
        if (state.cannotConnect(from, id) != null) continue;
        state.addConnection(
          Connection(id: '$from>$id', fromId: from, toId: id),
        );
      }
    }
    state.invalidatePaths();
  }
}

/// Buys the next tier: T1 -> T2 -> T3, each scaling the box's capacity and
/// drain to [SimulationConfig.tierPercent], at [SimulationConfig.tierUpPrices].
class TierUp extends PlayerCommand {
  const TierUp(super.tick, {required this.id});

  final String id;

  @override
  Map<String, Object?> toJson() => {'type': 'tierUp', 'tick': tick, 'id': id};

  @override
  void applyTo(SimulationState state) {
    if (!_legal(state, Verb.tierUp, id)) return;
    final n = state.nodes[id]!;
    final cost = state.config.tierUpPrices[n.tier - 1];
    state.pay(cost);
    n.spent += cost;
    n.tier++;
    n.tierPercent = state.config.tierPercent[n.tier - 1];
    n.lastUpgradeAt = state.elapsedTime;
    state.invalidatePaths();
  }
}

/// Buys a box like [fromId] on [at]'s tile and wires it the same way, in
/// one command. A clone of a database is a read replica of its primary;
/// it starts at T1. A taken tile clones nothing (and throws on a strict
/// replay). Link ids are `<id>-l<n>`, from the source's links in id order.
class Clone extends PlayerCommand {
  const Clone(
    super.tick, {
    required this.fromId,
    required this.id,
    required this.at,
  });

  final String fromId;
  final String id;
  final Vec2 at;

  @override
  Map<String, Object?> toJson() => {
    'type': 'clone',
    'tick': tick,
    'fromId': fromId,
    'id': id,
    'at': at.toJson(),
  };

  @override
  void applyTo(SimulationState state) {
    if (!_legal(state, Verb.clone, fromId)) return;
    final source = state.nodes[fromId]!;
    final primary = source.type == NodeType.database
        ? (source.primaryId ?? source.id)
        : null;
    PlaceNode(
      tick,
      id: id,
      type: source.type,
      at: at,
      primaryId: primary,
    ).applyTo(state);
    if (!state.nodes.containsKey(id)) return;
    var k = 0;
    for (final cid in source.connectionIds.toList()..sort()) {
      final c = state.connections[cid];
      if (c == null) continue;
      final (from, to) = c.fromId == fromId ? (id, c.toId) : (c.fromId, id);
      // Placed with its own tie to the primary.
      if (from == id && to == primary) continue;
      if (state.cannotConnect(from, to) != null) continue;
      state.addConnection(
        Connection(id: '$id-l${k++}', fromId: from, toId: to),
      );
    }
  }
}

/// Fixed steps a second; a command's tick counts in these.
const int ticksPerSecond = 60;

/// Stops the clock for the Plan phase (F-6): boxes at their plain price, a
/// removed one refunded in full, and the ghost test. Entered from the brief
/// or the pause card. Strict replay refuses it when planning already or
/// when the run is over.
class EnterPlan extends PlayerCommand {
  const EnterPlan(super.tick);

  @override
  Map<String, Object?> toJson() => {'type': 'plan', 'tick': tick};

  @override
  void applyTo(SimulationState state) {
    if (state.planning || !state.isRunning) {
      if (state.strict) throw StateError('plan at $tick: not in Run');
      return;
    }
    state.planning = true;
  }
}

/// "Run wave N", or OK on the between-wave card: leaves Plan and the
/// between-wave window ([SimulationState.inLull]) and starts the clock
/// again. Strict replay refuses it when the clock is already running.
class RunWave extends PlayerCommand {
  const RunWave(super.tick);

  @override
  Map<String, Object?> toJson() => {'type': 'run', 'tick': tick};

  @override
  void applyTo(SimulationState state) {
    if (!state.planning && !state.inLull) {
      if (state.strict) throw StateError('run at $tick: clock running');
      return;
    }
    state.planning = false;
    state.inLull = false;
  }
}

/// Brings a finished run back with 40% of its error budget: the "second
/// chance" a player buys with Cycles. Recorded like any edit, so a replay
/// reproduces it.
class SecondChance extends PlayerCommand {
  const SecondChance(super.tick);

  /// Share of the allowed failures left after it, in basis points.
  static const int restoredBp = 4000;

  @override
  Map<String, Object?> toJson() => {'type': 'second', 'tick': tick};

  @override
  void applyTo(SimulationState state) {
    // A goal missed when its waves ended is final: more budget cannot
    // change it (v20).
    if (state.status != GameStatus.gameOver || state.goalMissed) return;
    // The extra grace that makes the failures so far (10000 - restoredBp) of
    // the allowed ones, rounded down so the budget left is at most
    // [restoredBp] of it.
    final base = state.allowedFailures - state.extraGrace;
    state.extraGrace =
        state.droppedPackets * 10000 ~/ (10000 - restoredBp) - base;
    state.firstLifePoints ??= state.points;
    state.status = GameStatus.running;
  }
}

/// The player ends the run from the pause card. Logged like any edit, so a
/// replay ends where the player stopped and the score so far can rank.
class EndRun extends PlayerCommand {
  const EndRun(super.tick);

  @override
  Map<String, Object?> toJson() => {'type': 'end', 'tick': tick};

  @override
  void applyTo(SimulationState state) => state.status = GameStatus.gameOver;
}

/// The board every run starts from: one gateway, one service, one database,
/// wired so the first requests are answered without any setup.
///
/// Link ids are `start-…`, a shape [SimulationState.nextId] never produces
/// (`con_<n>`): a clash would silently replace one link with another.
List<PlayerCommand> startingBoard() => [
  const PlaceNode(
    0,
    id: 'gw-1',
    type: NodeType.gateway,
    at: Vec2(80, 90),
    free: true,
  ),
  const PlaceNode(
    0,
    id: 'api-1',
    type: NodeType.service,
    at: Vec2(240, 240),
    free: true,
  ),
  const PlaceNode(
    0,
    id: 'db-1',
    type: NodeType.database,
    at: Vec2(120, 360),
    free: true,
  ),
  const ConnectNodes(0, id: 'start-1', fromId: 'gw-1', toId: 'api-1'),
  const ConnectNodes(0, id: 'start-2', fromId: 'api-1', toId: 'db-1'),
];
