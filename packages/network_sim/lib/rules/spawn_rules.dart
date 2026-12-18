import '../entities.dart';
import '../simulation_state.dart';
import '../vec2.dart';

/// Step 1: bring new gateways online, charge upkeep, and create requests at
/// every gateway on a wave-driven schedule.
abstract final class SpawnRules {
  static SimulationState tick(SimulationState s, double dt) {
    final cfg = s.config;
    s.elapsedTime += dt;
    final wave = (s.elapsedTime / cfg.waveDuration).floor() + 1;
    if (wave != s.wave) {
      s.wave = wave;
      // The clock stops after this step until RunWave (v19).
      if (wave > 1) s.inLull = true;
      // A wave with no failed request grows the combo; any failure resets it.
      s.combo = s.droppedPackets == s.failedAtWaveStart
          ? (s.combo + 1).clamp(0, SimulationState.maxCombo)
          : 0;
      if (s.combo > s.bestCombo) s.bestCombo = s.combo;
      s.failedAtWaveStart = s.droppedPackets;
      // The goal's last wave just ended and the run is decided this step: a
      // wave that will never be played is not billed and opens no door.
      if (s.goalWavesDone) return s;
      _chargeUpkeep(s);
      if (wave >= cfg.firstNewGatewayWave &&
          (wave - cfg.firstNewGatewayWave) % cfg.wavesPerNewGateway == 0) {
        _openGateway(s);
      }
    }

    // A spike arrives near the end of every wave, so pressure is rhythmic and
    // learnable rather than random.
    final intoWave = s.elapsedTime % cfg.waveDuration;
    if (s.spikeRemaining <= 0 &&
        intoWave >= cfg.waveDuration - cfg.spikeLeadTime &&
        intoWave < cfg.waveDuration - cfg.spikeLeadTime + dt) {
      s.spikeRemaining = cfg.spikeDuration;
    }
    if (s.spikeRemaining > 0) s.spikeRemaining -= dt;

    // Cached answers go stale with every write and recover with time.
    for (final n in s.nodes.values) {
      if (n.staleness > 0) {
        n.staleness = (n.staleness - cfg.stalenessDecay * dt).clamp(0, 1);
      }
    }

    // Snapshot: a spawn never adds a gateway, but the list is walked while
    // queues on it change.
    final quiet = cfg.quietUntilLinked
        ? s.unlinkedGateways()
        : const <String>[];
    for (final gateway in s.gateways.toList()) {
      if (quiet.contains(gateway.id)) continue;
      gateway.spawnCountdown -= dt;
      if (gateway.spawnCountdown > 0) continue;
      gateway.spawnCountdown += _interval(s, gateway);
      _spawn(s, gateway);
      // An attack sends junk beside every real request.
      if (gateway.underAttack) {
        for (var i = 0; i < cfg.ddosMultiplier.round(); i++) {
          _spawn(s, gateway, junk: true);
        }
      }
    }
    _sendRetries(s);
    return s;
  }

  /// The wave's bill. A board that stays below zero for a whole wave loses
  /// its newest box.
  static void _chargeUpkeep(SimulationState s) {
    s.credits -= s.upkeep;
    if (s.credits >= 0) {
      s.brokeSinceWave = null;
      return;
    }
    if (s.brokeSinceWave == null) {
      s.brokeSinceWave = s.wave;
      return;
    }
    SimNode? newest;
    for (final n in s.nodes.values) {
      if (n.placedAt == null) continue;
      if (newest == null || n.placedAt! > newest.placedAt!) newest = n;
    }
    if (newest == null) return;
    s.repossessed.add(newest.id);
    s.removeNode(newest.id);
    s.brokeSinceWave = s.wave;
  }

  /// Clients whose backoff is up re-send at their gateway. A retry is a full
  /// request: it queues, travels and can fail again, which is the extra load
  /// a struggling board feels.
  static void _sendRetries(SimulationState s) {
    if (s.retries.isEmpty) return;
    final due = s.retries.where((r) => r.dueAt <= s.elapsedTime).toList();
    if (due.isEmpty) return;
    s.retries.removeWhere((r) => r.dueAt <= s.elapsedTime);
    for (final r in due) {
      s.retriesSent++;
      final gateway = s.nodes[r.originId];
      if (gateway == null) {
        s.fail(FailureReason.noRoute, 1);
        continue;
      }
      _spawn(s, gateway, attempt: r.attempt, kind: r.kind);
    }
  }

  /// One user request. It needs a live gateway and a service to run it;
  /// the service decides where it goes from there. A door with no road is a
  /// failed request, which is what the error budget is made of.
  static void _spawn(
    SimulationState s,
    SimNode gateway, {
    int attempt = 0,
    RequestKind? kind,
    bool junk = false,
  }) {
    // Drawn before any early exit, so the random stream does not depend on
    // whether the board happens to be connected. One draw feeds the kind and
    // the tie-break, so a retry keeps its kind.
    final roll = s.rng.nextInt(1 << 30);
    // High bits: the generator's low bits are not evenly spread.
    kind ??= (roll >> 10) % 100 < (s.config.writeShare * 100).round()
        ? RequestKind.write
        : RequestKind.read;
    if (!gateway.acceptsTraffic) {
      if (!junk) s.fail(FailureReason.noRoute, 1, gateway.id);
      return;
    }
    // A rate limit drops junk at the door, for free.
    if (junk && gateway.limitsRate) return;
    final probe = Packet(
      id: '',
      originId: gateway.id,
      destinationId: '',
      path: const [],
      timeoutBudget: 0,
      attempt: attempt,
      kind: kind,
      junk: junk,
    );
    // A door with no room turns the visitor away. Retried, unlike a missing
    // route: the door exists, it is just full.
    if (!gateway.hasRoom) {
      s.reject(probe, gateway);
      return;
    }
    final service = _pickService(s, gateway, roll);
    if (service == null) {
      if (!junk) s.fail(FailureReason.noRoute, 1, gateway.id);
      return;
    }
    final path = s.findPath(gateway.id, service.id)!;
    final packet = Packet(
      id: s.nextId('pkt'),
      originId: gateway.id,
      destinationId: service.id,
      serviceId: service.id,
      path: path,
      timeoutBudget: s.config.timeoutBudget,
      payloadSize: s.rng.nextInt(3),
      attempt: attempt,
      kind: kind,
      junk: junk,
    );
    s.packets[packet.id] = packet;
    gateway.queue.add(packet.id);
  }

  /// The service this request goes to. A door whose road passes a balancer
  /// gets the balancer's choice: the box that will answer soonest. A door
  /// wired straight to services knows nothing about their queues and takes
  /// turns, which is what a client without a balancer really does. Null when
  /// no service is reachable.
  ///
  /// A balancer without health checks does not know a box is dead or slow:
  /// it keeps sending there, and those requests are lost at its door.
  static SimNode? _pickService(SimulationState s, SimNode gateway, int roll) {
    // A firewall only filters: the door sees what is behind it.
    final front = [
      for (final n in s.outgoing(gateway.id))
        if (n.type != NodeType.firewall)
          n
        else if (n.acceptsTraffic)
          ...s.outgoing(n.id),
    ];
    final direct = front.where((n) => n.canServe && n.acceptsTraffic).toList();
    // Through an edge or a balancer: whoever is downstream decides.
    final hops = front.where((n) => n.forwards && n.acceptsTraffic);
    final balancers = <SimNode>[
      for (final h in hops)
        if (h.type == NodeType.loadBalancer)
          h
        else
          ...s.outgoing(h.id).where((n) => n.type == NodeType.loadBalancer),
    ];
    if (balancers.isNotEmpty) {
      final blind = balancers.any((lb) => !lb.checksHealth);
      final services = s.nodes.values
          .where((n) => n.canServe)
          .where((n) => blind || (n.acceptsTraffic && !n.slowed))
          .where((n) => s.findPath(gateway.id, n.id) != null)
          .toList();
      if (services.isEmpty) {
        // Health checks found nobody healthy: better a slow box than none.
        final any = s.nodes.values
            .where((n) => n.canServe && n.acceptsTraffic)
            .where((n) => s.findPath(gateway.id, n.id) != null)
            .toList();
        return any.isEmpty ? null : _quickest(s, gateway.id, any, roll);
      }
      return _quickest(s, gateway.id, services, roll);
    }
    final reachable = [
      ...direct,
      for (final h in hops)
        if (h.type == NodeType.edge)
          ...s.outgoing(h.id).where((n) => n.canServe && n.acceptsTraffic),
    ];
    if (reachable.isEmpty) return null;
    return reachable[gateway.rrCursor++ % reachable.length];
  }

  /// The box in [options] that answers soonest from [fromId]: travel time
  /// along the links, plus the wait behind the work already queued there.
  /// What a least-latency load balancer does, so a box placed well is a box
  /// used. Ties go to a seeded pick, so equal boxes share the load.
  static SimNode _quickest(
    SimulationState s,
    String fromId,
    List<SimNode> options,
    int roll,
  ) {
    // Work already headed for each box: queued there, or on its way.
    // Queued there, or on its way there and not yet in its queue.
    final committed = <String, int>{};
    for (final p in s.packets.values) {
      if (p.leg != PacketLeg.request) continue;
      final target = p.serviceId ?? p.destinationId;
      if (p.arrived && p.currentNodeId == target) continue;
      committed[target] = (committed[target] ?? 0) + 1;
    }
    for (final n in s.nodes.values) {
      committed[n.id] = (committed[n.id] ?? 0) + n.queue.length;
    }
    double seconds(SimNode n) {
      final path = s.findPath(fromId, n.id)!;
      var seconds = 0.0;
      for (var i = 1; i < path.length; i++) {
        final a = s.nodes[path[i - 1]]!, b = s.nodes[path[i]]!;
        final fast =
            a.type == NodeType.loadBalancer || b.type == NodeType.loadBalancer;
        seconds +=
            a.position.distanceTo(b.position) /
            (s.config.packetSpeed * (fast ? s.config.balancerSpeedup : 1));
      }
      final drain = n.effectiveDrain <= 0 ? 0.01 : n.effectiveDrain;
      return seconds + (committed[n.id] ?? 0) / drain;
    }

    SimNode? best;
    var bestSeconds = double.infinity;
    for (var i = 0; i < options.length; i++) {
      final n = options[(roll + i) % options.length];
      final t = seconds(n);
      if (t < bestSeconds) {
        best = n;
        bestSeconds = t;
      }
    }
    return best!;
  }

  /// A new client region comes online somewhere clear of the existing board.
  /// Placed by the rules, not a command, so a replay reproduces it from the
  /// seed alone.
  static void _openGateway(SimulationState s) {
    final cfg = s.config;
    Vec2? spot;
    var bestClearance = -1.0;
    // Best of a handful of random free tiles: prefers the emptiest part of
    // the board.
    for (var i = 0; i < 12; i++) {
      final at = cfg.tileCentre(
        s.rng.nextInt(cfg.tileColumns),
        s.rng.nextInt(cfg.tileRows),
      );
      if (s.nodeOnTile(at) != null) continue;
      var clearance = double.infinity;
      for (final n in s.nodes.values) {
        final d = n.position.distanceTo(at);
        if (d < clearance) clearance = d;
      }
      if (clearance > bestClearance) {
        bestClearance = clearance;
        spot = at;
      }
      if (clearance >= cfg.gatewayClearance) break;
    }
    // Every pick taken: the first free tile in reading order, below the
    // board if the board is full, so a door always opens.
    for (var i = 0; spot == null; i++) {
      final at = cfg.tileCentre(i % cfg.tileColumns, i ~/ cfg.tileColumns);
      if (s.nodeOnTile(at) == null) spot = at;
    }
    final id = s.nextNodeId(NodeType.gateway);
    s.gatewayOpenedAt[id] = s.elapsedTime;
    s.addNode(
      SimNode(
          id: id,
          type: NodeType.gateway,
          position: spot,
          maxQueue: cfg.capacityFor(NodeType.gateway),
          drainRate: cfg.drainRateFor(NodeType.gateway),
        )
        // Warm-up: fair warning before its first request can fail.
        ..spawnCountdown = cfg.gatewayWarmup,
    );
  }

  static double _interval(SimulationState s, SimNode origin) {
    final cfg = s.config;
    final early = s.wave < cfg.lateDecayFromWave
        ? s.wave
        : cfg.lateDecayFromWave;
    var interval =
        cfg.baseSpawnInterval *
        _pow(cfg.spawnIntervalDecay, early - 1) *
        _pow(cfg.lateSpawnIntervalDecay, s.wave - early);
    // Guarded so an uneased run's numbers stay bit for bit what they were.
    if (cfg.easeBp != 10000) interval = interval * 10000 / cfg.easeBp;
    if (s.spikeRemaining > 0) interval /= cfg.spikeMultiplier;
    interval *= s.rng.range(1 - cfg.spawnJitter, 1 + cfg.spawnJitter);
    return interval < cfg.minSpawnInterval ? cfg.minSpawnInterval : interval;
  }

  static double _pow(double base, int exp) {
    var out = 1.0;
    for (var i = 0; i < exp; i++) {
      out *= base;
    }
    return out;
  }
}
