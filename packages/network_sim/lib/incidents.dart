import 'entities.dart';

/// Something that goes wrong on a schedule: the failures real systems have
/// besides overload. A level lists them; Endless draws them from the seed.
enum IncidentKind {
  /// One node goes down, as if its machine died.
  crash,

  /// One link disappears: a cable, a route, a firewall rule.
  linkCut,

  /// One database is taken offline for a while, announced ahead.
  maintenance,

  /// A release halves one service's throughput until it is rolled back.
  badDeploy,

  /// A dependency slows: one database answers at half speed for a while.
  slowDependency,

  /// A cache's entries all expire at once: every read misses and storage
  /// takes the flood.
  cacheStampede,

  /// Junk traffic floods one gateway. A rate limit drops it at the door.
  ddos,
}

/// One scheduled incident. [wave] is when it is announced; it fires [warn]
/// seconds later, so the player gets the warning a real on-call would.
class Incident {
  const Incident(
    this.kind, {
    required this.wave,
    this.at = 6,
    this.warn = 5,
    this.target,
  });

  final IncidentKind kind;
  final int wave;

  /// The node type to hit, when not the kind's usual one.
  final NodeType? target;

  /// Seconds into [wave] the warning shows.
  final double at;

  /// Seconds between the warning and the incident.
  final double warn;

  /// Seconds a maintenance window, bad deploy, slow dependency, stampede or
  /// attack lasts.
  static const double duration = 30;

  /// The node type this incident picks its target from.
  NodeType get targetType =>
      target ??
      switch (kind) {
        IncidentKind.crash || IncidentKind.badDeploy => NodeType.service,
        IncidentKind.linkCut => NodeType.service,
        IncidentKind.maintenance ||
        IncidentKind.slowDependency => NodeType.database,
        IncidentKind.cacheStampede => NodeType.cache,
        IncidentKind.ddos => NodeType.gateway,
      };

  /// What the warning says, for the HUD and the report.
  String get title => switch (kind) {
    IncidentKind.crash => 'Hardware failure',
    IncidentKind.linkCut => 'Link cut',
    IncidentKind.maintenance => 'Planned maintenance',
    IncidentKind.badDeploy => 'Bad deploy',
    IncidentKind.slowDependency => 'Slow dependency',
    IncidentKind.cacheStampede => 'Cache stampede',
    IncidentKind.ddos => 'Attack traffic',
  };

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'wave': wave,
    if (at != 6) 'at': at,
    if (warn != 5) 'warn': warn,
    if (target != null) 'target': target!.name,
  };

  static Incident fromJson(Map<String, Object?> json) {
    final kind = IncidentKind.values
        .where((k) => k.name == json['kind'])
        .firstOrNull;
    if (kind == null) throw FormatException('unknown incident: $json');
    return Incident(
      kind,
      wave: (json['wave'] as num).toInt(),
      at: (json['at'] as num?)?.toDouble() ?? 6,
      warn: (json['warn'] as num?)?.toDouble() ?? 5,
      target: NodeType.values
          .where((t) => t.name == json['target'])
          .firstOrNull,
    );
  }
}

/// An incident announced and waiting to fire, or firing now.
class PendingIncident {
  const PendingIncident(this.incident, this.nodeId, this.fireAt);

  final Incident incident;

  /// The node it will hit; for a link cut, the node that loses a link.
  final String nodeId;
  final double fireAt;
}

/// One incident that happened, for the timeline.
class IncidentEvent {
  const IncidentEvent(this.incident, this.nodeId, this.atTime);

  final Incident incident;
  final String nodeId;
  final double atTime;

  String get text => switch (incident.kind) {
    IncidentKind.crash => '$nodeId hardware failed',
    IncidentKind.linkCut => 'a link to $nodeId was cut',
    IncidentKind.maintenance => '$nodeId went down for maintenance',
    IncidentKind.badDeploy => 'a bad deploy slowed $nodeId',
    IncidentKind.slowDependency => '$nodeId slowed down',
    IncidentKind.cacheStampede => 'every entry in $nodeId expired at once',
    IncidentKind.ddos => 'junk traffic flooded $nodeId',
  };
}
