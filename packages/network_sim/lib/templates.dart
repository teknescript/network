import 'entities.dart';
import 'incidents.dart';
import 'objectives.dart';
import 'player_command.dart';
import 'simulation_config.dart';
import 'upgrades.dart';
import 'vec2.dart';

/// The numbers the difficulty curve decided for one level, before a
/// template shapes it.
class LevelBase {
  const LevelBase({
    required this.chapter,
    required this.level,
    required this.seed,
    required this.d,
    required this.goalWaves,
    required this.doors,
    required this.waveDuration,
  });

  final int chapter;
  final int level;
  final int seed;
  final double d;
  final int goalWaves;
  final int doors;
  final double waveDuration;
}

/// One kind of level: the lesson it isolates, the rules it changes over the
/// curve's numbers, the board it starts on and what wins it. A chapter
/// composes templates; a template never changes D, only how much of it its
/// traffic carries ([load]).
class LevelTemplate {
  const LevelTemplate({
    required this.id,
    required this.name,
    required this.brief,
    required this.debrief,
    this.doors,
    this.spike = 2.6,
    this.load = 100,
    this.rules = _same,
    this.goal = _survive,
    this.goalText = _surviveText,
    this.board = startingBoard,
  });

  final String id;
  final String name;

  /// The situation, in plain words, before play. `{doors}` and `{waves}`
  /// are filled in.
  final String brief;

  /// After a win: what this was in real life.
  final String debrief;

  /// Doors open by the goal wave, or null for the curve's own number.
  final int? doors;

  /// The spike multiplier the level's traffic is solved against.
  final double spike;

  /// Percent of D this template's traffic is solved for. A template whose
  /// own rules already squeeze the board (scheduled outages, a cascade, a
  /// retry storm) runs lighter, one the bot shrugs off runs a little
  /// heavier, so every template at one D sits at about the same clear rate
  /// and the curve, not the template, sets difficulty (B-1).
  final int load;

  /// The rules this template changes, over the curve's.
  final SimulationConfig Function(SimulationConfig c, LevelBase b) rules;
  final Objective Function(LevelBase b) goal;
  final String Function(LevelBase b) goalText;
  final List<PlayerCommand> Function() board;

  static SimulationConfig _same(SimulationConfig c, LevelBase b) => c;
  static Objective _survive(LevelBase b) => SurviveWaves(b.goalWaves);
  static String _surviveText(LevelBase b) => 'Survive ${b.goalWaves} waves';

  String briefFor(LevelBase b) => brief
      .replaceAll('{doors}', '${b.doors - 1}')
      .replaceAll('{door-s}', b.doors == 2 ? 'gateway opens' : 'gateways open')
      .replaceAll('{waves}', '${b.goalWaves}');
}

/// Every template, by id.
abstract final class Templates {
  static LevelTemplate byId(String id) => all.firstWhere((t) => t.id == id);

  static const all = <LevelTemplate>[
    keepingUp,
    architect,
    longDistance,
    inheritedMess,
    newRegions,
    blindBalancer,
    realTools,
    flashSale,
    onABudget,
    readHeavy,
    stampede,
    migration,
    writeStorm,
    worldwide,
    famousOutages,
    underAttack,
    thunderingHerd,
    cascade,
  ];

  // ---- chapters 1-5: the request path --------------------------------------

  static const keepingUp = LevelTemplate(
    id: 'keepingUp',
    name: 'Keeping up',
    brief:
        'Traffic grows every wave, and {doors} more {door-s} along the way. '
        'Every answer earns a credit; spend them on the box that fills first.',
    debrief:
        'Buying a copy of a busy service is scaling out, the most common fix.',
  );

  /// Placement: slower wires, a tighter answer time.
  static const architect = LevelTemplate(
    id: 'architect',
    name: 'Architect',
    brief:
        'Requests travel slower and must come back fast: nineteen in twenty '
        'within {p95} seconds. Keep every link short and every box under '
        'its line.',
    debrief:
        'An architect keeps every link short and every box under its limit. '
        'The number teams watch is the p95: the slowest answer most users '
        'ever see.',
    rules: _architect,
    goal: _fast,
    goalText: _fastText,
  );

  static SimulationConfig _architect(SimulationConfig c, LevelBase b) =>
      c.copyWith(packetSpeed: 140);

  static const double _p95 = 7;
  static Objective _fast(LevelBase b) =>
      AllOf([SurviveWaves(b.goalWaves), const P95Under(_p95)]);
  static String _fastText(LevelBase b) =>
      'Survive ${b.goalWaves} waves, answers within ${_p95.round()} s';

  /// Slow wires, thin links, and storage that starts far away.
  static const longDistance = LevelTemplate(
    id: 'longDistance',
    name: 'Long distance',
    brief:
        'The database starts far from the services and the wires are slow. Drag '
        'it closer, or every request times out on the way.',
    debrief:
        'Long links time requests out. Keep the database next to the services.',
    rules: _longDistance,
    board: farStorage,
  );

  static SimulationConfig _longDistance(SimulationConfig c, LevelBase b) =>
      c.copyWith(packetSpeed: 120, linkCapacity: 16);

  static List<PlayerCommand> farStorage() => const [
    PlaceNode(
      0,
      id: 'gw-1',
      type: NodeType.gateway,
      at: Vec2(80, 90),
      free: true,
    ),
    PlaceNode(
      0,
      id: 'api-1',
      type: NodeType.service,
      at: Vec2(200, 180),
      free: true,
    ),
    PlaceNode(
      0,
      id: 'db-1',
      type: NodeType.database,
      at: Vec2(300, 430),
      free: true,
    ),
    ConnectNodes(0, id: 'start-1', fromId: 'gw-1', toId: 'api-1'),
    ConnectNodes(0, id: 'start-2', fromId: 'api-1', toId: 'db-1'),
  ];

  /// A board someone else built: a worker with no storage, storage far
  /// away, no credits to spare.
  static const inheritedMess = LevelTemplate(
    id: 'inheritedMess',
    name: 'Inherited mess',
    brief:
        'You inherit this board. One service reaches no database, the database '
        'is far away, and the credits are gone. Find the bottleneck first.',
    debrief:
        'Inherited systems hide their bottleneck. Find it before it finds you.',
    rules: _inheritedMess,
    board: inherited,
  );

  static SimulationConfig _inheritedMess(SimulationConfig c, LevelBase b) =>
      c.copyWith(startingCredits: 0);

  static List<PlayerCommand> inherited() => const [
    PlaceNode(
      0,
      id: 'gw-1',
      type: NodeType.gateway,
      at: Vec2(80, 90),
      free: true,
    ),
    PlaceNode(
      0,
      id: 'api-1',
      type: NodeType.service,
      at: Vec2(240, 240),
      free: true,
    ),
    PlaceNode(
      0,
      id: 'api-2',
      type: NodeType.service,
      at: Vec2(300, 120),
      free: true,
    ),
    PlaceNode(
      0,
      id: 'db-1',
      type: NodeType.database,
      at: Vec2(100, 430),
      free: true,
    ),
    ConnectNodes(0, id: 'start-1', fromId: 'gw-1', toId: 'api-1'),
    ConnectNodes(0, id: 'start-2', fromId: 'gw-1', toId: 'api-2'),
    ConnectNodes(0, id: 'start-3', fromId: 'api-1', toId: 'db-1'),
  ];

  // ---- chapters 6-10: the load balancer ------------------------------------

  /// Doors open fast; a balancer is affordable from the start.
  static const newRegions = LevelTemplate(
    id: 'newRegions',
    load: 93,
    name: 'New regions',
    brief:
        'A new region opens every other wave. You can afford a load balancer: '
        'put it in front of the services and link every gateway to it.',
    debrief: 'Every new region is a new gateway. Link it before its traffic arrives.',
    doors: 4,
    rules: _newRegions,
  );

  static SimulationConfig _newRegions(SimulationConfig c, LevelBase b) =>
      c.copyWith(
        startingCredits: c.startingCredits + c.priceFor(NodeType.loadBalancer),
      );

  /// A worker dies behind a balancer that keeps sending to it.
  static const blindBalancer = LevelTemplate(
    id: 'blindBalancer',
    load: 95,
    name: 'Blind balancer',
    brief:
        'A service will fail mid-run. Your load balancer cannot tell: it keeps '
        'sending there, and every one of those requests is lost. Health '
        'checks are for sale.',
    debrief:
        'A load balancer without health checks is one that sends traffic '
        'to the dead. The check is the first upgrade every real one gets.',
    rules: _blindBalancer,
    board: balanced,
    goal: _throughIncident,
    goalText: _throughIncidentText,
  );

  static SimulationConfig _blindBalancer(SimulationConfig c, LevelBase b) =>
      c.copyWith(
        startingCredits: c.startingCredits + c.upgradePrice,
        incidents: [
          for (var w = 2; w <= b.goalWaves; w += 3)
            Incident(IncidentKind.crash, wave: w, warn: 8),
        ],
      );

  static Objective _throughIncident(LevelBase b) =>
      AllOf([SurviveWaves(b.goalWaves), const SurvivedIncident()]);
  static String _throughIncidentText(LevelBase b) =>
      'Survive ${b.goalWaves} waves and the incident';

  /// A door, a balancer, two workers, storage.
  static List<PlayerCommand> balanced() => const [
    PlaceNode(
      0,
      id: 'gw-1',
      type: NodeType.gateway,
      at: Vec2(80, 90),
      free: true,
    ),
    PlaceNode(
      0,
      id: 'lb-1',
      type: NodeType.loadBalancer,
      at: Vec2(190, 170),
      free: true,
    ),
    PlaceNode(
      0,
      id: 'api-1',
      type: NodeType.service,
      at: Vec2(110, 270),
      free: true,
    ),
    PlaceNode(
      0,
      id: 'api-2',
      type: NodeType.service,
      at: Vec2(280, 270),
      free: true,
    ),
    PlaceNode(
      0,
      id: 'db-1',
      type: NodeType.database,
      at: Vec2(190, 390),
      free: true,
    ),
    ConnectNodes(0, id: 'start-1', fromId: 'gw-1', toId: 'lb-1'),
    ConnectNodes(0, id: 'start-2', fromId: 'lb-1', toId: 'api-1'),
    ConnectNodes(0, id: 'start-3', fromId: 'lb-1', toId: 'api-2'),
    ConnectNodes(0, id: 'start-4', fromId: 'api-1', toId: 'db-1'),
    ConnectNodes(0, id: 'start-5', fromId: 'api-2', toId: 'db-1'),
  ];

  /// One upgrade a level is for sale, affordable from the start.
  static const realTools = LevelTemplate(
    id: 'realTools',
    load: 85,
    name: 'Real tools',
    brief:
        'One real tool is for sale, and you can afford it. Tap the box it '
        'fits and install it; read the trade before the rush.',
    debrief:
        'Upgrades trade one thing for another. Read the trade before you buy.',
    rules: _realTools,
  );

  static SimulationConfig _realTools(SimulationConfig c, LevelBase b) {
    final pool = Upgrades.poolFor(b.chapter);
    final lesson = pool[(b.level - 1) % pool.length];
    return c.copyWith(
      upgradePool: [lesson],
      startingCredits: c.startingCredits + c.upgradePrice,
    );
  }

  /// A spike with a date on it: bigger, longer, announced earlier.
  static const flashSale = LevelTemplate(
    id: 'flashSale',
    load: 80,
    name: 'Flash sale',
    brief:
        'A sale ends every wave: the spike is bigger and lasts longer, and '
        'you see it coming ten seconds out. Build before it lands.',
    debrief:
        'A flash sale is a spike with a date on it. Build before it lands.',
    spike: 3.5,
    rules: _flashSale,
  );

  static SimulationConfig _flashSale(SimulationConfig c, LevelBase b) =>
      c.copyWith(spikeMultiplier: 3.5, spikeDuration: 8, spikeLeadTime: 10);

  /// Boxes cost more and the run must end in credit.
  static const onABudget = LevelTemplate(
    id: 'onABudget',
    load: 90,
    name: 'On a budget',
    brief:
        'Every box costs more to keep running, and the run must end in '
        'credit. Fewer, better boxes.',
    debrief:
        'A lean board costs less and is easier to watch. Fewer, better boxes.',
    rules: _onABudget,
    goal: _budgetGoal,
    goalText: _budgetText,
  );

  static SimulationConfig _onABudget(SimulationConfig c, LevelBase b) =>
      c.copyWith(
        // The dearer upkeep is the lesson, not going broke before the
        // first wave pays: on eased traffic the board earns less (B-1).
        startingCredits: c.startingCredits + 30,
        upkeep: {
          for (final e in SimulationConfig.defaultUpkeep.entries)
            e.key: e.value + 2,
        },
      );

  static Objective _budgetGoal(LevelBase b) =>
      AllOf([SurviveWaves(b.goalWaves), const UnderBudget()]);
  static String _budgetText(LevelBase b) =>
      'Survive ${b.goalWaves} waves in credit';

  // ---- chapters 11-15: cache and replica -----------------------------------

  /// Almost every request is a read: a cache answers most of them.
  static const readHeavy = LevelTemplate(
    id: 'readHeavy',
    load: 105,
    name: 'Read heavy',
    brief:
        'Nineteen requests in twenty only read. The database cannot answer them '
        'all: put a cache between the services and the database, or clone it '
        'for a replica that takes the reads.',
    debrief:
        'Most traffic reads. A cache answers repeats from memory; a replica '
        'is a second copy that answers reads. Both keep the primary free for '
        'writes.',
    rules: _readHeavy,
  );

  static SimulationConfig _readHeavy(SimulationConfig c, LevelBase b) =>
      c.copyWith(writeShare: 0.05);

  /// Every entry in the cache expires at once.
  static const stampede = LevelTemplate(
    id: 'stampede',
    load: 105,
    name: 'Stampede',
    brief:
        'A cache is in place. Mid-run every answer in it expires at once, '
        'and every read goes to the database until it refills. Have it ready '
        'for the flood.',
    debrief:
        'A cache stampede is the cache going quiet and the database taking every '
        'read at once. Real teams stagger expiry; here, a replica holds.',
    rules: _stampede,
    board: cached,
    goal: _throughIncident,
    goalText: _throughIncidentText,
  );

  static SimulationConfig _stampede(SimulationConfig c, LevelBase b) =>
      c.copyWith(
        writeShare: 0.1,
        incidents: [
          for (var w = 3; w <= b.goalWaves; w += 3)
            Incident(IncidentKind.cacheStampede, wave: w, warn: 8),
        ],
      );

  /// A door, a worker, a cache, storage.
  static List<PlayerCommand> cached() => const [
    PlaceNode(
      0,
      id: 'gw-1',
      type: NodeType.gateway,
      at: Vec2(80, 90),
      free: true,
    ),
    PlaceNode(
      0,
      id: 'api-1',
      type: NodeType.service,
      at: Vec2(220, 200),
      free: true,
    ),
    PlaceNode(
      0,
      id: 'cache-1',
      type: NodeType.cache,
      at: Vec2(120, 310),
      free: true,
    ),
    PlaceNode(
      0,
      id: 'db-1',
      type: NodeType.database,
      at: Vec2(240, 410),
      free: true,
    ),
    ConnectNodes(0, id: 'start-1', fromId: 'gw-1', toId: 'api-1'),
    ConnectNodes(0, id: 'start-2', fromId: 'api-1', toId: 'cache-1'),
    ConnectNodes(0, id: 'start-3', fromId: 'cache-1', toId: 'db-1'),
  ];

  /// Storage goes down for maintenance, twice, announced ahead.
  static const migration = LevelTemplate(
    id: 'migration',
    load: 105,
    name: 'Migration',
    brief:
        'The database goes down for maintenance twice this run, with warning. '
        'You can afford a second one: keep both answering.',
    debrief: 'A migration is two systems for a while. Keep both answering.',
    rules: _migration,
  );

  static SimulationConfig _migration(SimulationConfig c, LevelBase b) =>
      c.copyWith(
        startingCredits: c.startingCredits + c.priceFor(NodeType.database),
        incidents: [
          const Incident(IncidentKind.maintenance, wave: 3, warn: 12),
          if (b.goalWaves >= 8)
            const Incident(IncidentKind.maintenance, wave: 6, warn: 12),
        ],
      );

  // ---- chapters 16-20: the queue -------------------------------------------

  /// Half the traffic writes: storage drowns unless a queue takes them.
  static const writeStorm = LevelTemplate(
    id: 'writeStorm',
    load: 92,
    name: 'Write storm',
    brief:
        'Half of every wave writes, and a database takes writes slowly. A queue '
        'answers a write at once and hands it to the database when it is '
        'ready. Link a service to the queue, and the queue back to a service.',
    debrief:
        'A queue turns a write the user waits for into a job nobody waits '
        'for. It is how real systems take more writes than a database can.',
    rules: _writeStorm,
  );

  static SimulationConfig _writeStorm(SimulationConfig c, LevelBase b) =>
      c.copyWith(writeShare: 0.5);

  // ---- chapters 21-25: the edge, and incidents -----------------------------

  /// Doors far away and slow wires: an edge answers near the users.
  static const worldwide = LevelTemplate(
    id: 'worldwide',
    name: 'Worldwide',
    brief:
        'Users are far away and the wires are slow. An edge next to a gateway '
        'answers its reads before they cross the world. Put one after each '
        'gateway.',
    debrief:
        'A content delivery network is copies of popular answers near the '
        'users. It is the biggest single cut in traffic most sites make.',
    rules: _worldwide,
    goal: _fast,
    goalText: _fastText,
  );

  static SimulationConfig _worldwide(SimulationConfig c, LevelBase b) =>
      c.copyWith(packetSpeed: 130, writeShare: 0.1);

  /// Replays of public post-mortems, one a level.
  static const famousOutages = LevelTemplate(
    id: 'famousOutages',
    load: 86,
    name: 'Famous outages',
    brief: '{outage}',
    debrief:
        'Most famous outages were one overloaded box that nobody watched, '
        'or one change nobody could undo fast enough.',
    rules: _famousOutage,
    goal: _throughIncident,
    goalText: _throughIncidentText,
  );

  /// Outages, from their public post-mortems, as incidents.
  static const outages = <(String, IncidentKind, NodeType?)>[
    (
      'Amazon S3, 2017. A maintenance command with a typo took far more '
          'database servers offline than meant, and everything built on them '
          'went dark. A database goes down mid-run: have a second one ready.',
      IncidentKind.crash,
      NodeType.database,
    ),
    (
      'Facebook, 2021. A routing change withdrew the network\'s own '
          'address, and every gateway lost its way in. A link is cut: wire the '
          'gateway again, fast.',
      IncidentKind.linkCut,
      NodeType.gateway,
    ),
    (
      'Cloudflare, 2019. One rule in a deploy pinned every CPU at once. A '
          'bad deploy halves a service: scale out around it until it is rolled '
          'back.',
      IncidentKind.badDeploy,
      null,
    ),
    (
      'Knight Capital, 2012. An old flag in a new deploy ran test code '
          'against real orders for 45 minutes. A bad deploy again, with less '
          'warning.',
      IncidentKind.badDeploy,
      null,
    ),
    (
      'AWS Kinesis, 2020. A dependency every other service waited on slowed '
          'down, and the wait spread. The database slows to half speed: give the '
          'services somewhere else to go.',
      IncidentKind.slowDependency,
      null,
    ),
    (
      'GitHub, 2018. A 43-second network cut split the databases in two. '
          'The database goes down for maintenance you did not plan: route around '
          'it.',
      IncidentKind.maintenance,
      null,
    ),
    (
      'Dyn, 2016. A flood of junk traffic from hijacked cameras took a DNS '
          'provider down, and half the web with it. An attack floods a '
          'gateway: a rate limit drops the junk.',
      IncidentKind.ddos,
      null,
    ),
  ];

  static SimulationConfig _famousOutage(SimulationConfig c, LevelBase b) {
    final (_, kind, target) = outages[(b.level - 1) % outages.length];
    final wave = (b.goalWaves / 2).ceil().clamp(2, b.goalWaves);
    return c.copyWith(
      incidents: [Incident(kind, wave: wave, target: target, warn: 8)],
    );
  }

  static String outageBrief(LevelBase b) =>
      outages[(b.level - 1) % outages.length].$1;

  /// Junk traffic floods a door until a rate limit is bought.
  static const underAttack = LevelTemplate(
    id: 'underAttack',
    load: 88,
    name: 'Under attack',
    brief:
        'Junk traffic floods a gateway mid-run, twice the real traffic, and it '
        'takes room everywhere. A rate limit on the gateway drops it for free.',
    debrief:
        'A denial-of-service attack is junk that looks like users. A rate '
        'limit counts requests per client and refuses the ones over a line.',
    rules: _underAttack,
    goal: _throughIncident,
    goalText: _throughIncidentText,
  );

  static SimulationConfig _underAttack(SimulationConfig c, LevelBase b) =>
      c.copyWith(
        startingCredits: c.startingCredits + c.upgradePrice,
        incidents: [
          for (var w = 2; w <= b.goalWaves; w += 3)
            Incident(IncidentKind.ddos, wave: w, warn: 8),
        ],
      );

  /// Clients retry hard.
  static const thunderingHerd = LevelTemplate(
    id: 'thunderingHerd',
    load: 80,
    name: 'Thundering herd',
    brief:
        'Every failed request comes back twice as hard, four times over. '
        'A box that turns one request away sees it again and again: keep '
        'room everywhere.',
    debrief:
        'A thundering herd is everyone asking again at once. Backoff and '
        'room to spare are what stops it.',
    rules: _thunderingHerd,
  );

  static SimulationConfig _thunderingHerd(SimulationConfig c, LevelBase b) =>
      c.copyWith(maxRetries: 4, retryBackoff: 0.8);

  /// Boxes die on a schedule and the rest must not follow.
  static const cascade = LevelTemplate(
    id: 'cascade',
    load: 82,
    name: 'Cascade',
    brief:
        'A service fails every fourth wave and overloaded boxes break faster. '
        'A circuit breaker is for sale: stop the first crash spreading.',
    debrief: 'A cascade starts with one crash. The breaker stops it spreading.',
    rules: _cascade,
    goal: _throughIncident,
    goalText: _throughIncidentText,
  );

  static SimulationConfig _cascade(SimulationConfig c, LevelBase b) =>
      c.copyWith(
        overloadHealthDrain: 14,
        startingCredits: c.startingCredits + c.upgradePrice,
        incidents: [
          for (var w = 3; w <= b.goalWaves; w += 4)
            Incident(IncidentKind.crash, wave: w),
        ],
      );
}

/// Which templates each chapter plays, in rotation, which boxes its shop
/// sells, and whether its levels also carry a twist. The first level of the
/// first chapter that lists a template teaches it.
abstract final class ChapterPlan {
  static const plan = <int, List<String>>{
    2: ['keepingUp'],
    3: ['architect'],
    4: ['longDistance', 'keepingUp'],
    5: ['inheritedMess', 'architect'],
    6: ['newRegions'],
    7: ['blindBalancer'],
    8: ['realTools', 'newRegions'],
    9: ['flashSale', 'blindBalancer'],
    10: ['onABudget', 'keepingUp', 'newRegions'],
    11: ['readHeavy'],
    12: ['realTools', 'readHeavy'],
    13: ['stampede'],
    14: ['migration', 'readHeavy'],
    15: ['architect', 'stampede', 'onABudget'],
    16: ['writeStorm'],
    17: ['realTools', 'writeStorm'],
    18: ['flashSale', 'writeStorm', 'readHeavy'],
    19: ['newRegions', 'migration', 'writeStorm'],
    20: [
      'keepingUp',
      'architect',
      'newRegions',
      'blindBalancer',
      'readHeavy',
      'stampede',
      'writeStorm',
      'onABudget',
      'flashSale',
      'migration',
    ],
    21: ['worldwide'],
    22: ['underAttack'],
    23: ['famousOutages'],
    24: ['thunderingHerd', 'worldwide'],
    25: ['cascade', 'underAttack', 'famousOutages'],
    26: ['onABudget', 'worldwide', 'writeStorm'],
    27: ['famousOutages', 'stampede', 'cascade'],
    28: ['newRegions', 'underAttack', 'flashSale'],
    29: ['migration', 'thunderingHerd', 'readHeavy'],
    30: ['cascade', 'worldwide', 'onABudget', 'writeStorm'],
  };

  /// Chapters whose levels also spring leaks and CVEs (F-5): from the
  /// famous-outages chapter, where incidents are the lesson.
  static const hazardsFrom = 23;

  /// Chapters whose levels also carry a twist from the shared table.
  static const twistedFrom = 26;

  /// What the dock sells in [chapter]: the request path first, then one
  /// new box every five chapters. Endless sells everything.
  static List<NodeType> shopFor(int chapter) => [
    NodeType.service,
    NodeType.database,
    if (chapter >= 6) NodeType.loadBalancer,
    if (chapter >= 11) NodeType.cache,
    if (chapter >= 16) NodeType.queue,
    if (chapter >= 21) NodeType.edge,
    // With the first attacks.
    if (chapter >= 22) ...[NodeType.firewall, NodeType.monitoring],
  ];

  static LevelTemplate forLevel(int chapter, int level) {
    final ids = plan[chapter] ?? const ['keepingUp'];
    return Templates.byId(ids[(level - 1) % ids.length]);
  }

  /// The template [chapter]'s [level] introduces, or null.
  static String? teaches(int chapter, int level) {
    final ids = plan[chapter] ?? const [];
    if (level > ids.length) return null;
    final id = ids[level - 1];
    for (final c in plan.keys) {
      if (c < chapter && plan[c]!.contains(id)) return null;
    }
    return ids.indexOf(id) == level - 1 ? id : null;
  }
}
