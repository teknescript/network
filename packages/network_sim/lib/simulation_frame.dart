import 'entities.dart';
import 'simulation_state.dart';
import 'vec2.dart';

/// Flat, paint-ready projection of one simulation step. Pure data: the painter
/// reads it without touching live simulation objects, and it can be diffed by
/// [revision] alone.
class SimulationFrame {
  final int revision;
  final List<NodeRenderData> nodes;
  final List<ConnectionRenderData> connections;
  final List<PacketRenderData> packets;
  final int score;
  final int wave;
  final double elapsedTime;
  final GameStatus status;

  /// Points (combo-weighted) and the current combo.
  final int points;
  final int combo;

  /// This run's objectives as (text, met).
  final List<(String, bool)> objectives;

  /// Share of the error budget still unspent, in basis points (0..10000).
  final int errorBudgetBp;

  /// Answered share of finished requests, and the level's SLA, in basis
  /// points.
  final int uptimeBp;
  final int slaBp;

  /// Requests that failed this run.
  final int failed;

  /// The bill: credits in hand, what this wave's boxes cost, and whether
  /// the board has been below zero for a wave.
  final int credits;
  final int upkeep;
  final bool broke;

  /// 95th percentile round trip of recent answers, seconds.
  final double p95;

  /// Requests turned away and retried so far.
  final int rejections;

  /// An incident announced and not yet fired, or null.
  final IncidentWarning? incident;

  /// Monitoring is on the board: sparklines and the telemetry rail show.
  final bool telemetry;

  /// Attack requests a firewall dropped.
  final int blocked;

  const SimulationFrame({
    required this.revision,
    required this.nodes,
    required this.connections,
    required this.packets,
    required this.score,
    required this.wave,
    required this.elapsedTime,
    required this.status,
    this.points = 0,
    this.combo = 0,
    this.objectives = const [],
    this.errorBudgetBp = 10000,
    this.uptimeBp = 10000,
    this.slaBp = 9950,
    this.failed = 0,
    this.credits = 0,
    this.upkeep = 0,
    this.broke = false,
    this.p95 = 0,
    this.rejections = 0,
    this.incident,
    this.telemetry = false,
    this.blocked = 0,
  });

  static const empty = SimulationFrame(
    revision: -1,
    nodes: [],
    connections: [],
    packets: [],
    score: 0,
    wave: 1,
    elapsedTime: 0,
    status: GameStatus.running,
  );
}

/// What the HUD says before an incident lands.
class IncidentWarning {
  const IncidentWarning(this.title, this.nodeId, this.secondsLeft);

  final String title;
  final String nodeId;
  final double secondsLeft;
}

class NodeRenderData {
  final String id;
  final NodeType type;
  final NodeStatus status;
  final Vec2 position;
  final double health;

  /// Health this node can heal back to after upgrades. A full bar means this,
  /// not 100.
  final double healthCeiling;
  final double load;
  final int queueLength;
  final int maxQueue;
  final int upgradeCount;
  final bool selected;

  /// Seconds since this node crashed, or null if it has not. Drives the 120ms
  /// collapse; measured in simulation time so it freezes when the run pauses.
  final double? crashAge;

  /// Seconds since an upgrade landed here, or null. Drives the install flash.
  final double? upgradeAge;

  /// Seconds since this node appeared, or null on a hand-built frame (drawn
  /// settled). Drives the drop-in and, for gateways, the arrival ripple.
  final double? age;

  /// Seconds since this node last answered a request, or null.
  final double? servedAge;

  /// 0..1 of the boost still running, 0 when not boosted.
  final double boost;

  /// True when a tap would boost this node now.
  final bool boostReady;

  /// Seconds since a request last failed on this node, and why. Drives the
  /// failure badge.
  final double? failureAge;
  final FailureReason? failure;

  /// A read replica, and the database it copies.
  final bool isReplica;
  final String? primaryId;

  /// Offline for maintenance; running at half speed; a cache whose entries
  /// all expired; a door under attack; a replica behind its primary.
  final bool inMaintenance;
  final bool slowed;
  final bool stampeded;
  final bool underAttack;
  final bool lagging;

  /// Leaking health; patching (offline, [inMaintenance] too); seconds left
  /// before an unpatched CVE is exploited, or null when there is none.
  final bool leaking;
  final bool patching;
  final double? cveSecondsLeft;

  /// T1..T3: which sprite of the atlas this box draws.
  final int tier;

  /// Share of reads a cache or an edge answers itself, 0 elsewhere.
  final double hitRate;

  /// The inspector's numbers: requests a second, failures counted here,
  /// mean wait of the last answers, and those waits for the sparkline.
  final double drain;
  final int rejectedHere;
  final int timeoutsHere;
  final double meanWait;
  final List<double> waits;

  const NodeRenderData({
    required this.id,
    required this.type,
    required this.status,
    required this.position,
    required this.health,
    this.healthCeiling = 100,
    required this.load,
    required this.queueLength,
    required this.maxQueue,
    required this.upgradeCount,
    required this.selected,
    this.crashAge,
    this.upgradeAge,
    this.age,
    this.servedAge,
    this.boost = 0,
    this.boostReady = false,
    this.failureAge,
    this.failure,
    this.isReplica = false,
    this.primaryId,
    this.inMaintenance = false,
    this.slowed = false,
    this.stampeded = false,
    this.underAttack = false,
    this.lagging = false,
    this.leaking = false,
    this.patching = false,
    this.cveSecondsLeft,
    this.tier = 1,
    this.hitRate = 0,
    this.drain = 0,
    this.rejectedHere = 0,
    this.timeoutsHere = 0,
    this.meanWait = 0,
    this.waits = const [],
  });
}

class ConnectionRenderData {
  final String id;

  /// From [a] to [b]: the arrow's direction.
  final Vec2 a;
  final Vec2 b;

  /// 0..1 — drives line weight and dash crowding.
  final double utilisation;
  final bool dead;

  /// Seconds since traffic was rerouted onto this link, or null. Drives the
  /// amber sweep that shows where traffic went after a crash.
  final double? sweepAge;

  /// Seconds since this link was drawn, or null on a hand-built frame.
  final double? age;

  const ConnectionRenderData({
    required this.id,
    required this.a,
    required this.b,
    required this.utilisation,
    required this.dead,
    this.sweepAge,
    this.age,
  });
}

class PacketRenderData {
  final Vec2 position;
  final int payloadSize;

  /// A write: must reach a primary database or a queue.
  final bool isWrite;

  /// An answer on its way home, or a queued write on its way to storage.
  final bool isResponse;
  final bool isJob;

  /// Attack traffic.
  final bool junk;

  /// On a leg that starts or ends at a cache or storage: a read here is a
  /// fetch from data, elsewhere a page request. Render data only.
  final bool dataLeg;

  /// 0..1 of the original budget — drives outline opacity, never fill.
  final double timeoutFraction;

  const PacketRenderData({
    required this.position,
    required this.payloadSize,
    required this.timeoutFraction,
    this.isWrite = false,
    this.isResponse = false,
    this.isJob = false,
    this.junk = false,
    this.dataLeg = false,
  });
}

bool _isData(NodeType t) => t == NodeType.cache || t == NodeType.database;

extension SimulationStateFrame on SimulationState {
  /// [moving] draws one node where a finger is dragging it, without the
  /// state knowing: the move is only real once its command is submitted.
  SimulationFrame toFrame({
    String? selectedNodeId,
    ({String id, Vec2 at})? moving,
  }) {
    Vec2 at(SimNode n) => n.id == moving?.id ? moving!.at : n.position;
    // Link load is read off the endpoints rather than tracked per-link: one
    // fewer thing for the rules to keep in sync, same visual result.
    final connectionData = connections.values
        .map((c) {
          final a = nodes[c.fromId];
          final b = nodes[c.toId];
          final sweptAt = sweepLog[c.id];
          return ConnectionRenderData(
            id: c.id,
            a: a == null ? Vec2.zero : at(a),
            b: b == null ? Vec2.zero : at(b),
            utilisation: ((a?.load ?? 0) + (b?.load ?? 0)) / 2,
            dead:
                !(a?.acceptsTraffic ?? false) || !(b?.acceptsTraffic ?? false),
            sweepAge: sweptAt == null ? null : elapsedTime - sweptAt,
            age: elapsedTime - c.bornAt,
          );
        })
        .toList(growable: false);

    final packetData = <PacketRenderData>[];
    for (final p in packets.values) {
      final from = nodes[p.currentNodeId];
      if (from == null) continue;
      // Queued packets are drawn as a stack under their node instead.
      if (from.queue.contains(p.id)) continue;
      final to = nodes[p.nextNodeId];
      packetData.add(
        PacketRenderData(
          position: to == null ? at(from) : at(from).lerp(at(to), p.progress),
          payloadSize: p.payloadSize,
          timeoutFraction: (p.timeoutBudget / config.timeoutBudget).clamp(0, 1),
          isWrite: p.kind == RequestKind.write,
          isResponse: p.isResponse,
          isJob: p.isJob,
          junk: p.junk,
          dataLeg: _isData(from.type) || (to != null && _isData(to.type)),
        ),
      );
    }

    return SimulationFrame(
      revision: revision,
      nodes: nodes.values
          .map(
            (n) => NodeRenderData(
              id: n.id,
              type: n.type,
              status: n.status,
              position: at(n),
              health: n.health,
              healthCeiling: n.healthCeiling,
              load: n.load,
              queueLength: n.queue.length,
              maxQueue: n.capacity,
              upgradeCount: n.upgrades.length,
              selected: n.id == selectedNodeId,
              crashAge: n.crashedAt == null ? null : elapsedTime - n.crashedAt!,
              upgradeAge: n.lastUpgradeAt == null
                  ? null
                  : elapsedTime - n.lastUpgradeAt!,
              age: elapsedTime - n.bornAt,
              servedAge: n.lastServedAt == null
                  ? null
                  : elapsedTime - n.lastServedAt!,
              boost: n.boostUntil > elapsedTime
                  ? (n.boostUntil - elapsedTime) / config.boostDuration
                  : 0,
              boostReady: n.acceptsTraffic && elapsedTime >= n.boostReadyAt,
              failureAge: n.lastFailureAt == null
                  ? null
                  : elapsedTime - n.lastFailureAt!,
              failure: n.lastFailure,
              isReplica: n.isReplica,
              primaryId: n.primaryId,
              inMaintenance: n.inMaintenance,
              slowed: n.slowed,
              stampeded: n.stampeded,
              underAttack: n.underAttack,
              lagging:
                  n.isReplica &&
                  nodes[n.primaryId]?.lastWriteAt != null &&
                  elapsedTime - nodes[n.primaryId]!.lastWriteAt! <
                      config.replicaLag,
              leaking: n.leaking,
              patching: n.patching,
              cveSecondsLeft: n.cveDueTick == null
                  ? null
                  : (n.cveDueTick! - tick) / 60,
              tier: n.tier,
              hitRate: n.type == NodeType.cache ? n.hitRate : n.edgeHitRate,
              drain: n.effectiveDrain,
              rejectedHere: n.rejectedHere,
              timeoutsHere: n.timeoutsHere,
              meanWait: n.meanWait,
              waits: List.unmodifiable(n.recentWaits),
            ),
          )
          .toList(growable: false),
      connections: connectionData,
      packets: packetData,
      score: score,
      wave: wave,
      elapsedTime: elapsedTime,
      status: status,
      points: points,
      combo: combo,
      objectives: [
        for (final o in objectives) (o.text, objectivesMet.contains(o.id)),
      ],
      errorBudgetBp: errorBudgetBp,
      uptimeBp: uptimeBp,
      slaBp: config.slaBp,
      failed: droppedPackets,
      credits: credits,
      upkeep: upkeep,
      broke: brokeSinceWave != null,
      p95: p95,
      rejections: rejections,
      telemetry: telemetry,
      blocked: blocked,
      incident: switch (pendingIncident) {
        final p? => IncidentWarning(
          p.incident.title,
          p.nodeId,
          (p.fireAt - elapsedTime).clamp(0, double.infinity),
        ),
        null => null,
      },
    );
  }
}
