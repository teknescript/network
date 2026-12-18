import '../entities.dart';
import '../incidents.dart';
import '../seeded_random.dart';
import '../simulation_state.dart';

/// Step 1b: announce the wave's incident, then fire it; expire the effects
/// of earlier ones.
abstract final class IncidentRules {
  static SimulationState tick(SimulationState s, double dt) {
    final cfg = s.config;
    if (s.pendingIncident == null) {
      final due = _dueThisWave(s);
      if (due != null) {
        final intoWave = s.elapsedTime % cfg.waveDuration;
        if (intoWave >= due.at && !s.incidentsAnnounced.contains(s.wave)) {
          s.incidentsAnnounced.add(s.wave);
          // A drawn incident never hits the only box of its kind: that is a
          // scripted lesson, not luck.
          final scripted = cfg.incidents.contains(due);
          final target = _target(s, due, spareOnly: !scripted);
          if (target != null) {
            s.pendingIncident = PendingIncident(
              due,
              target,
              s.elapsedTime + due.warn,
            );
          }
        }
      }
    }
    final pending = s.pendingIncident;
    if (pending != null && s.elapsedTime >= pending.fireAt) {
      s.pendingIncident = null;
      _fire(s, pending);
    }
    _hazards(s);
    for (final node in s.nodes.values) {
      if (node.maintenanceUntil != null &&
          s.elapsedTime >= node.maintenanceUntil!) {
        node.maintenanceUntil = null;
        node.patching = false;
        s.invalidatePaths();
      }
      if (node.slowUntil != null && s.elapsedTime >= node.slowUntil!) {
        node.slowUntil = null;
      }
      if (node.stampedeUntil != null && s.elapsedTime >= node.stampedeUntil!) {
        node.stampedeUntil = null;
      }
      if (node.ddosUntil != null && s.elapsedTime >= node.ddosUntil!) {
        node.ddosUntil = null;
      }
    }
    return s;
  }

  /// Leaks and CVEs: halfway through every [SimulationConfig.hazardEvery]-th
  /// wave from [SimulationConfig.hazardsFromWave], one live box drawn from
  /// the seed springs one or the other; never the only live box of its
  /// kind. A CVE left unpatched until its tick is exploited: attack junk
  /// floods the box.
  static void _hazards(SimulationState s) {
    final cfg = s.config;
    final from = cfg.hazardsFromWave;
    if (from > 0 &&
        s.wave >= from &&
        (s.wave - from) % cfg.hazardEvery == 0 &&
        s.hazardWave != s.wave &&
        s.elapsedTime % cfg.waveDuration >= cfg.waveDuration / 2) {
      s.hazardWave = s.wave;
      // Like a drawn incident, never the only live box of its kind.
      final live = s.nodes.values.where((n) => n.acceptsTraffic).toList();
      final options =
          live
              .where(
                (n) =>
                    n.type != NodeType.gateway &&
                    n.type != NodeType.monitoring &&
                    !n.leaking &&
                    !n.hasCve &&
                    live.where((o) => o.type == n.type).length >= 2,
              )
              .map((n) => n.id)
              .toList()
            ..sort();
      if (options.isNotEmpty) {
        // Its own stream, from the run's seed and the wave: replayable like
        // any draw, and a hazard never reshuffles the run's traffic.
        final r = SeededRandom(s.seed * 7919 + s.wave);
        final leak = r.nextInt(2) == 0;
        final node = s.nodes[options[r.nextInt(options.length)]]!;
        if (leak) {
          node.leaking = true;
        } else {
          node.cveDueTick = s.tick + cfg.cveTicks;
        }
      }
    }
    for (final node in s.nodes.values) {
      final due = node.cveDueTick;
      // On the step that ends at tick [due]: 720 steps after the spawn.
      if (due == null || s.tick + 1 < due) continue;
      node.cveDueTick = null;
      _flood(s, node);
    }
  }

  /// The hole is exploited: attack junk fills every free slot in the box's
  /// queue. It turns real requests away until it drains, overloads the box
  /// meanwhile, and what it forwards loads the boxes behind it.
  static void _flood(SimulationState s, SimNode node) {
    while (node.hasRoom) {
      final p = Packet(
        id: s.nextId('junk'),
        originId: node.id,
        destinationId: node.id,
        path: [node.id],
        timeoutBudget: s.config.timeoutBudget,
        junk: true,
      );
      s.packets[p.id] = p;
      node.queue.add(p.id);
    }
  }

  /// The listed incident for this wave, or a seeded one in a run that draws
  /// its own. The draw happens once per wave, when the wave begins.
  static Incident? _dueThisWave(SimulationState s) {
    final cfg = s.config;
    for (final i in cfg.incidents) {
      if (i.wave == s.wave) return i;
    }
    final from = cfg.randomIncidentsFromWave;
    if (from > 0 &&
        s.wave >= from &&
        (s.wave - from) % cfg.randomIncidentEvery == 0) {
      return s.randomIncidents.putIfAbsent(
        s.wave,
        () => Incident(
          IncidentKind.values[s.rng.nextInt(IncidentKind.values.length)],
          wave: s.wave,
        ),
      );
    }
    return null;
  }

  /// A live node of the incident's type, drawn from the seed. Null when the
  /// board has none: an incident with nothing to hit does not happen.
  static String? _target(
    SimulationState s,
    Incident i, {
    bool spareOnly = false,
  }) {
    final live = s.nodes.values.where(
      (n) => n.type == i.targetType && n.acceptsTraffic,
    );
    // A drawn incident never hits the only box of its kind; an attack on a
    // door is survivable with one door, so doors are exempt.
    if (spareOnly && i.kind != IncidentKind.ddos && live.length < 2) {
      return null;
    }
    final options =
        live
            .where(
              (n) =>
                  i.kind != IncidentKind.linkCut || n.connectionIds.isNotEmpty,
            )
            .where((n) => i.kind != IncidentKind.maintenance || !n.isReplica)
            .map((n) => n.id)
            .toList()
          ..sort();
    if (options.isEmpty) return null;
    return options[s.rng.nextInt(options.length)];
  }

  static void _fire(SimulationState s, PendingIncident p) {
    final node = s.nodes[p.nodeId];
    if (node == null) return;
    s.incidentLog.add(IncidentEvent(p.incident, node.id, s.elapsedTime));
    switch (p.incident.kind) {
      case IncidentKind.crash:
        // FailureRules crashes it this tick: the same path as overload, so
        // the cascade that follows is the real one.
        node.health = 0;
      case IncidentKind.linkCut:
        final links = node.connectionIds.toList()..sort();
        if (links.isEmpty) return;
        s.removeConnection(links[s.rng.nextInt(links.length)]);
      case IncidentKind.maintenance:
        node.maintenanceUntil = s.elapsedTime + Incident.duration;
        s.invalidatePaths();
      case IncidentKind.badDeploy || IncidentKind.slowDependency:
        node.slowUntil = s.elapsedTime + Incident.duration;
      case IncidentKind.cacheStampede:
        node.stampedeUntil = s.elapsedTime + Incident.duration;
      case IncidentKind.ddos:
        node.ddosUntil = s.elapsedTime + Incident.duration;
    }
  }
}
