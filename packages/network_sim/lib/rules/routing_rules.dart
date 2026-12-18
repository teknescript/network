import '../entities.dart';
import '../simulation_config.dart';
import '../simulation_state.dart';

/// Step 2: drain node queues onto links, and advance packets already in flight.
///
/// A request goes out along the arrows, is answered somewhere (an edge, a
/// cache, a queue, storage), turns into a response and comes back along the
/// same links to its door. Responses do not queue on the way back: a proxy
/// relays an answer far cheaper than it runs a request.
abstract final class RoutingRules {
  static SimulationState advance(SimulationState s, double dt) {
    _drainQueues(s, dt);
    _moveInFlight(s, dt);
    return s;
  }

  /// Each node earns `drainRate * dt` packets of credit per step and spends it
  /// whole packets at a time; the remainder carries to the next tick.
  static void _drainQueues(SimulationState s, double dt) {
    _countInFlight(s);
    for (final node in s.nodes.values) {
      if (!node.acceptsTraffic) continue;
      final boost = node.boostUntil > s.elapsedTime
          ? s.config.boostMultiplier
          : 1.0;
      node.drainCredit += node.effectiveDrain * boost * dt;
      if (node.type == NodeType.firewall) {
        node.blockCredit = (node.blockCredit + node.effectiveDrain * dt).clamp(
          0,
          node.effectiveDrain,
        );
      }
      if (node.queue.isEmpty) {
        // Idle nodes bank at most one packet of credit, so a node cannot save
        // up a burst while doing nothing.
        if (node.drainCredit > 1.0) node.drainCredit = 1.0;
        continue;
      }
      while (node.drainCredit >= 1.0 && node.queue.isNotEmpty) {
        node.drainCredit -= 1.0;
        final packet = s.packets[node.queue.first];
        if (packet == null) {
          node.queue.removeAt(0);
          continue;
        }
        if (!_release(s, node, packet)) {
          node.drainCredit += 1.0; // Nothing left; keep the credit for later.
          break;
        }
        node.queue.removeAt(0);
      }
    }
  }

  /// Packets on each wire right now, both ways. A link has a capacity; a
  /// full one holds the next packet in the queue behind it.
  static void _countInFlight(SimulationState s) {
    for (final c in s.connections.values) {
      c.inFlight = 0;
    }
    for (final p in s.packets.values) {
      final holder = s.nodes[p.currentNodeId];
      if (holder == null || holder.queue.contains(p.id)) continue;
      final next = p.nextNodeId;
      if (next == null) continue;
      final cid = s.connectionIdBetween(holder.id, next);
      if (cid != null) s.connections[cid]!.inFlight++;
    }
  }

  static bool _linkFull(SimulationState s, String aId, String bId) {
    final cid = s.connectionIdBetween(aId, bId);
    final c = cid == null ? null : s.connections[cid];
    if (c == null) return false;
    return c.inFlight >= (s.config.linkCapacity * c.capacityMultiplier).round();
  }

  /// Returns false when the packet cannot leave yet (no route, or a full
  /// link) — it stays queued, which is what turns a downstream crash into
  /// upstream pressure. Returns true once it is on the wire or finished.
  static bool _release(SimulationState s, SimNode node, Packet packet) {
    // A packet is wherever it is queued, whatever its path says: a path
    // rebuilt from elsewhere must not leave it claiming another spot.
    if (packet.currentNodeId != node.id) {
      final at = packet.path.indexOf(node.id);
      if (at >= 0) {
        packet.hop = at;
      } else {
        packet.path = [node.id];
        packet.hop = 0;
      }
    }
    // An edge answers a share of the reads passing through it.
    if (packet.leg == PacketLeg.request &&
        node.type == NodeType.edge &&
        packet.kind == RequestKind.read &&
        s.rng.nextInt(100) < (node.edgeHitRate * 100).round()) {
      _turnAround(s, node, packet);
      if (!s.packets.containsKey(packet.id)) return true;
    }
    if (packet.isJob && packet.destinationId.isEmpty) {
      // A job with nowhere to go waits in the queue for a worker.
      final route = _jobRoute(s, node);
      if (route == null) return false;
      packet.destinationId = route.last;
      packet.path = route;
      packet.hop = 0;
    }
    if (!packet.isResponse && !packet.isJob && packet.arrived) {
      // This leg's end: the box decides what happens to the request.
      if (!_answerOrForward(s, node, packet)) return false;
      if (!s.packets.containsKey(packet.id)) return true;
    }
    if (packet.isJob && packet.arrived) {
      // A queued write reached storage.
      final db = s.nodes[packet.destinationId];
      if (db != null) _tookWrite(s, db);
      s.packets.remove(packet.id);
      return true;
    }
    if (packet.nextNodeId == null) {
      // Nowhere left to go on this leg and nothing answered it here.
      s.packets.remove(packet.id);
      s.lose(packet, FailureReason.noRoute, node.id);
      return true;
    }
    final next = s.nodes[packet.nextNodeId];
    if (next == null ||
        !next.acceptsTraffic ||
        !s.areConnected(node.id, next.id)) {
      // A balancer without health checks has already sent it: the request
      // is lost at the dead box's door.
      if (node.type == NodeType.loadBalancer &&
          !node.checksHealth &&
          next != null &&
          !next.acceptsTraffic &&
          s.areConnected(node.id, next.id)) {
        s.packets.remove(packet.id);
        s.lose(packet, FailureReason.dropped, node.id);
        return true;
      }
      final reroute = s.routeFor(
        packet,
        node.id,
        avoidStrained: node.checksHealth,
      );
      if (reroute == null) {
        // A circuit breaker sheds the request rather than holding a queue slot
        // for a hop that is not coming back. Shorter cascade, lost request.
        if (node.breaksCircuit) {
          s.packets.remove(packet.id);
          s.lose(packet, FailureReason.dropped, node.id);
          return true;
        }
        return false;
      }
      packet.path = reroute;
      packet.hop = 0;
      // Recorded here as well as in FailureRules: a reroute chosen at release
      // time is the only one that honours health checks, and the sweep is
      // how the player sees which way the traffic actually went.
      s.recordSweep(reroute);
    }
    // An answer is relayed, never held: only requests wait for a full link.
    if (!packet.isResponse && _linkFull(s, node.id, packet.nextNodeId!)) {
      return false;
    }
    s
        .connections[s.connectionIdBetween(node.id, packet.nextNodeId!)!]!
        .inFlight++;
    packet.progress = 0;
    return true;
  }

  /// A request at the end of its leg. The service decides where it goes
  /// next; a cache answers or fetches; a queue answers now and keeps the
  /// job; storage answers. Returns false when the request has to wait here
  /// (nothing downstream yet).
  static bool _answerOrForward(SimulationState s, SimNode node, Packet p) {
    switch (node.type) {
      case NodeType.edge:
        // An edge is never a leg's end: the door chose a service past it.
        return true;
      case NodeType.service:
        p.serviceId = null;
        final next = _serviceDecides(s, node, p);
        if (next == null) {
          s.packets.remove(p.id);
          s.lose(p, FailureReason.noRoute, node.id);
          return true;
        }
        return _forwardTo(s, node, p, next);
      case NodeType.cache:
        if (p.kind == RequestKind.read &&
            s.rng.nextInt(100) < (node.hitRate * 100).round()) {
          _turnAround(s, node, p);
          return true;
        }
        final store = _quickestStore(s, node, p.kind, node.id);
        if (store == null) {
          s.packets.remove(p.id);
          s.lose(p, FailureReason.noRoute, node.id);
          return true;
        }
        return _forwardTo(s, node, p, store);
      case NodeType.queue:
        // Acknowledged now; the write itself is a job that drains later.
        _turnAround(s, node, p);
        final job = Packet(
          id: s.nextId('job'),
          originId: node.id,
          destinationId: '',
          path: [node.id],
          timeoutBudget: s.config.timeoutBudget * s.config.jobTimeoutMultiplier,
          payloadSize: p.payloadSize,
          kind: RequestKind.write,
          leg: PacketLeg.job,
          junk: p.junk,
        );
        s.packets[job.id] = job;
        node.queue.add(job.id);
        return true;
      case NodeType.database:
        if (p.kind == RequestKind.write) _tookWrite(s, node);
        _turnAround(s, node, p);
        return true;
      case NodeType.gateway ||
          NodeType.loadBalancer ||
          NodeType.firewall ||
          NodeType.monitoring:
        return true;
    }
  }

  /// Where a service sends a request: reads to a cache if it has one, else
  /// to a replica, else to the primary; writes to a queue if it has one,
  /// else to the primary. Null when none is reachable.
  static SimNode? _serviceDecides(SimulationState s, SimNode svc, Packet p) {
    final out = s.outgoing(svc.id).where((n) => n.acceptsTraffic).toList();
    if (p.kind == RequestKind.read) {
      final caches = out.where((n) => n.type == NodeType.cache).toList();
      if (caches.isNotEmpty) return _nearest(s, svc, caches);
    } else {
      final queues = out.where((n) => n.type == NodeType.queue).toList();
      if (queues.isNotEmpty) return _nearest(s, svc, queues);
    }
    return _quickestStore(s, svc, p.kind, svc.id);
  }

  /// The storage that answers [kind] soonest from [from]: a replica for a
  /// read when one is linked, the primary otherwise.
  static SimNode? _quickestStore(
    SimulationState s,
    SimNode from,
    RequestKind kind,
    String fromId,
  ) {
    final stores = s.nodes.values
        .where((n) => n.serves(kind) && n.acceptsTraffic)
        .where((n) => s.findPath(fromId, n.id) != null)
        .toList();
    if (stores.isEmpty) return null;
    return _soonest(s, from, stores, preferReplica: kind == RequestKind.read);
  }

  static SimNode _nearest(SimulationState s, SimNode from, List<SimNode> of) =>
      of.reduce(
        (a, b) =>
            a.position.distanceTo(from.position) <=
                b.position.distanceTo(from.position)
            ? a
            : b,
      );

  /// Least wait: travel plus queue behind. A read leans towards a replica,
  /// which exists to take reads, but not when the primary is idle and the
  /// replica is not. Ties by id so a replay agrees.
  static SimNode _soonest(
    SimulationState s,
    SimNode from,
    List<SimNode> of, {
    bool preferReplica = false,
  }) {
    double wait(SimNode n) =>
        n.position.distanceTo(from.position) / s.config.packetSpeed +
        n.queue.length / (n.effectiveDrain <= 0 ? 0.01 : n.effectiveDrain) -
        (preferReplica && n.isReplica ? 1.0 : 0.0);
    of.sort((a, b) {
      final d = wait(a).compareTo(wait(b));
      return d != 0 ? d : a.id.compareTo(b.id);
    });
    return of.first;
  }

  /// Points [p] at [to] from [node]; false when there is no road yet.
  static bool _forwardTo(
    SimulationState s,
    SimNode node,
    Packet p,
    SimNode to,
  ) {
    final path = s.findPath(node.id, to.id);
    if (path == null) return false;
    p.destinationId = to.id;
    p.path = path;
    p.hop = 0;
    return true;
  }

  /// A write landed on storage: a replica of it lags, a cache in front of
  /// it goes a little stale.
  static void _tookWrite(SimulationState s, SimNode db) {
    db.lastWriteAt = s.elapsedTime;
    for (final n in s.nodes.values) {
      if (n.type == NodeType.cache && s.findPath(n.id, db.id) != null) {
        n.staleness = (n.staleness + s.config.stalenessPerWrite).clamp(0, 1);
      }
    }
  }

  /// The request is answered here: it becomes a response and heads home
  /// along the links it came by. Junk is dropped here instead: nobody is
  /// waiting for it.
  static void _turnAround(SimulationState s, SimNode at, Packet p) {
    if (p.junk) {
      at.lastServedAt = s.elapsedTime;
      s.packets.remove(p.id);
      return;
    }
    p.answeredById = at.id;
    p.leg = PacketLeg.response;
    p.destinationId = p.originId;
    p.serviceId = null;
    final home = s.findPath(at.id, p.originId, backwards: true);
    if (home == null) {
      s.packets.remove(p.id);
      s.lose(p, FailureReason.dropped, at.id);
      return;
    }
    p.path = home;
    p.hop = 0;
    p.progress = 0;
  }

  /// The road a job takes: the queue's consumers write straight to the
  /// primary storage it is linked to, or through a worker service it feeds.
  static List<String>? _jobRoute(SimulationState s, SimNode queue) {
    final direct = _quickestStore(s, queue, RequestKind.write, queue.id);
    if (direct != null) return s.findPath(queue.id, direct.id);
    for (final worker in s.outgoing(queue.id)) {
      if (!worker.canServe || !worker.acceptsTraffic) continue;
      final store = _quickestStore(s, worker, RequestKind.write, worker.id);
      if (store == null) continue;
      return s.routeVia(queue.id, worker.id, store.id);
    }
    return null;
  }

  static void _moveInFlight(SimulationState s, double dt) {
    final cfg = s.config;
    for (final packet in s.packets.values.toList()) {
      final holder = s.nodes[packet.currentNodeId];
      // Queued packets sit at progress 0 in their holder's queue; only packets
      // already released are in flight.
      if (holder != null && holder.queue.contains(packet.id)) continue;
      final next = s.nodes[packet.nextNodeId];
      if (holder == null || next == null) continue;

      final segment = holder.position.distanceTo(next.position);
      var speed =
          holder.type == NodeType.loadBalancer ||
              next.type == NodeType.loadBalancer
          ? cfg.packetSpeed * cfg.balancerSpeedup
          : cfg.packetSpeed;
      if (packet.isResponse) speed *= SimulationConfig.responseSpeedup;
      final step = segment == 0 ? 1.0 : (speed * dt) / segment;
      packet.progress += step;
      if (packet.progress < 1.0) continue;

      packet.progress = 0;
      packet.hop++;
      if (packet.isResponse) {
        // Home: the user has their answer. Relayed through everything
        // between without queueing.
        if (packet.arrived) {
          final by = s.nodes[packet.answeredById] ?? next;
          final budget = cfg.timeoutBudget;
          s.served(
            by,
            wait: (budget - packet.timeoutBudget).clamp(0, budget * 4),
          );
          next.lastServedAt = s.elapsedTime;
          s.packets.remove(packet.id);
        }
        continue;
      }
      // Arrivals queue too — a request is only served once the destination
      // drains it, which is what makes a database's drain rate matter.
      // A full queue turns the request away rather than growing without
      // limit: the client sees a fast failure and retries, which is the
      // load a saturated box really feels.
      // A firewall drops attack traffic as it arrives, up to its cap: one
      // second of its drain rate. Blocked, not failed. Junk past the cap
      // queues and goes on like anything else.
      if (packet.junk &&
          next.type == NodeType.firewall &&
          next.acceptsTraffic &&
          next.blockCredit >= 1) {
        next.blockCredit -= 1;
        s.packets.remove(packet.id);
        s.blocked++;
        continue;
      }
      if (!next.hasRoom) {
        s.packets.remove(packet.id);
        s.reject(packet, next);
        continue;
      }
      next.queue.add(packet.id);
    }
  }
}
