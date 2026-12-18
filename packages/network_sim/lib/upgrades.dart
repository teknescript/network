import 'entities.dart';

/// Identifies an upgrade. An enum rather than a string so a save holding an
/// upgrade this build no longer ships fails loudly at load instead of silently
/// becoming a no-op modifier.
enum UpgradeId {
  // gateway
  rateLimit,
  tlsOffload,
  // edge
  compression,
  prefetch,
  // load balancer
  healthChecks,
  stickySessions,
  // service
  autoscale,
  circuitBreaker,
  // cache
  longerTtl,
  biggerCache,
  // queue
  moreWorkers,
  batching,
  // database
  dbIndex,
  connectionPooling,
}

/// One installable modifier, bought on the box it fits.
///
/// Every upgrade carries a cost as well as a gain: an upgrade that is purely
/// positive is not a decision, it is a delay before an obvious tap.
class UpgradeSpec {
  const UpgradeSpec({
    required this.id,
    required this.name,
    required this.scope,
    required this.effect,
    required this.gain,
    required this.cost,
    required this.unlockChapter,
    required this.note,
    this.drainMultiplier = 1.0,
    this.capacityMultiplier = 1.0,
    this.healthCeilingMultiplier = 1.0,
    this.healthRegenMultiplier = 1.0,
    this.timeoutMultiplier = 1.0,
    this.cacheHitRate = 0.0,
    this.edgeHitRate = 0.0,
    this.breaksCircuit = false,
    this.checksHealth = false,
    this.limitsRate = false,
  });

  final UpgradeId id;
  final String name;

  /// The node type this can be installed on.
  final NodeType scope;

  /// One plain-language sentence. A player who has never deployed anything must
  /// still understand what this does.
  final String effect;

  /// Exactly two numeric deltas, shown on the card as (value, label).
  final (String, String) gain;
  final (String, String) cost;

  /// The chapter whose levels teach this; for sale from there on.
  final int unlockChapter;

  /// Field note shown when this unlocks: what the technique is in real
  /// systems and why engineers accept its cost. Plain language, no jargon the
  /// game has not already shown.
  final String note;

  final double drainMultiplier;
  final double capacityMultiplier;
  final double healthCeilingMultiplier;
  final double healthRegenMultiplier;
  final double timeoutMultiplier;

  /// Added to a cache's hit rate.
  final double cacheHitRate;

  /// Added to an edge's hit rate.
  final double edgeHitRate;

  /// Drops traffic bound for a failing neighbour instead of queueing for it,
  /// trading throughput for a shorter cascade.
  final bool breaksCircuit;

  /// A balancer that skips dead and slow targets.
  final bool checksHealth;

  /// A gateway that drops junk requests at the door.
  final bool limitsRate;
}

/// Two per box type. In-binary constants; the shape is remote-config ready.
abstract final class Upgrades {
  static const all = <UpgradeSpec>[
    UpgradeSpec(
      id: UpgradeId.rateLimit,
      name: 'Rate limit',
      scope: NodeType.gateway,
      effect: 'Drops junk traffic at the door before it takes any room.',
      gain: ('Drops', 'Attack traffic'),
      cost: ('−10%', 'Throughput'),
      unlockChapter: 21,
      note: 'A rate limiter counts requests per client and refuses the ones over a line. It is the first defence against a flood, and it costs a little time on every request to count them.',
      drainMultiplier: 0.90,
      limitsRate: true,
    ),
    UpgradeSpec(
      id: UpgradeId.tlsOffload,
      name: 'TLS offload',
      scope: NodeType.gateway,
      effect: 'Handles encryption at the door, so the door passes on faster.',
      gain: ('+30%', 'Throughput'),
      cost: ('−15%', 'Queue room'),
      unlockChapter: 6,
      note: 'Encrypting every connection is real work. Doing it once at the door with hardware built for it frees everything behind. The door itself has less room to spare for waiting requests.',
      drainMultiplier: 1.30,
      capacityMultiplier: 0.85,
    ),
    UpgradeSpec(
      id: UpgradeId.compression,
      name: 'Compression',
      scope: NodeType.edge,
      effect: 'Shrinks answers, so the edge passes more of them on.',
      gain: ('+30%', 'Throughput'),
      cost: ('−8%', 'Max health'),
      unlockChapter: 21,
      note: 'Smaller answers cross the wire faster. Compressing them costs CPU on the box doing it.',
      drainMultiplier: 1.30,
      healthCeilingMultiplier: 0.92,
    ),
    UpgradeSpec(
      id: UpgradeId.prefetch,
      name: 'Prefetch',
      scope: NodeType.edge,
      effect: 'Keeps more popular answers at the edge.',
      gain: ('+15%', 'Reads answered at edge'),
      cost: ('−20%', 'Queue room'),
      unlockChapter: 21,
      note: 'Fetching popular content before anyone asks keeps it ready at the edge. The room it takes is room not spent on waiting requests.',
      edgeHitRate: 0.15,
      capacityMultiplier: 0.80,
    ),
    UpgradeSpec(
      id: UpgradeId.healthChecks,
      name: 'Health checks',
      scope: NodeType.loadBalancer,
      effect: 'Skips dead and slow services when choosing where to send.',
      gain: ('Avoids', 'Dead and slow boxes'),
      cost: ('−5%', 'Throughput'),
      unlockChapter: 6,
      note: 'A load balancer pings each server and stops sending traffic to ones that do not answer. Without it, a balancer keeps sending to a dead box and every one of those requests is lost. The pings cost a little throughput.',
      drainMultiplier: 0.95,
      checksHealth: true,
    ),
    UpgradeSpec(
      id: UpgradeId.stickySessions,
      name: 'Sticky sessions',
      scope: NodeType.loadBalancer,
      effect: 'Sends each user to the same service, so less is re-done.',
      gain: ('+25%', 'Queue room'),
      cost: ('−10%', 'Throughput'),
      unlockChapter: 6,
      note: 'Sending a user back to the server that already knows them saves work, at the price of uneven load: a busy server stays busy because its users stay with it.',
      capacityMultiplier: 1.25,
      drainMultiplier: 0.90,
    ),
    UpgradeSpec(
      id: UpgradeId.autoscale,
      name: 'Autoscale',
      scope: NodeType.service,
      effect: 'Adds capacity when busy, so the box drains faster under load.',
      gain: ('+30%', 'Throughput'),
      cost: ('−10%', 'Max health'),
      unlockChapter: 6,
      note: 'Autoscaling starts more copies of a service when load rises. It is the cloud\'s best trick, and it has a lag: the new copies arrive after the rush began, and they cost money every minute they run.',
      drainMultiplier: 1.30,
      healthCeilingMultiplier: 0.90,
    ),
    UpgradeSpec(
      id: UpgradeId.circuitBreaker,
      name: 'Circuit breaker',
      scope: NodeType.service,
      effect:
          'Drops traffic to a failing neighbour instead of queueing for it.',
      gain: ('−1', 'Cascade depth'),
      cost: ('−5%', 'Throughput'),
      unlockChapter: 21,
      note: 'Named after the switch in your fuse box. When a dependency keeps failing, the breaker trips and requests fail fast instead of piling up waiting for it. You lose some requests on purpose, but the failure stays in one place instead of spreading.',
      drainMultiplier: 0.95,
      breaksCircuit: true,
    ),
    UpgradeSpec(
      id: UpgradeId.longerTtl,
      name: 'Longer TTL',
      scope: NodeType.cache,
      effect: 'Keeps answers longer, so more reads hit the cache.',
      gain: ('+15%', 'Hit rate'),
      cost: ('Staler', 'Answers'),
      unlockChapter: 11,
      note: 'Time to live is how long a cached answer is trusted. Longer means more hits and more chances to serve something that has since changed.',
      cacheHitRate: 0.15,
      timeoutMultiplier: 0.95,
    ),
    UpgradeSpec(
      id: UpgradeId.biggerCache,
      name: 'Bigger cache',
      scope: NodeType.cache,
      effect: 'More memory: more answers kept, more room to wait.',
      gain: ('+50%', 'Queue room'),
      cost: ('−10%', 'Throughput'),
      unlockChapter: 11,
      note: 'A bigger cache holds more answers and evicts fewer. A bigger anything is slower to search.',
      capacityMultiplier: 1.5,
      drainMultiplier: 0.90,
    ),
    UpgradeSpec(
      id: UpgradeId.moreWorkers,
      name: 'More workers',
      scope: NodeType.queue,
      effect: 'More consumers drain the queue faster.',
      gain: ('+60%', 'Throughput'),
      cost: ('−10%', 'Max health'),
      unlockChapter: 16,
      note: 'A queue is only as fast as the workers reading it. More workers drain it faster and hit storage harder.',
      drainMultiplier: 1.6,
      healthCeilingMultiplier: 0.90,
    ),
    UpgradeSpec(
      id: UpgradeId.batching,
      name: 'Batching',
      scope: NodeType.queue,
      effect: 'Groups jobs, so the queue holds more before it fills.',
      gain: ('+50%', 'Queue room'),
      cost: ('+15%', 'Latency'),
      unlockChapter: 16,
      note: 'Writing jobs to storage in batches is far cheaper per job. Each job waits for its batch to fill.',
      capacityMultiplier: 1.5,
      timeoutMultiplier: 0.85,
    ),
    UpgradeSpec(
      id: UpgradeId.dbIndex,
      name: 'Index',
      scope: NodeType.database,
      effect: 'Finds rows faster, so reads and writes finish sooner.',
      gain: ('+25%', 'Throughput'),
      cost: ('−10%', 'Queue room'),
      unlockChapter: 11,
      note: 'An index is a sorted copy of one column. Lookups skip the full scan; every write updates the copy too, and the copy takes memory.',
      drainMultiplier: 1.25,
      capacityMultiplier: 0.90,
    ),
    UpgradeSpec(
      id: UpgradeId.connectionPooling,
      name: 'Connection pooling',
      scope: NodeType.database,
      effect: 'Reuses open connections instead of opening one per request.',
      gain: ('+40%', 'Queue room'),
      cost: ('−8%', 'Max health'),
      unlockChapter: 11,
      note: 'Opening a database connection is slow: a handshake, a login, memory on the server. A pool keeps a few open and lends them out. The catch: a pool is shared state, and when it holds a broken connection, every request waiting on it suffers at once.',
      capacityMultiplier: 1.4,
      healthCeilingMultiplier: 0.92,
    ),
  ];

  static UpgradeSpec byId(UpgradeId id) =>
      all.firstWhere((spec) => spec.id == id);

  /// Upgrades for sale in [chapter]. Endless sells them all.
  static List<UpgradeId> poolFor(int chapter) => [
    for (final spec in all)
      if (spec.unlockChapter <= chapter) spec.id,
  ];

  static List<UpgradeSpec> forScope(NodeType type) =>
      all.where((spec) => spec.scope == type).toList(growable: false);
}
