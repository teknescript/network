import 'daily.dart';
import 'game_simulation.dart';
import 'objectives.dart';
import 'player_command.dart';
import 'simulation_config.dart';

/// What the server recomputes for an uploaded run. The phone's numbers are
/// a claim; these are the official ones.
class RunVerdict {
  const RunVerdict({
    required this.rankedPoints,
    required this.points,
    required this.wave,
    required this.tick,
    required this.over,
  });

  /// The first life only: what leaderboards take.
  final int rankedPoints;
  final int points;
  final int wave;
  final int tick;

  /// Whether the run had ended by [tick]. An unfinished run never ranks.
  final bool over;

  Map<String, Object> toJson() => {
    'rankedPoints': rankedPoints,
    'points': points,
    'wave': wave,
    'tick': tick,
    'over': over,
  };
}

/// Bumped whenever the rules change what a command log produces. A run saved
/// under other rules would rebuild a different board, so it is not offered,
/// and the server refuses a run played under other rules instead of flagging
/// it.
/// v2: budget, service-to-database requests, error budget.
/// v3: start-link ids, gateway warm-up, 2 credits per request.
/// v4: cards instead of credits, boost, reboot, 20-second waves.
/// v5: a read replica adds throughput instead of queue room.
/// v6: a request goes to the quickest service and database, not a random
/// one; doors pass on 16 a second; traffic grows slower from wave 8.
/// v7: an upgrade card also gives the wave's needed box card.
/// v8: clients retry a timed-out or dropped request with exponential
/// backoff and seeded jitter, up to maxRetries.
/// v9: gateways never crash; full queues reject; the balancer routes and a
/// gateway takes turns; reads and writes; replica as a node; caches answer
/// a share of reads; scheduled incidents; link capacity; upkeep credits;
/// unguided offers.
/// v10: seven box types, directed links, round trips, a credits shop
/// instead of cards, rejects retried and counted once, jobs, stampedes and
/// attacks.
/// v11: a node's timeout multiplier applies while it holds a request (Longer
/// TTL and Batching cost wait time; before, only a gateway's counted).
/// v12: the board is tiles: a placed or moved box snaps to its tile's
/// centre, one box a tile, and new gateways open on free tiles.
/// v13: the error budget is a 99.5% SLA in integer basis points (`slaBp`):
/// failures allowed = grace + (10000 - slaBp) * finished ~/ 10000, with a
/// larger grace (100 by default, sized to the level in chapters); a second
/// chance restores 40% of the allowed failures in integers.
/// v14: two new boxes. A firewall (gateway -> firewall -> edge, balancer or
/// service) drops attack junk on arrival, up to its drain rate a second,
/// counted as blocked; monitoring takes no links and turns on telemetry.
/// v15: leaks and CVEs. A leaking box loses `leakDrain` health a second
/// and does not heal; a CVE left `cveTicks` unpatched is exploited: attack
/// junk fills the box's queue. One of the two hits a spare box (never the
/// only live one of its kind) halfway through every `hazardEvery`-th wave
/// from `hazardsFromWave` (Endless from 7, chapters from 23), drawn from
/// its own stream seeded by (seed, wave). A crash clears both. Patching is
/// a reason for the offline window.
/// v16: operator verbs. Repair (15% of the box's price, rounded up; health
/// to its ceiling), Restart (free, 120 ticks offline, clears a leak), Patch
/// (free, 180 ticks offline as patching, clears a CVE), Failover (a replica
/// becomes the primary; the old one its replica), TierUp (T1 -> T2 -> T3,
/// 40c then 60c, capacity and drain to 150% then 200%) and Clone (a box
/// with its links in one command; a database's clone is a replica). Each is
/// legal by the box's state; strict replay refuses the rest.
/// v17: Plan and Run phases, logged as EnterPlan / RunWave. Plan stops the
/// clock (a step does nothing) and sells at the plain price; Run sells at
/// `emergencyPercent` (150%, rounded up). A box removed within `undoTicks`
/// (180) of being bought refunds everything spent on it (price, repairs,
/// tiers, upgrades); later, its whole price in Plan and half in Run. Strict
/// replay refuses Plan twice, Run outside Plan, and a command stamped past
/// the tick Plan froze. The between-wave lull (`lullTicks`, 45) is a window
/// of ticks the client paces at a quarter speed; it changes no rule.
/// v18: `quietUntilLinked` (off by default): a door with no route through
/// a server to a vault sends nothing and draws no random number, so a first
/// lesson cannot fail before anything is linked (I14).
/// v19: the between-wave window holds. From the first tick of every wave
/// after the first the clock stands still (`inLull`) until a logged
/// RunWave: the client sends it when the player taps OK or 5 s pass. The
/// 45-tick quarter-speed lull (`lullTicks`) is gone. Strict replay refuses
/// a command stamped past the tick the window began, and RunWave with the
/// clock already running.
/// v20: a goal with waves is decided the step its last wave ends: won if the
/// rest of it holds, lost (`goalMissed`) if not. Before, a level whose goal
/// paired its waves with a live condition (p95, in credit, at most N boxes)
/// played on past them until the condition held or the run failed (D7).
/// That step bills no upkeep and opens no door, and a second chance never
/// reopens a missed goal.
///
/// v21: the heart ring. From wave 2 the run may fail
/// max(30000, (10000 - slaBp) * counted) + extraGrace (1/10000 failures);
/// wave 1 is free. Floor of three failures; `errorGrace` and `easeBp` are
/// ignored (easing removed). Second Chance: once per run, only after a
/// budget failure, +40% of the budget. Default slaBp 9700.
const int rulesVersion = 21;

/// Longest run the server will replay: twenty minutes of game time, well
/// past any real Endless run (wave 17 is under six) and short enough that
/// a crafted log cannot hold the replay service for long.
const maxVerifyTicks = 20 * 60 * 60;

/// The rules a run was played under. Endless plays the defaults; a Daily
/// plays its date's challenge, including any Remote Config override already
/// added with [Daily.addOverrides].
SimulationConfig configFor({required String mode, int? date}) {
  if (mode == 'endless') return SimulationConfig.endless;
  if (mode == 'daily' && date != null) return Daily.forDay(date).config;
  if (mode == 'weekly' && date != null) return Weekly.forWeek(date).config;
  throw ArgumentError('unknown run: $mode $date');
}

/// The goal a Daily or Weekly ends on as won; Endless has none.
Objective? goalFor({required String mode, int? date}) => switch (mode) {
  'daily' when date != null => Daily.forDay(date).goal,
  'weekly' when date != null => Weekly.forWeek(date).goal,
  _ => null,
};

/// Replays [log] on [seed] to [endTick] and reads the result.
///
/// The log is the phone's claim. Its starting board is ignored and the
/// canonical one used; a free placement, a command out of tick order, a
/// placement or upgrade without its card, a link the rules refuse or a move
/// of a node that does not exist all throw, so a crafted log cannot rank.
RunVerdict verifyRun({
  required int seed,
  required SimulationConfig config,
  required List<PlayerCommand> log,
  required int endTick,
  Objective? goal,
}) {
  if (endTick < 0 || endTick > maxVerifyTicks) {
    throw ArgumentError.value(endTick, 'endTick');
  }
  var last = 0;
  for (final c in log) {
    if (c.tick < last) {
      throw FormatException('command out of order at ${c.tick}');
    }
    last = c.tick;
  }
  final played = [
    ...startingBoard(),
    for (final c in log)
      if (c is! PlaceNode || !c.free) c,
  ];
  final s = GameSimulation.replay(
    seed,
    played,
    untilTick: endTick,
    config: config,
    goal: goal,
    strict: true,
  ).state;
  return RunVerdict(
    rankedPoints: s.rankedPoints,
    points: s.points,
    wave: s.wave,
    tick: s.tick,
    over: !s.isRunning,
  );
}
