import '../entities.dart';
import '../simulation_state.dart';

/// Step 3: queue pressure burns health, idle nodes heal, stale requests drop.
abstract final class CapacityRules {
  static SimulationState evaluate(SimulationState s, double dt) {
    _decayTimeouts(s, dt);
    _applyPressure(s, dt);
    return s;
  }

  static void _decayTimeouts(SimulationState s, double dt) {
    final cfg = s.config;
    for (final packet in s.packets.values.toList()) {
      final holder = s.nodes[packet.currentNodeId];
      // A node with a timeout multiplier below 1 (Longer TTL, Batching)
      // spends a waiting request's budget faster: that is their cost.
      packet.timeoutBudget -= dt / (holder?.timeoutMultiplier ?? 1);
      if (packet.timeoutBudget > 0) continue;
      holder?.queue.remove(packet.id);
      // The node sitting on the request is the one that failed to serve it.
      if (holder != null && !packet.junk) {
        holder.timeoutsHere++;
        holder.health = (holder.health - cfg.timeoutHealthPenalty).clamp(
          0,
          100,
        );
      }
      s.packets.remove(packet.id);
      // A job that never reached storage is a lost write.
      s.lose(
        packet,
        packet.isJob ? FailureReason.dropped : FailureReason.timeout,
        holder?.id,
      );
    }
  }

  static void _applyPressure(SimulationState s, double dt) {
    final cfg = s.config;
    for (final node in s.nodes.values) {
      if (node.isCrashed || node.status == NodeStatus.recovering) continue;
      final load = node.load;
      // Doors are the users: they never crash. A full door still shows its
      // load and rejects what it cannot hold.
      if (node.type == NodeType.gateway) {
        node.status = _statusFor(node, load, cfg.overloadThreshold);
        continue;
      }
      // A leak eats health whatever the load, and stops it healing.
      if (node.leaking) {
        node.health = (node.health - cfg.leakDrain * dt).clamp(0, 100);
      }
      if (load > cfg.overloadThreshold) {
        // Drain scales with how far past the threshold the queue is, so a node
        // that is barely over does not die at the same rate as one at 200%.
        final excess =
            (load - cfg.overloadThreshold) /
            (1 - cfg.overloadThreshold).clamp(0.01, 1);
        node.health =
            (node.health - cfg.overloadHealthDrain * (0.5 + excess) * dt).clamp(
              0,
              100,
            );
      } else if (load < cfg.healThreshold && node.health > 0 && !node.leaking) {
        // A node at zero health is dead and waiting for FailureRules — healing
        // it here would silently resurrect it before it ever crashes.
        node.health =
            (node.health + cfg.healRate * node.healthRegenMultiplier * dt)
                .clamp(0, node.healthCeiling);
      }
      node.status = _statusFor(node, load, cfg.overloadThreshold);
    }
  }

  static NodeStatus _statusFor(SimNode node, double load, double overload) {
    if (node.health < 35) return NodeStatus.critical;
    if (node.health < 70 || load > overload) return NodeStatus.warning;
    if (load > 0.60) return NodeStatus.loaded;
    return NodeStatus.healthy;
  }
}
