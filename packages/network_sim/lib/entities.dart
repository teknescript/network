import 'upgrades.dart';
import 'vec2.dart';

/// The boxes a system is made of, in the order a request meets them. A
/// gateway is the door: where a region's users come in. The rest is the
/// player's. A firewall sits right after a door and drops attack traffic;
/// monitoring carries nothing and turns on the telemetry. Those two are
/// last so the older types keep their order.
enum NodeType {
  gateway,
  edge,
  loadBalancer,
  service,
  cache,
  queue,
  database,
  firewall,
  monitoring,
}

/// Why a request failed. The post-mortem leads with the biggest bucket.
enum FailureReason {
  /// A gateway had no route to a service, or a service no route to storage.
  noRoute,

  /// The request waited longer than its timeout budget.
  timeout,

  /// A node crashed or was removed while holding it, a circuit breaker shed
  /// it, or a balancer without health checks sent it to a dead box.
  dropped,

  /// Turned away by a full queue (a 503) for the last time: the client had
  /// retried as often as it would.
  rejected,
}

/// Visual + rules state of a node. Ordered by severity; renderer maps each to a
/// ring style and fill pattern (design system §06).
enum NodeStatus { healthy, loaded, warning, critical, crashed, recovering }

/// What a request does. Reads can be answered by a copy (a cache, a
/// replica); writes must reach the primary database or a queue.
enum RequestKind { read, write }

/// Where a packet is in its life. A request goes out, is answered somewhere,
/// and comes back as a response along the same links. A job is a queued
/// write on its way from the queue to storage after the user already got
/// their answer.
enum PacketLeg { request, response, job }

/// Mutable node. Rules mutate in place; the render frame copies what it needs.
class SimNode {
  final String id;
  final NodeType type;
  Vec2 position;
  final int maxQueue;

  /// Packets/second this node forwards or answers.
  final double drainRate;

  /// Packet ids waiting here, FIFO.
  final List<String> queue = [];
  double health;

  /// Every link touching this node, in or out.
  final Set<String> connectionIds = {};

  /// Installed modifiers. Every derived stat below is read through this list
  /// rather than being baked into the node at install time, so an upgrade can
  /// never drift out of sync with the spec that describes it.
  final List<UpgradeId> upgrades = [];

  /// Seconds left before a crashed node returns as `recovering` -> `healthy`.
  double crashCooldown = 0;

  /// Simulation time this node crashed, for the collapse animation. Null once
  /// it has recovered.
  double? crashedAt;

  /// Simulation time an upgrade was last installed here, for the install flash.
  double? lastUpgradeAt;

  /// Simulation time this node was bought. Null for nodes the game placed,
  /// which refund nothing when removed.
  double? placedAt;

  /// The tick it was bought on (null when the game placed it), and every
  /// credit spent on it since: its price (with any emergency surcharge),
  /// repairs, tiers and upgrades. Removed within
  /// [SimulationConfig.undoTicks] of [placedTick], all of [spent] comes back.
  int? placedTick;
  int spent = 0;

  /// Simulation time this node appeared on the board, bought or not. Drives
  /// the drop-in animation.
  double bornAt = 0;

  /// Simulation time this node last answered a request, for the serve pulse.
  double? lastServedAt;

  /// The most recent request that failed on this node, and when. Drives the
  /// failure badge.
  double? lastFailureAt;
  FailureReason? lastFailure;

  /// Boosted until this simulation time; boostable again from [boostReadyAt].
  double boostUntil = double.negativeInfinity;
  double boostReadyAt = 0;

  /// Seconds until this gateway sends its next request. Gateways only.
  double spawnCountdown = 0;

  /// Which linked box this gateway sends to next. A gateway knows nothing
  /// about queues: without a balancer it just takes turns.
  int rrCursor = 0;

  /// For a read replica: the database it copies. Null on every other node.
  String? primaryId;

  /// Offline for maintenance until this simulation time. Refuses traffic,
  /// keeps its health.
  double? maintenanceUntil;

  /// Running at half speed until this simulation time: a bad deploy or a
  /// slow dependency.
  double? slowUntil;

  /// A cache whose entries all expired at once: every read misses until
  /// this simulation time.
  double? stampedeUntil;

  /// A gateway under attack until this simulation time: junk requests
  /// arrive beside the real ones.
  double? ddosUntil;

  /// Simulation time of the last write this database took. A replica of it
  /// is lagging while that is recent.
  double? lastWriteAt;

  /// Writes to the storage behind this cache, decaying: each one makes a
  /// cached answer stale, so the hit rate falls while writes are busy.
  double staleness = 0;

  /// A memory leak: health drains while it runs and nothing heals it. A
  /// restart or a crash clears it.
  bool leaking = false;

  /// An unpatched vulnerability, exploited at this tick unless patched
  /// first. Null when there is none.
  int? cveDueTick;

  /// Offline because it is being patched. The window is [maintenanceUntil],
  /// which is the offline window whatever the reason; this says why.
  bool patching = false;

  bool get hasCve => cveDueTick != null;

  /// T1..T3, and what that tier makes of the box's capacity and drain, in
  /// percent (from [SimulationConfig.tierPercent] when it was bought).
  int tier = 1;
  int tierPercent = 100;

  bool get inMaintenance => maintenanceUntil != null;
  bool get slowed => slowUntil != null;
  bool get stampeded => stampedeUntil != null;
  bool get underAttack => ddosUntil != null;

  bool get isReplica => primaryId != null;

  /// Whether a request of [kind] may end here. Databases answer; a replica
  /// answers reads alone.
  bool serves(RequestKind kind) =>
      type == NodeType.database && (kind == RequestKind.read || !isReplica);

  /// Requests that timed out while queued here. The incident report blames the
  /// node with the most.
  int timeoutsHere = 0;

  /// Requests this node turned away because its queue was full.
  int rejectedHere = 0;

  /// Seconds the last [maxWaits] requests answered here took end to end,
  /// oldest first. The inspector's sparkline.
  final List<double> recentWaits = [];
  static const int maxWaits = 30;

  double get meanWait => recentWaits.isEmpty
      ? 0
      : recentWaits.reduce((a, b) => a + b) / recentWaits.length;

  /// Whether one more request fits in the queue.
  bool get hasRoom => queue.length < capacity;

  /// Fractional packets this node has earned the right to forward. At 60Hz a
  /// drain rate of 6/s is 0.1 packets per tick, so the credit has to carry
  /// across ticks or nothing would ever leave the queue.
  double drainCredit = 0;

  /// A firewall's junk it may still drop on arrival, refilled at its drain
  /// rate up to one second's worth. Junk past the cap gets through.
  double blockCredit = 0;
  NodeStatus status = NodeStatus.healthy;

  SimNode({
    required this.id,
    required this.type,
    required this.position,
    required this.maxQueue,
    required this.drainRate,
    this.health = 100,
  });

  Iterable<UpgradeSpec> get _specs => upgrades.map(Upgrades.byId);

  double _product(double Function(UpgradeSpec) field) {
    var out = 1.0;
    for (final spec in _specs) {
      out *= field(spec);
    }
    return out;
  }

  double _sum(double Function(UpgradeSpec) field) {
    var out = 0.0;
    for (final spec in _specs) {
      out += field(spec);
    }
    return out;
  }

  bool _any(bool Function(UpgradeSpec) field) => _specs.any(field);

  /// Queue depth this node can hold, after upgrades.
  int get capacity =>
      (maxQueue * _product((s) => s.capacityMultiplier) * _tierScale).round();

  /// 1 at T1 exactly, so a T1 box computes what it always did.
  double get _tierScale => tierPercent == 100 ? 1 : tierPercent / 100;

  /// Health this node can heal back up to. Several upgrades buy throughput by
  /// lowering it, which is how a heavily upgraded node becomes brittle.
  double get healthCeiling => 100 * _product((s) => s.healthCeilingMultiplier);

  double get healthRegenMultiplier => _product((s) => s.healthRegenMultiplier);

  /// How long a request may wait here, relative to its budget: 0.85 spends
  /// the budget 1/0.85 times as fast while this node holds it.
  double get timeoutMultiplier => _product((s) => s.timeoutMultiplier);

  /// Drops traffic bound for a failing neighbour instead of queueing for it.
  bool get breaksCircuit => _any((s) => s.breaksCircuit);

  /// A balancer that pings its targets and skips the dead and the slow.
  bool get checksHealth => _any((s) => s.checksHealth);

  /// A gateway that drops junk at the door.
  bool get limitsRate => _any((s) => s.limitsRate);

  /// Packets per second this node forwards, after upgrades and incidents.
  double get effectiveDrain =>
      drainRate *
      _product((s) => s.drainMultiplier) *
      (slowed ? 0.5 : 1) *
      _tierScale;

  /// Share of reads this cache answers, after upgrades, the stampede and
  /// the writes that made its answers stale.
  double get hitRate {
    if (type != NodeType.cache || stampeded) return 0;
    final base = (0.6 + _sum((s) => s.cacheHitRate)).clamp(0.0, 0.95);
    return (base - staleness.clamp(0, base)).clamp(0.0, 0.95);
  }

  /// Share of reads this edge answers before they reach the system.
  double get edgeHitRate => type == NodeType.edge
      ? (0.35 + _sum((s) => s.edgeHitRate)).clamp(0.0, 0.9)
      : 0;

  bool get isCrashed => status == NodeStatus.crashed;
  bool get acceptsTraffic =>
      status != NodeStatus.crashed &&
      status != NodeStatus.recovering &&
      !inMaintenance;

  /// Runs the application stage of a request. Every request passes through
  /// one service before storage.
  bool get canServe => type == NodeType.service;

  /// Passes traffic on. A gateway starts a path, storage ends one, a cache
  /// forwards its misses, a queue hands jobs to a worker.
  bool get forwards =>
      type == NodeType.edge ||
      type == NodeType.firewall ||
      type == NodeType.loadBalancer ||
      type == NodeType.service ||
      type == NodeType.cache ||
      type == NodeType.queue;

  /// 0..1 queue pressure. Drives the node's arc gauge.
  double get load => capacity == 0 ? 0 : queue.length / capacity;

  /// Seconds of work queued behind this node: the bottleneck measure (a
  /// full slow box hurts more than a full fast one). Read by the bots and
  /// by the paid hint (F-12). Reading only; no rule uses it.
  double get backlog =>
      queue.length / (effectiveDrain <= 0 ? 0.01 : effectiveDrain);
}

/// One link, from [fromId] to [toId]: the way requests flow. Responses come
/// back along it the other way.
class Connection {
  final String id;
  final String fromId;
  final String toId;

  /// Scales [SimulationConfig.linkCapacity]: how many packets this link
  /// carries at once. A thin link backs up the node behind it.
  final double capacityMultiplier;

  /// Packets on the wire right now, both ways. Recounted every step by
  /// RoutingRules.
  int inFlight = 0;

  /// Simulation time this link appeared, for the draw-in animation.
  double bornAt = 0;

  Connection({
    required this.id,
    required this.fromId,
    required this.toId,
    this.capacityMultiplier = 1.0,
  });

  String other(String nodeId) => nodeId == fromId ? toId : fromId;
}

/// In-flight or queued request.
class Packet {
  final String id;

  /// The gateway this request came in by, and goes back to.
  final String originId;

  /// Where this leg ends: the box that will answer, or the origin on the
  /// way back. Empty while a job waits for a worker.
  String destinationId;

  /// The service this request must visit before storage. Cleared once it
  /// has been processed there; reroutes keep honouring it until then.
  String? serviceId;

  /// Node ids from this leg's start to its end, recomputed on reroute.
  List<String> path;

  /// Index in [path] of the node this packet last left.
  int hop;

  /// 0..1 along the current segment. 1.0 means "queued at path[hop + 1]".
  double progress;
  double timeoutBudget;

  /// 0 small, 1 medium, 2 large — maps to size.packet.s/m/l.
  final int payloadSize;

  /// 0 for a fresh request, n for the client's n-th retry of it.
  final int attempt;
  final RequestKind kind;
  PacketLeg leg;

  /// The node that answered this request, once one has.
  String? answeredById;

  /// Junk from an attack: takes room, earns nothing, counts for nothing when
  /// it fails.
  final bool junk;

  Packet({
    required this.id,
    required this.originId,
    required this.destinationId,
    this.serviceId,
    required this.path,
    required this.timeoutBudget,
    this.payloadSize = 0,
    this.attempt = 0,
    this.kind = RequestKind.read,
    this.leg = PacketLeg.request,
    this.junk = false,
    this.hop = 0,
    this.progress = 0,
  });

  String get currentNodeId => path[hop];
  String? get nextNodeId => hop + 1 < path.length ? path[hop + 1] : null;
  bool get arrived => hop >= path.length - 1;
  bool get isResponse => leg == PacketLeg.response;
  bool get isJob => leg == PacketLeg.job;
}

/// Which links may be drawn, from [from] to [to]. Requests flow door →
/// (edge) → (balancer) → service → cache or queue or storage, a queue →
/// storage (its consumers), so a link that
/// could never carry one is refused rather than drawn and left idle.
/// `database → database` is a replica's link to its primary, checked
/// further by [SimulationState.canConnect].
bool canLink(NodeType from, NodeType to) => switch (from) {
  NodeType.gateway =>
    to == NodeType.firewall ||
        to == NodeType.edge ||
        to == NodeType.loadBalancer ||
        to == NodeType.service,
  NodeType.edge => to == NodeType.loadBalancer || to == NodeType.service,
  NodeType.loadBalancer => to == NodeType.service,
  NodeType.service =>
    to == NodeType.service ||
        to == NodeType.cache ||
        to == NodeType.queue ||
        to == NodeType.database,
  NodeType.cache => to == NodeType.database,
  NodeType.queue => to == NodeType.database || to == NodeType.service,
  NodeType.database => to == NodeType.database,
  NodeType.firewall =>
    to == NodeType.edge ||
        to == NodeType.loadBalancer ||
        to == NodeType.service,
  // Watches every box; carries no traffic, so it takes no links.
  NodeType.monitoring => false,
};

/// Why [from] cannot be linked to [to], in one plain sentence for the player.
String whyNoLink(NodeType from, NodeType to) {
  if (from == NodeType.monitoring || to == NodeType.monitoring) {
    return 'Monitoring watches every box from where it is; it carries no '
        'traffic and takes no links.';
  }
  if (canLink(to, from)) {
    return 'Requests flow the other way: link from ${_name(to)} to ${_name(from)}.';
  }
  return switch (from) {
    NodeType.gateway =>
      'A gateway sends to a firewall, an edge, a load balancer or a '
          'service. '
          'Put one between it and ${_name(to)}.',
    NodeType.edge => 'An edge forwards to a load balancer or a service.',
    NodeType.loadBalancer => 'A load balancer sends only to services.',
    NodeType.service =>
      'A service talks to services, a cache, a queue or a database.',
    NodeType.cache => 'A cache fetches its misses from a database.',
    NodeType.queue => 'A queue drains its jobs to a database, or to a service.',
    NodeType.database =>
      'A database answers; it sends nothing on. Only a replica links to '
          'its primary.',
    NodeType.firewall =>
      'A firewall sits after a gateway and sends to an edge, a load balancer '
          'or a service.',
    NodeType.monitoring => 'Monitoring takes no links.',
  };
}

String _name(NodeType t) => switch (t) {
  NodeType.gateway => 'a gateway',
  NodeType.edge => 'an edge',
  NodeType.loadBalancer => 'a load balancer',
  NodeType.service => 'a service',
  NodeType.cache => 'a cache',
  NodeType.queue => 'a queue',
  NodeType.database => 'a database',
  NodeType.firewall => 'a firewall',
  NodeType.monitoring => 'monitoring',
};

/// A client waiting out its backoff before re-sending a failed request.
class PendingRetry {
  const PendingRetry({
    required this.originId,
    required this.attempt,
    required this.dueAt,
    this.kind = RequestKind.read,
  });

  final String originId;
  final int attempt;
  final double dueAt;
  final RequestKind kind;
}
