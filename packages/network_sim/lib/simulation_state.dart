import 'entities.dart';
import 'incidents.dart';
import 'objectives.dart';
import 'run_goals.dart';
import 'seeded_random.dart';
import 'simulation_config.dart';
import 'vec2.dart';

export 'entities.dart' show FailureReason;

/// [won] only happens when the run has a goal (a level); endless runs end in
/// [gameOver].
enum GameStatus { running, gameOver, won }

/// Why the run ended — drives the game-over post-mortem headline.
class FailureCause {
  final String originNodeId;
  final int crashedCount;
  const FailureCause(this.originNodeId, this.crashedCount);
}

/// One crash, in order. The renderer replays these to stagger the cascade so
/// cause and effect are followable in sequence rather than arriving as a single
/// blackout.
class CrashEvent {
  final String nodeId;

  /// Simulation time the node went down.
  final double atTime;

  /// The already-crashed neighbour whose stranded traffic fed this one, if any.
  /// Null for the first crash of a cascade.
  final String? causedById;

  /// Queue depth at the moment of failure — the number the post-mortem quotes.
  final double loadAtCrash;

  const CrashEvent({
    required this.nodeId,
    required this.atTime,
    required this.loadAtCrash,
    this.causedById,
  });
}

/// The whole simulation. Rules mutate it in place and return it, so the step
/// pipeline still reads as `(state) -> state` and stays order-dependent and
/// testable.
///
/// ponytail: mutable, not the PRD's immutable snapshot — copying every node and
/// packet at 60Hz with 1000 packets fights the 60fps NFR for no gameplay gain.
/// Determinism is unaffected (verified by determinism_test.dart). Switch to
/// copy-on-write only if rules ever need to compare against a previous state.
class SimulationState {
  final SimulationConfig config;
  final SeededRandom rng;
  final int seed;

  final Map<String, SimNode> nodes = {};
  final Map<String, Connection> connections = {};
  final Map<String, Packet> packets = {};

  /// Clients that will re-send a failed request once their backoff is up.
  final List<PendingRetry> retries = [];

  /// Retries sent so far: how much load the failures themselves added.
  int retriesSent = 0;

  /// Attack requests a firewall dropped. Not failures: nobody was waiting.
  int blocked = 0;

  /// Whether a monitoring box is on the board: it turns on the telemetry
  /// (sparklines now, the telemetry rail later).
  bool get telemetry => nodes.values.any((n) => n.type == NodeType.monitoring);

  /// Requests turned away by a full box and sent again. Not failures: the
  /// client got a fast no and tried again.
  int rejections = 0;

  double elapsedTime = 0;

  /// Fixed steps taken. The clock player commands are stamped against.
  int tick = 0;

  /// The Plan phase (F-6): the clock stands still ([GameRules.step] does
  /// nothing), a box costs its plain price and a removed one comes back in
  /// full. Off is the Run phase. Only [EnterPlan] and [RunWave] change it,
  /// so a replay of the log reproduces every price and refund.
  bool planning = false;

  /// The between-wave window (v19): from the tick a wave after the first
  /// begins, the clock stands still ([GameRules.step] does nothing) until
  /// a logged [RunWave] lets the wave run. The client sends it when the
  /// player taps OK or its 5 s timer fires, so wall-clock time never enters
  /// the rules. Called a lull in code: "maintenance" already means a box
  /// offline ([SimNode.maintenanceUntil]).
  bool inLull = false;

  /// What a box of [t] costs now: its price in Plan, the emergency price
  /// (rounded up) while the clock runs.
  int placePrice(NodeType t, {bool replica = false}) {
    final price = config.priceFor(t, replica: replica);
    return planning ? price : (price * config.emergencyPercent + 99) ~/ 100;
  }

  /// Requests answered. The error budget is measured against this.
  int score = 0;

  /// Points shown to the player: each answer is worth `1 + combo`.
  int points = 0;

  /// Clean waves (no failed request) in a row, capped at [maxCombo].
  int combo = 0;
  int bestCombo = 0;
  static const int maxCombo = 4;

  /// Failures counted when the current wave began, to judge it clean.
  int failedAtWaveStart = 0;

  /// Boosts used this run, for the objective.
  int boosts = 0;

  /// Repairs made this run (F-4 Repair). Bookkeeping only: Region 1's 1-5
  /// lesson reads it; no rule does.
  int repairs = 0;

  /// Credits: one per served request, minus every box bought and each
  /// wave's upkeep. The only supply there is.
  late int credits = config.startingCredits;

  /// The wave the credits first went below zero, or null while solvent. A
  /// second wave below zero loses the newest box.
  int? brokeSinceWave;

  /// Upkeep every placed box costs this wave.
  int get upkeep => nodes.values.fold(
    0,
    (sum, n) => sum + config.upkeepFor(n.type, replica: n.isReplica),
  );

  /// Spends [amount]. A command always applies so a replay never
  /// half-applies; the screen checks [credits] first. Strict replay refuses
  /// a purchase the live game could not have made.
  void pay(int amount) {
    if (strict && credits < amount) throw StateError('cannot pay $amount');
    credits -= amount;
  }

  /// The incident announced and not yet fired, for the HUD and the rules.
  PendingIncident? pendingIncident;

  /// Waves whose incident has been announced, so one is never announced
  /// twice.
  final Set<int> incidentsAnnounced = {};

  /// Incidents a run draws for itself, by wave, so a wave draws once.
  final Map<int, Incident> randomIncidents = {};

  /// The last wave a leak or CVE was drawn in, so a wave draws once.
  int hazardWave = 0;

  /// Every incident that fired, oldest first.
  final List<IncidentEvent> incidentLog = [];

  /// Whether an incident has ever hit this run.
  bool get hadIncident => incidentLog.isNotEmpty;

  /// Boxes the bill took back, for the report.
  final List<String> repossessed = [];

  /// This run's three objectives, and the ids of those already met. Met is
  /// sticky: an objective is earned the moment it is true. A level has its own
  /// goal and stars, so it is dealt none.
  late final List<RunGoal> objectives = goal == null
      ? RunGoals.dealFor(seed)
      : const [];
  final Set<String> objectivesMet = {};

  /// Stars earned this run: one per objective met.
  int get stars => objectivesMet.length;

  /// Extra budget a second chance adds, in 1/10000 failure (v21).
  int extraGrace = 0;

  /// Finished and failed requests when wave 2 began: wave 1 is free (v21).
  int warmFinished = 0;
  int warmFailed = 0;

  /// Points when the run first failed, set by a second chance. A second
  /// chance is bought (an ad or the paid unlock), so what comes after it is
  /// play, not rank.
  int? firstLifePoints;

  /// The score leaderboards and personal bests take: the first life only.
  int get rankedPoints => firstLifePoints ?? points;
  int wave = 1;

  /// Failed requests, all reasons. What the error budget is measured against.
  int droppedPackets = 0;

  /// [droppedPackets] split by reason, for the post-mortem.
  final Map<FailureReason, int> failuresBy = {
    for (final r in FailureReason.values) r: 0,
  };

  /// Round-trip seconds of the last [maxLatencies] answers, for p95.
  final List<double> latencies = [];
  static const int maxLatencies = 200;

  /// 95th percentile of recent round trips, 0 before any answer.
  double get p95 {
    if (latencies.isEmpty) return 0;
    final sorted = [...latencies]..sort();
    return sorted[(sorted.length * 0.95).ceil() - 1];
  }

  /// Counts one answered request: score, points, a credit earned, and how
  /// long the round trip took. Junk earns nothing. [at] is the node that
  /// answered, for the serve pulse.
  void served(SimNode at, {double wait = 0, bool junk = false}) {
    at.lastServedAt = elapsedTime;
    if (junk) return;
    score++;
    points += 1 + combo;
    credits++;
    at.recentWaits.add(wait);
    if (at.recentWaits.length > SimNode.maxWaits) at.recentWaits.removeAt(0);
    latencies.add(wait);
    if (latencies.length > maxLatencies) latencies.removeAt(0);
  }

  /// Every request that has finished, well or badly.
  int get requestsFinished => score + droppedPackets;

  /// Requests counted against the SLA: those finished since wave 2 began.
  int get counted => wave < 2 ? 0 : requestsFinished - warmFinished;

  /// Failures counted against the SLA, same window.
  int get failed => wave < 2 ? 0 : droppedPackets - warmFailed;

  /// The failures the run may take, in 1/10000: the SLA's share of [counted],
  /// at least three whole failures, plus a second chance's [extraGrace].
  int get budgetX {
    final sla = (10000 - config.slaBp) * counted;
    return (sla > 30000 ? sla : 30000) + extraGrace;
  }

  /// The run fails one failure past the budget.
  bool get budgetSpent => failed * 10000 > budgetX;

  /// Share of the error budget left, in basis points (0..10000); the ring.
  int get errorBudgetBp =>
      (10000 - failed * 100000000 ~/ budgetX).clamp(0, 10000);

  /// Answered share of finished requests, in basis points; 10000 before any
  /// request has finished.
  int get uptimeBp =>
      requestsFinished == 0 ? 10000 : score * 10000 ~/ requestsFinished;

  /// The client behind [packet] re-sends it after an exponential backoff
  /// with seeded jitter, up to [SimulationConfig.maxRetries] times. Called
  /// wherever an accepted request is lost; a request refused at the door
  /// (no route) is not retried, so an unlinked board does not spiral. A
  /// response already on its way back, a job and junk are never re-sent.
  void scheduleRetry(Packet packet) {
    if (packet.leg != PacketLeg.request || packet.junk) return;
    if (packet.attempt >= config.maxRetries) return;
    final delay =
        config.retryBackoff *
        (1 << packet.attempt) *
        rng.range(1 - config.retryJitter, 1 + config.retryJitter);
    retries.add(
      PendingRetry(
        originId: packet.originId,
        attempt: packet.attempt + 1,
        dueAt: elapsedTime + delay,
        kind: packet.kind,
      ),
    );
  }

  /// A full box turned [packet] away: a fast no the client retries. Only
  /// the last refusal, once the retries are spent, is a failure.
  void reject(Packet packet, SimNode at) {
    at.rejectedHere++;
    at.lastFailureAt = elapsedTime;
    at.lastFailure = FailureReason.rejected;
    rejections++;
    if (packet.junk) return;
    if (packet.attempt >= config.maxRetries) {
      fail(FailureReason.rejected, 1, at.id);
      return;
    }
    scheduleRetry(packet);
  }

  /// Counts one failed request against the error budget. [at] is the node it
  /// failed on, if any, so the board can say why right where it happened.
  void fail(FailureReason reason, [int count = 1, String? at]) {
    if (count <= 0) return;
    droppedPackets += count;
    failuresBy[reason] = failuresBy[reason]! + count;
    final node = at == null ? null : nodes[at];
    if (node != null) {
      node.lastFailureAt = elapsedTime;
      node.lastFailure = reason;
    }
  }

  /// A lost packet: counted unless it is junk, and re-sent if it can be.
  void lose(Packet packet, FailureReason reason, [String? at]) {
    if (!packet.junk) fail(reason, 1, at);
    scheduleRetry(packet);
  }

  GameStatus status = GameStatus.running;

  bool get isRunning => status == GameStatus.running;
  FailureCause? failureCause;

  /// The goal's waves ended with the rest of the goal unmet (v20): the run
  /// is lost and no second chance reopens it.
  bool goalMissed = false;

  /// The goal's last wave has ended. Never true for a goal with no waves.
  bool get goalWavesDone {
    final w = goal?.waves;
    return w != null && wave > w;
  }

  /// Every crash this run, oldest first.
  final List<CrashEvent> crashLog = [];

  /// Gateway id -> simulation time it came online, for gateways the rules
  /// opened. The incident timeline starts from these.
  final Map<String, double> gatewayOpenedAt = {};

  /// Simulation time of the most recent crash, so FailureRules can space a
  /// cascade out instead of collapsing it into one tick.
  double lastCrashTime = double.negativeInfinity;

  /// Connection id -> simulation time traffic was last rerouted onto it. The
  /// renderer sweeps these so the player can see where traffic went, rather
  /// than only that it left.
  final Map<String, double> sweepLog = {};

  /// Records a reroute along [path] and drops sweeps older than [keepFor].
  void recordSweep(List<String> path, {double keepFor = 0.24}) {
    for (var i = 0; i < path.length - 1; i++) {
      final id = connectionIdBetween(path[i], path[i + 1]);
      if (id != null) sweepLog[id] = elapsedTime;
    }
    sweepLog.removeWhere((_, at) => elapsedTime - at > keepFor);
  }

  /// The link joining the two nodes either way, or null.
  String? connectionIdBetween(String aId, String bId) {
    final a = nodes[aId];
    if (a == null) return null;
    for (final cid in a.connectionIds) {
      if (connections[cid]?.other(aId) == bId) return cid;
    }
    return null;
  }

  /// Seconds until the next spawn. Owned by SpawnRules.
  double spawnCountdown = 0;
  double spikeRemaining = 0;

  /// Bumped whenever nodes/connections/packets change enough that the renderer
  /// must repaint. Cheaper than deep-comparing a frame.
  int revision = 0;

  /// BFS results keyed 'origin|destination'. Invalidated wholesale on any
  /// topology change — the graph is tens of nodes, so per-edge invalidation
  /// would cost more bookkeeping than it saves.
  final Map<String, List<String>?> _pathCache = {};
  int _nextId = 0;

  /// What wins the run, or null for an endless run that can only be lost.
  final Objective? goal;

  SimulationState({
    required this.seed,
    this.config = const SimulationConfig(),
    this.goal,
    this.strict = false,
  }) : rng = SeededRandom(seed);

  /// Server replay: a command the live game would have refused throws
  /// instead of applying, so an edited log cannot rank.
  final bool strict;

  String nextId(String prefix) => '${prefix}_${_nextId++}';

  /// A short, readable id for a new node: `api-3`, `db-1`. Numbered per type so
  /// the post-mortem reads like a real system rather than a packet counter.
  /// Scans for the first free number because a resumed run rebuilds its nodes
  /// from recorded ids without touching any counter.
  String nextNodeId(NodeType type) {
    final prefix = switch (type) {
      NodeType.gateway => 'gw',
      NodeType.edge => 'edge',
      NodeType.loadBalancer => 'lb',
      NodeType.service => 'api',
      NodeType.cache => 'cache',
      NodeType.queue => 'queue',
      NodeType.database => 'db',
      NodeType.firewall => 'fw',
      NodeType.monitoring => 'mon',
    };
    for (var n = 1; ; n++) {
      if (!nodes.containsKey('$prefix-$n')) return '$prefix-$n';
    }
  }

  /// The box on the tile [at] falls on, or null when that tile is free.
  SimNode? nodeOnTile(Vec2 at) {
    final tile = config.snapToTile(at);
    for (final n in nodes.values) {
      if (config.snapToTile(n.position) == tile) return n;
    }
    return null;
  }

  void addNode(SimNode node) {
    node.bornAt = elapsedTime;
    nodes[node.id] = node;
    invalidatePaths();
  }

  /// Null when [fromId] may be linked to [toId] now; otherwise why not.
  String? cannotConnect(String fromId, String toId) {
    final a = nodes[fromId], b = nodes[toId];
    if (a == null || b == null) return 'No such box';
    if (fromId == toId) return 'A box cannot link to itself';
    if (areConnected(fromId, toId)) return 'Already connected';
    if (a.type == NodeType.database && b.type == NodeType.database) {
      return a.isReplica && !b.isReplica && a.primaryId == b.id
          ? null
          : 'A database answers; it sends nothing on. Only a replica links '
                'to its primary.';
    }
    return canLink(a.type, b.type) ? null : whyNoLink(a.type, b.type);
  }

  void addConnection(Connection c) {
    // The same link twice (a log that carries the starting board) is the
    // same board, not a refusal.
    if (connections.containsKey(c.id)) return;
    if (strict && cannotConnect(c.fromId, c.toId) != null) {
      throw StateError('link ${c.fromId} to ${c.toId} refused');
    }
    c.bornAt = elapsedTime;
    connections[c.id] = c;
    nodes[c.fromId]?.connectionIds.add(c.id);
    nodes[c.toId]?.connectionIds.add(c.id);
    invalidatePaths();
  }

  void removeNode(String id) {
    final node = nodes.remove(id);
    if (node == null) return;
    for (final cid in node.connectionIds.toList()) {
      removeConnection(cid);
    }
    // A replica whose primary is gone is just a database now.
    for (final n in nodes.values) {
      if (n.primaryId == id) n.primaryId = null;
    }
    _resettleAfterLoss(id);
    invalidatePaths();
  }

  /// Rehomes the requests that were counting on [goneId], which has just left
  /// the board.
  ///
  /// A request whose destination is still reachable another way is rerouted
  /// rather than destroyed: removing a node is a real operational decision, not
  /// a guaranteed loss of everything in flight. A request that cannot be
  /// rehomed is counted as dropped and pulled out of every queue — a queue
  /// holding a dead id reports depth the node is not carrying, and would be
  /// charged health for it.
  void _resettleAfterLoss(String goneId) {
    final lost = <String>{};
    for (final packet in packets.values) {
      final at = packet.path.indexOf(goneId);
      // Already past it: this request never needs the node again.
      if (at < 0 || at < packet.hop) continue;
      if (at == packet.hop) {
        // It was sitting on the node that went away.
        lost.add(packet.id);
        continue;
      }
      final reroute =
          packet.destinationId == goneId || packet.serviceId == goneId
          ? null
          : routeFor(packet, packet.currentNodeId);
      if (reroute == null) {
        lost.add(packet.id);
        continue;
      }
      // A queued packet stays queued where it is; only the road ahead changes.
      packet.path = reroute;
      packet.hop = 0;
      packet.progress = 0;
      recordSweep(reroute);
    }
    if (lost.isEmpty) return;
    for (final pid in lost) {
      lose(packets[pid]!, FailureReason.dropped);
    }
    packets.removeWhere((pid, _) => lost.contains(pid));
    for (final node in nodes.values) {
      node.queue.removeWhere(lost.contains);
    }
  }

  void removeConnection(String id) {
    final c = connections.remove(id);
    if (c == null) return;
    nodes[c.fromId]?.connectionIds.remove(id);
    nodes[c.toId]?.connectionIds.remove(id);
    invalidatePaths();
  }

  void invalidatePaths() {
    _pathCache.clear();
    revision++;
  }

  /// Shortest path over live nodes along the links' direction, or null if
  /// unreachable. Cached until the topology or any node's crash status
  /// changes. [backwards] walks links the other way: the road a response
  /// takes home.
  ///
  /// With [avoidStrained] the walk first tries to route only through healthy
  /// nodes — what a load balancer's health checks buy — and falls back to the
  /// plain shortest path when no such route exists, because refusing to route at
  /// all would be worse than routing through a busy node.
  List<String>? findPath(
    String fromId,
    String toId, {
    bool avoidStrained = false,
    bool backwards = false,
  }) {
    final key = '$fromId|$toId|$avoidStrained|$backwards';
    if (_pathCache.containsKey(key)) return _pathCache[key];
    final path =
        (avoidStrained
            ? _bfs(fromId, toId, healthyOnly: true, backwards: backwards)
            : null) ??
        _bfs(fromId, toId, backwards: backwards);
    _pathCache[key] = path;
    return path;
  }

  /// A fresh path for [packet] from [fromId]: through its service if it has
  /// not been processed yet, then to its destination. Null if either leg is
  /// cut.
  List<String>? routeFor(
    Packet packet,
    String fromId, {
    bool avoidStrained = false,
  }) {
    if (packet.destinationId.isEmpty) return null;
    return routeVia(
      fromId,
      packet.serviceId,
      packet.destinationId,
      avoidStrained: avoidStrained,
      backwards: packet.isResponse,
    );
  }

  /// Path from [fromId] to [toId], passing through [viaId] when given.
  List<String>? routeVia(
    String fromId,
    String? viaId,
    String toId, {
    bool avoidStrained = false,
    bool backwards = false,
  }) {
    if (viaId == null || viaId == fromId) {
      return findPath(
        fromId,
        toId,
        avoidStrained: avoidStrained,
        backwards: backwards,
      );
    }
    final first = findPath(
      fromId,
      viaId,
      avoidStrained: avoidStrained,
      backwards: backwards,
    );
    if (first == null) return null;
    final second = findPath(
      viaId,
      toId,
      avoidStrained: avoidStrained,
      backwards: backwards,
    );
    if (second == null) return null;
    return [...first, ...second.skip(1)];
  }

  List<String>? _bfs(
    String fromId,
    String toId, {
    bool healthyOnly = false,
    bool backwards = false,
  }) {
    if (fromId == toId) return [fromId];
    if (!nodes.containsKey(fromId) || !nodes.containsKey(toId)) return null;
    final previous = <String, String>{};
    final visited = {fromId};
    final frontier = <String>[fromId];
    while (frontier.isNotEmpty) {
      final currentId = frontier.removeAt(0);
      final current = nodes[currentId]!;
      // Sorted so the walk order — and therefore the chosen path among equals —
      // does not depend on Set iteration order.
      for (final cid in current.connectionIds.toList()..sort()) {
        final c = connections[cid];
        if (c == null) continue;
        // Follow the arrow: out of this node, or into it on the way back.
        final neighbourId = backwards
            ? (c.toId == currentId ? c.fromId : null)
            : (c.fromId == currentId ? c.toId : null);
        if (neighbourId == null || visited.contains(neighbourId)) continue;
        final neighbour = nodes[neighbourId];
        if (neighbour == null) continue;
        if (neighbourId != toId &&
            (!neighbour.acceptsTraffic || !neighbour.forwards)) {
          continue;
        }
        if (healthyOnly &&
            neighbourId != toId &&
            (neighbour.status == NodeStatus.warning ||
                neighbour.status == NodeStatus.critical)) {
          continue;
        }
        visited.add(neighbourId);
        previous[neighbourId] = currentId;
        if (neighbourId == toId) return _unwind(previous, fromId, toId);
        frontier.add(neighbourId);
      }
    }
    return null;
  }

  List<String> _unwind(Map<String, String> previous, String from, String to) {
    final path = <String>[to];
    var cursor = to;
    while (cursor != from) {
      cursor = previous[cursor]!;
      path.add(cursor);
    }
    return path.reversed.toList();
  }

  /// True when a live link joins the two nodes, either way. Checked before a
  /// packet is released so traffic can never cross a connection the player
  /// deleted.
  bool areConnected(String aId, String bId) =>
      connectionIdBetween(aId, bId) != null;

  /// Live boxes one link downstream of [id].
  Iterable<SimNode> outgoing(String id) sync* {
    final node = nodes[id];
    if (node == null) return;
    for (final cid in node.connectionIds.toList()..sort()) {
      final c = connections[cid];
      if (c == null || c.fromId != id) continue;
      final n = nodes[c.toId];
      if (n != null) yield n;
    }
  }

  Iterable<SimNode> get gateways =>
      nodes.values.where((n) => n.type == NodeType.gateway);

  /// Gateways with no route to any service that reaches storage: every
  /// request they send fails. The board pulses them and the report blames them.
  List<String> unlinkedGateways() => [
    for (final g in gateways)
      if (!nodes.values.any(
        (svc) =>
            svc.canServe &&
            findPath(g.id, svc.id) != null &&
            nodes.values.any(
              (db) =>
                  db.type == NodeType.database &&
                  findPath(svc.id, db.id) != null,
            ),
      ))
        g.id,
  ];
}
