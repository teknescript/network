import '../entities.dart';
import '../simulation_state.dart';

/// Step 4: crash exhausted nodes, reroute what they were holding, recover them,
/// and decide whether the run is over.
abstract final class FailureRules {
  static SimulationState evaluate(SimulationState s, double dt) {
    final cfg = s.config;
    var topologyChanged = false;

    for (final node in s.nodes.values) {
      if (node.type == NodeType.gateway) continue;
      if (node.isCrashed) {
        node.crashCooldown -= dt;
        if (node.crashCooldown <= 0) {
          node.status = NodeStatus.recovering;
          node.crashCooldown = cfg.crashCooldown * 0.5;
          topologyChanged = true;
        }
        continue;
      }
      if (node.status == NodeStatus.recovering) {
        node.crashCooldown -= dt;
        if (node.crashCooldown <= 0) {
          node.status = NodeStatus.healthy;
          node.health = 55; // Back up, but still fragile.
          node.crashedAt = null;
          topologyChanged = true;
        }
        continue;
      }
      if (node.health <= 0) {
        // One crash per stagger window. A node already at zero stays at zero
        // and goes down on a later tick.
        if (s.elapsedTime - s.lastCrashTime < cfg.crashStagger) continue;
        _crash(s, node);
        topologyChanged = true;
      }
    }

    if (topologyChanged) s.invalidatePaths();
    _rerouteStranded(s);
    _checkGameOver(s);
    return s;
  }

  static void _crash(SimulationState s, SimNode node) {
    final loadAtCrash = node.load;
    node.status = NodeStatus.crashed;
    node.crashCooldown = s.config.crashCooldown;
    node.health = 0;
    node.crashedAt = s.elapsedTime;
    // A crash restarts the box: the leak and the hole go with it.
    node.leaking = false;
    node.cveDueTick = null;
    s.lastCrashTime = s.elapsedTime;
    s.crashLog.add(
      CrashEvent(
        nodeId: node.id,
        atTime: s.elapsedTime,
        loadAtCrash: loadAtCrash,
        causedById: _blameFor(s, node),
      ),
    );
    // Everything the node was holding is lost — that loss is the cascade's
    // first visible cost.
    for (final id in node.queue) {
      final packet = s.packets.remove(id);
      if (packet != null) s.lose(packet, FailureReason.dropped, node.id);
    }
    node.queue.clear();
    s.failureCause ??= FailureCause(
      node.id,
      s.nodes.values.where((n) => n.isCrashed).length,
    );
  }

  /// The most recently crashed neighbour, if any. Not a full dependency
  /// analysis: the node that just went down next door is the one whose stranded
  /// traffic backed up into this one, and it is the link the post-mortem draws.
  static String? _blameFor(SimulationState s, SimNode node) {
    String? blamed;
    var latest = double.negativeInfinity;
    for (final cid in node.connectionIds) {
      final neighbourId = s.connections[cid]?.other(node.id);
      final neighbour = neighbourId == null ? null : s.nodes[neighbourId];
      if (neighbour == null || !neighbour.isCrashed) continue;
      for (final event in s.crashLog) {
        if (event.nodeId == neighbourId && event.atTime > latest) {
          latest = event.atTime;
          blamed = neighbourId;
        }
      }
    }
    return blamed;
  }

  /// A packet whose next hop just died gets a new path if one exists; if not it
  /// stays put and its holder's queue keeps growing. That is the cascade.
  static void _rerouteStranded(SimulationState s) {
    for (final packet in s.packets.values) {
      final next = s.nodes[packet.nextNodeId];
      if (next != null && next.acceptsTraffic) continue;
      if (packet.nextNodeId == null) continue;
      final reroute = s.routeFor(packet, packet.currentNodeId);
      if (reroute == null) continue;
      packet.path = reroute;
      packet.hop = 0;
      packet.progress = 0;
      s.recordSweep(reroute);
    }
  }

  /// The run ends when failed requests exceed what the SLO allows — the error
  /// budget. A dead board fails every request, so it still ends the run; it
  /// just takes a few seconds rather than one tick.
  static void _checkGameOver(SimulationState s) {
    if (!s.isRunning) return;
    if (s.errorBudgetLeft < 0) s.status = GameStatus.gameOver;
  }
}
