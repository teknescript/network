import 'dart:convert';

import 'entities.dart';
import 'incidents.dart';
import 'upgrades.dart';
import 'vec2.dart';

/// Basis points as a percentage with one decimal, rounded down: 9950 reads
/// "99.5". Down, so an uptime just under the SLA never reads as meeting it.
String bpText(int bp) => '${bp ~/ 100}.${bp % 100 ~/ 10}';

/// Every tunable number the simulation reads. Defaults are the endless run;
/// a level overrides only the numbers its lesson needs. Plain fields, no
/// logic, so the shape stays remote-config friendly.
class SimulationConfig {
  const SimulationConfig({
    this.baseSpawnInterval = 1.10,
    this.spawnIntervalDecay = 0.88,
    this.minSpawnInterval = 0.06,
    this.lateDecayFromWave = 8,
    this.lateSpawnIntervalDecay = 0.96,
    this.spawnJitter = 0.25,
    this.maxRetries = 2,
    this.retryBackoff = 1.5,
    this.retryJitter = 0.5,
    this.spikeMultiplier = 2.6,
    this.spikeDuration = 6.0,
    this.waveDuration = 20.0,
    this.spikeLeadTime = 8.0,
    this.packetSpeed = 160.0,
    this.balancerSpeedup = 3.0,
    this.timeoutBudget = 10.0,
    this.overloadHealthDrain = 14.0,
    this.healRate = 3.5,
    this.overloadThreshold = 0.85,
    this.healThreshold = 0.60,
    this.timeoutHealthPenalty = 2.0,
    this.crashCooldown = 8.0,
    this.crashStagger = 0.06,
    this.firstNewGatewayWave = 2,
    this.wavesPerNewGateway = 3,
    this.boardLeft = 40,
    this.boardTop = 40,
    this.boardRight = 340,
    this.boardBottom = 440,
    this.tile = 48,
    this.gatewayWarmup = 8,
    this.gatewayClearance = 112,
    this.boostMultiplier = 2,
    this.boostDuration = 5,
    this.boostCooldown = 20,
    this.rebootPerTap = 1,
    this.slaBp = 9950,
    this.errorGrace = 100,
    this.upgradePool,
    this.shop,
    this.incidents = const [],
    this.randomIncidentsFromWave = 0,
    this.randomIncidentEvery = 3,
    this.hazardsFromWave = 0,
    this.hazardEvery = 3,
    this.leakDrain = 3,
    this.cveTicks = 720,
    this.repairPercent = 15,
    this.restartTicks = 120,
    this.patchTicks = 180,
    this.tierUpPrices = const [40, 60],
    this.tierPercent = const [100, 150, 200],
    this.emergencyPercent = 150,
    this.undoTicks = 180,
    this.linkCapacity = 24,
    this.startingCredits = 60,
    this.prices = const {},
    this.upkeep = const {},
    this.upgradePrice = 25,
    this.replicaLag = 2.0,
    this.stalenessPerWrite = 0.05,
    this.stalenessDecay = 0.05,
    this.jobTimeoutMultiplier = 4.0,
    this.ddosMultiplier = 2.0,
    this.writeShare = 0.2,
    this.easeBp = 10000,
    this.quietUntilLinked = false,
  });

  /// Endless: the defaults, plus an incident every few waves from wave 6.
  static const endless = SimulationConfig(
    randomIncidentsFromWave: 6,
    hazardsFromWave: 7,
  );

  /// Seconds between spawns at wave 1.
  final double baseSpawnInterval;

  /// Multiplied into the interval each wave. <1 means traffic speeds up.
  final double spawnIntervalDecay;

  /// Floor, so late waves stay playable rather than becoming a firehose.
  final double minSpawnInterval;

  /// From this wave on, each door's traffic grows by [lateSpawnIntervalDecay]
  /// a wave instead. Steady growth that outruns a card a wave ends every run
  /// at the same wave whoever plays; slower growth from more doors lets
  /// better play last longer.
  final int lateDecayFromWave;
  final double lateSpawnIntervalDecay;

  /// +/- fraction of jitter applied to every spawn interval.
  final double spawnJitter;

  /// How many times a client re-sends a request that timed out or was
  /// dropped. 0 turns retries off. Each retry is a new request at the same
  /// gateway, so a failing box pulls more traffic onto itself: the retry
  /// storm emerges from this rule, not from a script.
  final int maxRetries;

  /// Seconds before the first retry; doubles on each later attempt.
  final double retryBackoff;

  /// +/- fraction of jitter on every retry delay, from the seeded RNG.
  final double retryJitter;

  /// A spike multiplies the spawn rate for [spikeDuration] seconds.
  final double spikeMultiplier;
  final double spikeDuration;
  final double waveDuration;

  /// A spike starts this many seconds before each wave ends.
  final double spikeLeadTime;

  /// dp/second a request travels along a connection. A response comes back
  /// at [responseSpeedup] times that: an answer is relayed, not processed.
  final double packetSpeed;
  static const double responseSpeedup = 2.0;

  /// A balancer sits in the same rack as the boxes it fronts: a hop to or
  /// from one is this many times faster than an ordinary link, so routing
  /// through it costs almost no time.
  final double balancerSpeedup;

  /// Seconds a request may take end to end before the user gives up. Tight
  /// enough that long, winding paths and deep queues both cost requests.
  final double timeoutBudget;

  /// Health lost per second while the queue is over [overloadThreshold].
  final double overloadHealthDrain;

  /// Health regained per second while the queue is under [healThreshold].
  final double healRate;
  final double overloadThreshold;
  final double healThreshold;

  /// Health lost by the holding node when one of its packets times out.
  final double timeoutHealthPenalty;

  /// Seconds a crashed node stays down before it starts recovering.
  final double crashCooldown;

  /// Minimum gap between two crashes. Nodes already past zero health wait their
  /// turn, so a cascade reads as a chain the player can follow rather than a
  /// simultaneous blackout.
  final double crashStagger;

  // ---- traffic sources -------------------------------------------------------

  /// A new gateway (a new client region) comes online at the start of wave
  /// [firstNewGatewayWave] and every [wavesPerNewGateway] waves after, with its
  /// own traffic. Unconnected, every request it sends fails — which is why no
  /// fixed layout can survive forever.
  final int firstNewGatewayWave;
  final int wavesPerNewGateway;

  /// Where new gateways may appear, in board coordinates. Sized to a 390dp
  /// portrait board; the view auto-fits once the graph outgrows it.
  final double boardLeft;
  final double boardTop;
  final double boardRight;

  /// Kept well above the dock and the tutorial card on a small phone: a
  /// gateway that appears under chrome fails requests the player cannot see.
  final double boardBottom;

  /// Side of one floor tile, in board units. Tiles start at the board's
  /// top-left corner; every box sits on a tile's centre, one box a tile.
  final double tile;

  /// Whole tiles across and down the board: where a new gateway may open.
  int get tileColumns => _tiles(boardRight - boardLeft);
  int get tileRows => _tiles(boardBottom - boardTop);
  int _tiles(double span) {
    final n = (span / tile).floor();
    return n < 1 ? 1 : n;
  }

  /// The centre of tile ([column], [row]).
  Vec2 tileCentre(int column, int row) =>
      Vec2(boardLeft + (column + 0.5) * tile, boardTop + (row + 0.5) * tile);

  /// The centre of the tile [at] falls on. Clamped to the board's top and
  /// left edges only: the tiles run on past its right and bottom edges,
  /// where a growing network spills (the screen's board is 2.5 screens
  /// across), so the board bounds limit where gateways open, not where the
  /// player builds.
  Vec2 snapToTile(Vec2 at) {
    int cell(double v, double origin) {
      final n = ((v - origin) / tile).floor();
      return n < 0 ? 0 : n;
    }

    return tileCentre(cell(at.x, boardLeft), cell(at.y, boardTop));
  }

  /// Seconds a new gateway waits before sending traffic: the player's window
  /// to link it before any request fails.
  final double gatewayWarmup;

  /// New gateways keep at least this far from every existing node.
  final double gatewayClearance;

  // ---- cards and crisis moves ------------------------------------------------

  /// Boost: a tapped, overloaded node drains this much faster for
  /// [boostDuration] seconds, then cannot be boosted again until
  /// [boostCooldown] seconds after it started.
  final double boostMultiplier;
  final double boostDuration;
  final double boostCooldown;

  /// Seconds each tap on a crashed node takes off its downtime.
  final double rebootPerTap;

  // ---- error budget ----------------------------------------------------------

  /// The SLA: the share of finished requests that must be answered, in
  /// basis points (9950 is 99.5%). The run ends when failed requests exceed
  /// `errorGrace + (10000 - slaBp) * finished ~/ 10000`. Integers only, so
  /// every platform agrees on the request that ends a run.
  final int slaBp;

  /// Failures allowed on top of the SLA's share. At 99.5% the share is one
  /// failure in two hundred, so without it the first lost request of a run
  /// would end it; it also stands in for the slack the old 95% target gave
  /// a long level (the generator sizes it to the level).
  final int errorGrace;

  /// Upgrades for sale, or null for all of them. A level sells only what
  /// its chapter has taught.
  final List<UpgradeId>? upgradePool;

  /// Box types for sale, or null for every type but the gateway. A level
  /// sells only what its chapter has taught.
  final List<NodeType>? shop;

  List<NodeType> get shopTypes =>
      shop ?? NodeType.values.where((t) => t != NodeType.gateway).toList();

  // ---- incidents -------------------------------------------------------------

  /// Scheduled failures, by wave. A level's script.
  final List<Incident> incidents;

  /// From this wave on, one seeded incident every [randomIncidentEvery]
  /// waves. 0 turns it off. Endless draws its own; levels list theirs.
  final int randomIncidentsFromWave;
  final int randomIncidentEvery;

  /// From this wave on, every [hazardEvery] waves, halfway through the
  /// wave, one seeded box springs a leak or a CVE. 0 turns it off.
  final int hazardsFromWave;
  final int hazardEvery;

  /// Health a leaking box loses per second. It does not heal meanwhile.
  final double leakDrain;

  /// Ticks a CVE gives the player to patch before it is exploited (720 is
  /// 12 seconds).
  final int cveTicks;

  // ---- operator verbs (F-4) --------------------------------------------------

  /// A repair costs this share of the box's price, in percent, rounded up.
  final int repairPercent;

  /// Ticks a box is offline after a restart, and after a patch.
  final int restartTicks;
  final int patchTicks;

  /// Credits to go from tier n to n + 1: [T1 -> T2, T2 -> T3].
  final List<int> tierUpPrices;

  /// Capacity and drain at T1, T2, T3, in percent of the box's own.
  final List<int> tierPercent;

  // ---- plan and run phases (F-6) ---------------------------------------------

  /// A box bought while the clock runs costs this share of its price, in
  /// percent, rounded up. Plan pays the plain price.
  final int emergencyPercent;

  /// A box removed within this many ticks of being bought gives back
  /// everything spent on it (the 3 s undo).
  final int undoTicks;

  /// Credits a repair of a box of [t] costs: [repairPercent] of its price,
  /// rounded up. 15% of a 30c server is 5.
  int repairCost(NodeType t, {bool replica = false}) =>
      (priceFor(t, replica: replica) * repairPercent + 99) ~/ 100;

  // ---- links -----------------------------------------------------------------

  /// Packets a link carries at once, before [Connection.capacityMultiplier].
  /// A full link holds the next packet in the queue behind it.
  final int linkCapacity;

  // ---- cost ------------------------------------------------------------------

  /// Credits are the only supply. Each served request earns one; a box
  /// costs its price to place and its upkeep every wave. A second wave
  /// below zero loses the newest box.
  final int startingCredits;

  /// Price and upkeep by node type name, over the defaults below.
  final Map<String, int> prices;
  final Map<String, int> upkeep;
  final int upgradePrice;

  static const defaultPrices = {
    'edge': 40,
    'loadBalancer': 35,
    'service': 30,
    'cache': 30,
    'queue': 35,
    'database': 40,
    'replica': 30,
    'firewall': 40,
    'monitoring': 20,
  };

  static const defaultUpkeep = {
    'edge': 3,
    'loadBalancer': 3,
    'service': 3,
    'cache': 2,
    'queue': 2,
    'database': 4,
    'replica': 3,
    'firewall': 3,
    'monitoring': 2,
  };

  /// Credits a box of [t] costs to place. Doors are the users: not for sale.
  int priceFor(NodeType t, {bool replica = false}) {
    final key = replica ? 'replica' : t.name;
    return prices[key] ?? defaultPrices[key] ?? 0;
  }

  /// Credits a box of [t] costs per wave. Doors are the users: free.
  int upkeepFor(NodeType t, {bool replica = false}) {
    final key = replica ? 'replica' : t.name;
    return upkeep[key] ?? defaultUpkeep[key] ?? 0;
  }

  // ---- storage and traffic details -----------------------------------------

  /// Seconds a replica lags its primary after a write: reads it answers in
  /// that window are stale. Shown, not scored.
  final double replicaLag;

  /// How much each write to the storage behind a cache lowers its hit rate,
  /// and how much of that recovers per second.
  final double stalenessPerWrite;
  final double stalenessDecay;

  /// A queued write's job may take this many timeout budgets to reach
  /// storage before it counts as lost.
  final double jobTimeoutMultiplier;

  /// Junk requests per real one at a gateway under attack.
  final double ddosMultiplier;

  /// Share of requests that are writes. Reads can be answered by a cache or
  /// a replica; writes must reach a queue or the primary.
  final double writeShare;

  /// Traffic rate in basis points of the level's own (Q5, adaptive easing):
  /// 10000 plays it as generated, 8000 sends 80% of the requests (every
  /// spawn interval times 10000 / easeBp). Only a campaign level's run sets
  /// it, from the player's losses there; Endless, Daily and Weekly always
  /// play 10000. Part of the run's config, so a replay rebuilds it exactly.
  final int easeBp;

  /// A door sends no visitors while it has no route through a server to a
  /// vault (I14): a first lesson cannot fail before anything is linked.
  /// Off everywhere else, where an unlinked door failing is the point.
  final bool quietUntilLinked;

  /// The lowest [easeBp] a run may set: 0.8x traffic.
  static const int minEaseBp = 8000;

  /// This config with the given numbers changed: how a level sets its own
  /// rules on top of the defaults.
  /// The rules a level file changes, over the defaults. A key this build does
  /// not know refuses the level rather than ignoring a rule it was tuned on.
  factory SimulationConfig.fromJson(Map<String, Object?> json) {
    final unknown = json.keys.where((k) => !_jsonKeys.contains(k));
    if (unknown.isNotEmpty) {
      throw FormatException('unknown rules: ${unknown.join(', ')}');
    }
    return const SimulationConfig().copyWith(
      baseSpawnInterval: (json['baseSpawnInterval'] as num?)?.toDouble(),
      spawnIntervalDecay: (json['spawnIntervalDecay'] as num?)?.toDouble(),
      minSpawnInterval: (json['minSpawnInterval'] as num?)?.toDouble(),
      lateDecayFromWave: (json['lateDecayFromWave'] as num?)?.toInt(),
      lateSpawnIntervalDecay: (json['lateSpawnIntervalDecay'] as num?)
          ?.toDouble(),
      spawnJitter: (json['spawnJitter'] as num?)?.toDouble(),
      maxRetries: (json['maxRetries'] as num?)?.toInt(),
      retryBackoff: (json['retryBackoff'] as num?)?.toDouble(),
      retryJitter: (json['retryJitter'] as num?)?.toDouble(),
      spikeMultiplier: (json['spikeMultiplier'] as num?)?.toDouble(),
      spikeDuration: (json['spikeDuration'] as num?)?.toDouble(),
      waveDuration: (json['waveDuration'] as num?)?.toDouble(),
      spikeLeadTime: (json['spikeLeadTime'] as num?)?.toDouble(),
      packetSpeed: (json['packetSpeed'] as num?)?.toDouble(),
      balancerSpeedup: (json['balancerSpeedup'] as num?)?.toDouble(),
      timeoutBudget: (json['timeoutBudget'] as num?)?.toDouble(),
      overloadHealthDrain: (json['overloadHealthDrain'] as num?)?.toDouble(),
      healRate: (json['healRate'] as num?)?.toDouble(),
      overloadThreshold: (json['overloadThreshold'] as num?)?.toDouble(),
      healThreshold: (json['healThreshold'] as num?)?.toDouble(),
      timeoutHealthPenalty: (json['timeoutHealthPenalty'] as num?)?.toDouble(),
      crashCooldown: (json['crashCooldown'] as num?)?.toDouble(),
      crashStagger: (json['crashStagger'] as num?)?.toDouble(),
      firstNewGatewayWave: (json['firstNewGatewayWave'] as num?)?.toInt(),
      wavesPerNewGateway: (json['wavesPerNewGateway'] as num?)?.toInt(),
      boardLeft: (json['boardLeft'] as num?)?.toDouble(),
      boardTop: (json['boardTop'] as num?)?.toDouble(),
      boardRight: (json['boardRight'] as num?)?.toDouble(),
      boardBottom: (json['boardBottom'] as num?)?.toDouble(),
      tile: (json['tile'] as num?)?.toDouble(),
      gatewayWarmup: (json['gatewayWarmup'] as num?)?.toDouble(),
      gatewayClearance: (json['gatewayClearance'] as num?)?.toDouble(),
      boostMultiplier: (json['boostMultiplier'] as num?)?.toDouble(),
      boostDuration: (json['boostDuration'] as num?)?.toDouble(),
      boostCooldown: (json['boostCooldown'] as num?)?.toDouble(),
      rebootPerTap: (json['rebootPerTap'] as num?)?.toDouble(),
      // `slo` (0..1) is the pre-v13 key; Remote Config may still carry it.
      slaBp:
          (json['slaBp'] as num?)?.toInt() ??
          switch (json['slo']) {
            final num slo => (slo * 10000).round(),
            _ => null,
          },
      errorGrace: (json['errorGrace'] as num?)?.round(),
      upgradePool: (json['upgradePool'] as List?)
          ?.map((e) => UpgradeId.values.firstWhere((u) => u.name == e))
          .toList(),
      shop: (json['shop'] as List?)
          ?.map((e) => NodeType.values.firstWhere((t) => t.name == e))
          .toList(),
      incidents: (json['incidents'] as List?)
          ?.map((e) => Incident.fromJson((e as Map).cast<String, Object?>()))
          .toList(),
      randomIncidentsFromWave: (json['randomIncidentsFromWave'] as num?)
          ?.toInt(),
      randomIncidentEvery: (json['randomIncidentEvery'] as num?)?.toInt(),
      hazardsFromWave: (json['hazardsFromWave'] as num?)?.toInt(),
      hazardEvery: (json['hazardEvery'] as num?)?.toInt(),
      leakDrain: (json['leakDrain'] as num?)?.toDouble(),
      cveTicks: (json['cveTicks'] as num?)?.toInt(),
      repairPercent: (json['repairPercent'] as num?)?.toInt(),
      restartTicks: (json['restartTicks'] as num?)?.toInt(),
      patchTicks: (json['patchTicks'] as num?)?.toInt(),
      tierUpPrices: (json['tierUpPrices'] as List?)
          ?.map((e) => (e as num).toInt())
          .toList(),
      tierPercent: (json['tierPercent'] as List?)
          ?.map((e) => (e as num).toInt())
          .toList(),
      emergencyPercent: (json['emergencyPercent'] as num?)?.toInt(),
      undoTicks: (json['undoTicks'] as num?)?.toInt(),
      linkCapacity: (json['linkCapacity'] as num?)?.toInt(),
      startingCredits: (json['startingCredits'] as num?)?.toInt(),
      prices: (json['prices'] as Map?)?.map(
        (k, v) => MapEntry(k as String, (v as num).toInt()),
      ),
      upkeep: (json['upkeep'] as Map?)?.map(
        (k, v) => MapEntry(k as String, (v as num).toInt()),
      ),
      upgradePrice: (json['upgradePrice'] as num?)?.toInt(),
      replicaLag: (json['replicaLag'] as num?)?.toDouble(),
      stalenessPerWrite: (json['stalenessPerWrite'] as num?)?.toDouble(),
      stalenessDecay: (json['stalenessDecay'] as num?)?.toDouble(),
      jobTimeoutMultiplier: (json['jobTimeoutMultiplier'] as num?)?.toDouble(),
      ddosMultiplier: (json['ddosMultiplier'] as num?)?.toDouble(),
      writeShare: (json['writeShare'] as num?)?.toDouble(),
      easeBp: (json['easeBp'] as num?)?.toInt(),
      quietUntilLinked: json['quietUntilLinked'] as bool?,
    );
  }

  /// Only the rules that differ from the defaults, under the keys
  /// [SimulationConfig.fromJson] reads, so a level file stays small and
  /// `fromJson(toJson())` rebuilds the same rules.
  Map<String, Object?> toJson() {
    final base = const SimulationConfig()._fields;
    return {
      for (final e in _fields.entries)
        if (jsonEncode(e.value) != jsonEncode(base[e.key])) e.key: e.value,
    };
  }

  Map<String, Object?> get _fields => {
    'baseSpawnInterval': baseSpawnInterval,
    'spawnIntervalDecay': spawnIntervalDecay,
    'minSpawnInterval': minSpawnInterval,
    'lateDecayFromWave': lateDecayFromWave,
    'lateSpawnIntervalDecay': lateSpawnIntervalDecay,
    'spawnJitter': spawnJitter,
    'maxRetries': maxRetries,
    'retryBackoff': retryBackoff,
    'retryJitter': retryJitter,
    'spikeMultiplier': spikeMultiplier,
    'spikeDuration': spikeDuration,
    'waveDuration': waveDuration,
    'spikeLeadTime': spikeLeadTime,
    'packetSpeed': packetSpeed,
    'balancerSpeedup': balancerSpeedup,
    'timeoutBudget': timeoutBudget,
    'overloadHealthDrain': overloadHealthDrain,
    'healRate': healRate,
    'overloadThreshold': overloadThreshold,
    'healThreshold': healThreshold,
    'timeoutHealthPenalty': timeoutHealthPenalty,
    'crashCooldown': crashCooldown,
    'crashStagger': crashStagger,
    'firstNewGatewayWave': firstNewGatewayWave,
    'wavesPerNewGateway': wavesPerNewGateway,
    'boardLeft': boardLeft,
    'boardTop': boardTop,
    'boardRight': boardRight,
    'boardBottom': boardBottom,
    'tile': tile,
    'gatewayWarmup': gatewayWarmup,
    'gatewayClearance': gatewayClearance,
    'boostMultiplier': boostMultiplier,
    'boostDuration': boostDuration,
    'boostCooldown': boostCooldown,
    'rebootPerTap': rebootPerTap,
    'slaBp': slaBp,
    'errorGrace': errorGrace,
    'upgradePool': upgradePool?.map((u) => u.name).toList(),
    'shop': shop?.map((t) => t.name).toList(),
    'incidents': incidents.map((i) => i.toJson()).toList(),
    'randomIncidentsFromWave': randomIncidentsFromWave,
    'randomIncidentEvery': randomIncidentEvery,
    'hazardsFromWave': hazardsFromWave,
    'hazardEvery': hazardEvery,
    'leakDrain': leakDrain,
    'cveTicks': cveTicks,
    'repairPercent': repairPercent,
    'restartTicks': restartTicks,
    'patchTicks': patchTicks,
    'tierUpPrices': tierUpPrices,
    'tierPercent': tierPercent,
    'emergencyPercent': emergencyPercent,
    'undoTicks': undoTicks,
    'linkCapacity': linkCapacity,
    'startingCredits': startingCredits,
    'prices': prices,
    'upkeep': upkeep,
    'upgradePrice': upgradePrice,
    'replicaLag': replicaLag,
    'stalenessPerWrite': stalenessPerWrite,
    'stalenessDecay': stalenessDecay,
    'jobTimeoutMultiplier': jobTimeoutMultiplier,
    'ddosMultiplier': ddosMultiplier,
    'writeShare': writeShare,
    'easeBp': easeBp,
    'quietUntilLinked': quietUntilLinked,
  };

  static const _jsonKeys = {
    'baseSpawnInterval',
    'spawnIntervalDecay',
    'minSpawnInterval',
    'lateDecayFromWave',
    'lateSpawnIntervalDecay',
    'spawnJitter',
    'maxRetries',
    'retryBackoff',
    'retryJitter',
    'spikeMultiplier',
    'spikeDuration',
    'waveDuration',
    'spikeLeadTime',
    'packetSpeed',
    'balancerSpeedup',
    'timeoutBudget',
    'overloadHealthDrain',
    'healRate',
    'overloadThreshold',
    'healThreshold',
    'timeoutHealthPenalty',
    'crashCooldown',
    'crashStagger',
    'firstNewGatewayWave',
    'wavesPerNewGateway',
    'boardLeft',
    'boardTop',
    'boardRight',
    'boardBottom',
    'tile',
    'gatewayWarmup',
    'gatewayClearance',
    'boostMultiplier',
    'boostDuration',
    'boostCooldown',
    'rebootPerTap',
    'slaBp',
    'slo',
    'errorGrace',
    'upgradePool',
    'shop',
    'incidents',
    'randomIncidentsFromWave',
    'randomIncidentEvery',
    'hazardsFromWave',
    'hazardEvery',
    'leakDrain',
    'cveTicks',
    'repairPercent',
    'restartTicks',
    'patchTicks',
    'tierUpPrices',
    'tierPercent',
    'emergencyPercent',
    'undoTicks',
    'linkCapacity',
    'startingCredits',
    'prices',
    'upkeep',
    'upgradePrice',
    'replicaLag',
    'stalenessPerWrite',
    'stalenessDecay',
    'jobTimeoutMultiplier',
    'ddosMultiplier',
    'writeShare',
    'easeBp',
    'quietUntilLinked',
  };

  SimulationConfig copyWith({
    double? baseSpawnInterval,
    double? spawnIntervalDecay,
    double? minSpawnInterval,
    int? lateDecayFromWave,
    double? lateSpawnIntervalDecay,
    double? spawnJitter,
    int? maxRetries,
    double? retryBackoff,
    double? retryJitter,
    double? spikeMultiplier,
    double? spikeDuration,
    double? waveDuration,
    double? spikeLeadTime,
    double? packetSpeed,
    double? balancerSpeedup,
    double? timeoutBudget,
    double? overloadHealthDrain,
    double? healRate,
    double? overloadThreshold,
    double? healThreshold,
    double? timeoutHealthPenalty,
    double? crashCooldown,
    double? crashStagger,
    int? firstNewGatewayWave,
    int? wavesPerNewGateway,
    double? boardLeft,
    double? boardTop,
    double? boardRight,
    double? boardBottom,
    double? tile,
    double? gatewayWarmup,
    double? gatewayClearance,
    double? boostMultiplier,
    double? boostDuration,
    double? boostCooldown,
    double? rebootPerTap,
    int? slaBp,
    int? errorGrace,
    List<UpgradeId>? upgradePool,
    List<NodeType>? shop,
    List<Incident>? incidents,
    int? randomIncidentsFromWave,
    int? randomIncidentEvery,
    int? hazardsFromWave,
    int? hazardEvery,
    double? leakDrain,
    int? cveTicks,
    int? repairPercent,
    int? restartTicks,
    int? patchTicks,
    List<int>? tierUpPrices,
    List<int>? tierPercent,
    int? emergencyPercent,
    int? undoTicks,
    int? linkCapacity,
    int? startingCredits,
    Map<String, int>? prices,
    Map<String, int>? upkeep,
    int? upgradePrice,
    double? replicaLag,
    double? stalenessPerWrite,
    double? stalenessDecay,
    double? jobTimeoutMultiplier,
    double? ddosMultiplier,
    double? writeShare,
    int? easeBp,
    bool? quietUntilLinked,
  }) => SimulationConfig(
    baseSpawnInterval: baseSpawnInterval ?? this.baseSpawnInterval,
    spawnIntervalDecay: spawnIntervalDecay ?? this.spawnIntervalDecay,
    minSpawnInterval: minSpawnInterval ?? this.minSpawnInterval,
    lateDecayFromWave: lateDecayFromWave ?? this.lateDecayFromWave,
    lateSpawnIntervalDecay:
        lateSpawnIntervalDecay ?? this.lateSpawnIntervalDecay,
    spawnJitter: spawnJitter ?? this.spawnJitter,
    maxRetries: maxRetries ?? this.maxRetries,
    retryBackoff: retryBackoff ?? this.retryBackoff,
    retryJitter: retryJitter ?? this.retryJitter,
    spikeMultiplier: spikeMultiplier ?? this.spikeMultiplier,
    spikeDuration: spikeDuration ?? this.spikeDuration,
    waveDuration: waveDuration ?? this.waveDuration,
    spikeLeadTime: spikeLeadTime ?? this.spikeLeadTime,
    packetSpeed: packetSpeed ?? this.packetSpeed,
    balancerSpeedup: balancerSpeedup ?? this.balancerSpeedup,
    timeoutBudget: timeoutBudget ?? this.timeoutBudget,
    overloadHealthDrain: overloadHealthDrain ?? this.overloadHealthDrain,
    healRate: healRate ?? this.healRate,
    overloadThreshold: overloadThreshold ?? this.overloadThreshold,
    healThreshold: healThreshold ?? this.healThreshold,
    timeoutHealthPenalty: timeoutHealthPenalty ?? this.timeoutHealthPenalty,
    crashCooldown: crashCooldown ?? this.crashCooldown,
    crashStagger: crashStagger ?? this.crashStagger,
    firstNewGatewayWave: firstNewGatewayWave ?? this.firstNewGatewayWave,
    wavesPerNewGateway: wavesPerNewGateway ?? this.wavesPerNewGateway,
    boardLeft: boardLeft ?? this.boardLeft,
    boardTop: boardTop ?? this.boardTop,
    boardRight: boardRight ?? this.boardRight,
    boardBottom: boardBottom ?? this.boardBottom,
    tile: tile ?? this.tile,
    gatewayWarmup: gatewayWarmup ?? this.gatewayWarmup,
    gatewayClearance: gatewayClearance ?? this.gatewayClearance,
    boostMultiplier: boostMultiplier ?? this.boostMultiplier,
    boostDuration: boostDuration ?? this.boostDuration,
    boostCooldown: boostCooldown ?? this.boostCooldown,
    rebootPerTap: rebootPerTap ?? this.rebootPerTap,
    slaBp: slaBp ?? this.slaBp,
    errorGrace: errorGrace ?? this.errorGrace,
    upgradePool: upgradePool ?? this.upgradePool,
    shop: shop ?? this.shop,
    incidents: incidents ?? this.incidents,
    randomIncidentsFromWave:
        randomIncidentsFromWave ?? this.randomIncidentsFromWave,
    randomIncidentEvery: randomIncidentEvery ?? this.randomIncidentEvery,
    hazardsFromWave: hazardsFromWave ?? this.hazardsFromWave,
    hazardEvery: hazardEvery ?? this.hazardEvery,
    leakDrain: leakDrain ?? this.leakDrain,
    cveTicks: cveTicks ?? this.cveTicks,
    repairPercent: repairPercent ?? this.repairPercent,
    restartTicks: restartTicks ?? this.restartTicks,
    patchTicks: patchTicks ?? this.patchTicks,
    tierUpPrices: tierUpPrices ?? this.tierUpPrices,
    tierPercent: tierPercent ?? this.tierPercent,
    emergencyPercent: emergencyPercent ?? this.emergencyPercent,
    undoTicks: undoTicks ?? this.undoTicks,
    linkCapacity: linkCapacity ?? this.linkCapacity,
    startingCredits: startingCredits ?? this.startingCredits,
    prices: prices ?? this.prices,
    upkeep: upkeep ?? this.upkeep,
    upgradePrice: upgradePrice ?? this.upgradePrice,
    replicaLag: replicaLag ?? this.replicaLag,
    stalenessPerWrite: stalenessPerWrite ?? this.stalenessPerWrite,
    stalenessDecay: stalenessDecay ?? this.stalenessDecay,
    jobTimeoutMultiplier: jobTimeoutMultiplier ?? this.jobTimeoutMultiplier,
    ddosMultiplier: ddosMultiplier ?? this.ddosMultiplier,
    writeShare: writeShare ?? this.writeShare,
    easeBp: easeBp ?? this.easeBp,
    quietUntilLinked: quietUntilLinked ?? this.quietUntilLinked,
  );

  /// Queue room. A full queue rejects, so this is the burst a box absorbs
  /// before it starts turning visitors away.
  /// Infra-shaped: what forwards is roomy and fast, what thinks is
  /// narrow, what stores is slow. A replica holds reads only, so it is
  /// roomier than its primary.
  int capacityFor(NodeType t, {bool replica = false}) => switch (t) {
    NodeType.gateway => 24,
    NodeType.edge => 64,
    NodeType.loadBalancer => 48,
    NodeType.service => 16,
    NodeType.cache => 48,
    NodeType.queue => 96,
    NodeType.database => replica ? 24 : 12,
    NodeType.firewall => 48,
    // Carries nothing.
    NodeType.monitoring => 0,
  };

  double drainRateFor(NodeType t, {bool replica = false}) => switch (t) {
    // Doors are the users, not boxes the player can add to, so they must not
    // be what fails: they pass on traffic faster than any service.
    NodeType.gateway => 16.0,
    NodeType.edge => 24.0,
    // Forwards only, and every door may go through it: it must keep up with
    // several doors at once or the balancer itself becomes the bottleneck.
    NodeType.loadBalancer => 48.0,
    NodeType.service => 6.0,
    NodeType.cache => 18.0,
    NodeType.queue => 8.0,
    NodeType.database => replica ? 6.0 : 4.5,
    // Also its cap: it drops up to this many attack requests a second.
    NodeType.firewall => 32.0,
    NodeType.monitoring => 0,
  };
}
