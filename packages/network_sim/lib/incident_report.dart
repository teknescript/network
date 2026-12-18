import 'entities.dart';
import 'objectives.dart';
import 'simulation_config.dart';
import 'simulation_state.dart';
import 'upgrades.dart';

/// One line of the incident timeline.
class TimelineEntry {
  final double atTime;
  final String text;
  const TimelineEntry(this.atTime, this.text);
}

/// A post-mortem in the format real engineering teams write after an outage:
/// impact, timeline, root cause, contributing factors, and what would have
/// prevented it.
///
/// Built from the finished simulation with plain rules, so every sentence is
/// traceable to a number the run actually produced — nothing is guessed.
class IncidentReport {
  final String title;
  final String impact;
  final List<TimelineEntry> timeline;
  final String rootCause;
  final List<String> contributing;
  final List<String> prevention;

  const IncidentReport({
    required this.title,
    required this.impact,
    required this.timeline,
    required this.rootCause,
    required this.contributing,
    required this.prevention,
  });

  /// Timeline rows kept. Older gateway openings drop first.
  static const int maxTimeline = 6;

  factory IncidentReport.from(SimulationState s) {
    final finished = s.requestsFinished;
    final percent = finished == 0 ? 0 : (s.droppedPackets * 100 / finished);
    final impact =
        '${s.droppedPackets} of $finished requests failed '
        '(${percent.toStringAsFixed(1)}%) against a '
        '${bpText(s.config.slaBp)}% availability target. '
        'Up for ${clock(s.elapsedTime)}, reached wave ${s.wave}.';

    final top = _topReason(s);
    final cause = s.goalMissed ? _goalCause(s) : _rootCause(s, top);
    final contributing = <String>[];
    final prevention = <String>[cause.fix];

    // A cascade is only a contributing factor when the crash was not itself the
    // root cause.
    if (s.crashLog.length > 1) {
      contributing.add(
        'A cascade: ${s.crashLog.length} nodes crashed, starting with '
        '${s.crashLog.first.nodeId}.',
      );
      prevention.add(
        'A circuit breaker on a service sheds requests to a failing neighbour '
        'instead of queueing for it, which stops a cascade one node early.',
      );
    }
    final unlinked = s.unlinkedGateways();
    if (top != FailureReason.noRoute && unlinked.isNotEmpty) {
      contributing.add('${unlinked.join(', ')} had no route to a database.');
    }
    final databases = s.nodes.values
        .where((n) => n.type == NodeType.database)
        .toList();
    if (databases.length == 1 && databases.first.load > 0.6) {
      contributing.add(
        '${databases.first.id} was the only database: a single point of '
        'failure every request depended on.',
      );
      prevention.add(
        'A second database, or a read replica, removes the single point of '
        'failure.',
      );
    }
    // Credits held but never spent is the most fixable mistake.
    final cheapest = SimulationConfig.defaultPrices.values.reduce(
      (a, b) => a < b ? a : b,
    );
    if (s.credits >= cheapest * 2) {
      contributing.add('${s.credits} credits were never spent.');
      prevention.add('Buy capacity as soon as a queue starts to build.');
    }
    if (s.spikeRemaining > 0) {
      contributing.add('The wave ${s.wave} traffic spike was underway.');
    }
    if (s.incidentLog.isNotEmpty) {
      final last = s.incidentLog.last;
      contributing.add(
        '${last.incident.title}: ${last.text} at ${clock(last.atTime)}.',
      );
    }
    if (s.repossessed.isNotEmpty) {
      contributing.add(
        'Over budget: ${s.repossessed.join(', ')} '
        '${s.repossessed.length == 1 ? 'was' : 'were'} taken back.',
      );
      prevention.add('Keep upkeep under what the board earns.');
    }

    return IncidentReport(
      title: cause.title,
      impact: impact,
      timeline: _timeline(s),
      rootCause: cause.text,
      contributing: contributing,
      prevention: prevention,
    );
  }

  /// The goal's waves ended with part of it unmet (v20): that part.
  static ({String title, String text, String fix}) _goalCause(
    SimulationState s,
  ) {
    final goal = s.goal!;
    final unmet = switch (goal) {
      AllOf(:final all) => all.firstWhere(
        (o) => !o.isMet(s),
        orElse: () => goal,
      ),
      _ => goal,
    };
    final ended = 'When wave ${s.wave - 1} ended';
    return switch (unmet) {
      P95Under(:final seconds) => (
        title: 'Answers were too slow',
        text:
            '$ended, nineteen in twenty answers took up to '
            '${s.p95.toStringAsFixed(1)} s; the goal asked for '
            '${seconds.toStringAsFixed(0)} s.',
        fix:
            'Keep links short and every box under its line, so answers '
            'come back fast.',
      ),
      UnderBudget() => (
        title: 'The board was out of credit',
        text:
            '$ended the board had ${s.credits} credits; the goal asked to '
            'stay in credit.',
        fix: 'Keep upkeep under what the board earns.',
      ),
      MaxNodes(:final count) => (
        title: 'Too many boxes',
        text:
            '$ended the board ran more than $count boxes; the goal asked '
            'for at most $count.',
        fix: 'Do more with fewer boxes: scale up before buying another.',
      ),
      _ => (
        title: 'The goal was not met',
        text: '$ended part of the goal was still not met.',
        fix: 'Read the goal on the brief before the first wave.',
      ),
    };
  }

  static FailureReason? _topReason(SimulationState s) {
    FailureReason? top;
    for (final MapEntry(:key, :value) in s.failuresBy.entries) {
      if (value > 0 && (top == null || value > s.failuresBy[top]!)) top = key;
    }
    return top;
  }

  static ({String title, String text, String fix}) _rootCause(
    SimulationState s,
    FailureReason? top,
  ) {
    switch (top) {
      case FailureReason.noRoute:
        final unlinked = s.unlinkedGateways();
        if (unlinked.isNotEmpty) {
          final id = unlinked.first;
          final opened = s.gatewayOpenedAt[id];
          return (
            title: '$id had nowhere to send requests',
            text:
                '$id${opened == null ? '' : ' came online at ${clock(opened)} and'}'
                ' had no route through a service to a database, so every '
                'request it received failed.',
            fix: opened == null
                ? 'Keep a route from $id through a service to a database.'
                : 'Link each new gateway to a service the moment it appears.',
          );
        }
        return (
          title: 'Requests had nowhere to go',
          text:
              'Requests arrived with no live route through a service to a '
              'database, usually because the nodes on that route had crashed.',
          fix: 'Give every gateway two independent routes to a database.',
        );
      case FailureReason.timeout:
        final slowest = _mostTimeouts(s);
        if (_downOnRoute(s, slowest) case final down?) {
          return _downCause(s, down, slowest!, 'timed out');
        }
        return (
          title: slowest == null
              ? 'Requests timed out'
              : 'Requests timed out at ${slowest.id}',
          text: slowest == null
              ? 'Requests waited longer than their timeout.'
              : 'Requests waited at ${slowest.id} longer than the '
                    '${s.config.timeoutBudget.round()}s timeout: it received '
                    'more work than it could drain.',
          fix: slowest == null
              ? 'Add capacity where queues are longest.'
              : _capacityFix(slowest),
        );
      case FailureReason.rejected:
        final fullest = _mostRejections(s);
        if (_downOnRoute(s, fullest) case final down?) {
          return _downCause(s, down, fullest!, 'turned away');
        }
        return (
          title: fullest == null
              ? 'Requests were turned away'
              : 'Requests were turned away at ${fullest.id}',
          text: fullest == null
              ? 'Requests arrived at full queues and were refused.'
              : '${fullest.id} was full and refused '
                    '${fullest.rejectedHere} requests: it received more '
                    'work than its queue could hold.',
          fix: fullest == null
              ? 'Add capacity where queues are fullest.'
              : _capacityFix(fullest),
        );
      case FailureReason.dropped:
        final first = s.crashLog.firstOrNull;
        return (
          title: first == null
              ? 'Requests were dropped'
              : '${first.nodeId} crashed',
          text: first == null
              ? 'Requests were lost when nodes were removed or shed load.'
              : '${first.nodeId} crashed at '
                    '${(first.loadAtCrash * 100).round()}% queue and dropped '
                    'every request it was holding.',
          fix: first == null
              ? 'Remove nodes only when their traffic has another route.'
              : _capacityFix(s.nodes[first.nodeId]),
        );
      case null:
        return (
          title: 'The system went quiet',
          text: 'No requests failed; the run was ended by hand.',
          fix: 'Keep going next time.',
        );
    }
  }

  /// The root cause behind a box that only turned requests away or let
  /// them time out (I19): a box on its route onward (it, or one it feeds)
  /// that crashed during the run, the first crash first, else one that is
  /// down now (an outage or a patch). The backed-up box is the symptom.
  static SimNode? _downOnRoute(SimulationState s, SimNode? from) {
    if (from == null) return null;
    final route = <String>{from.id};
    final todo = [from.id];
    while (todo.isNotEmpty) {
      final at = todo.removeLast();
      for (final c in s.connections.values) {
        if (c.fromId == at && route.add(c.toId)) todo.add(c.toId);
      }
    }
    for (final c in s.crashLog) {
      if (route.contains(c.nodeId) && s.nodes[c.nodeId] != null) {
        return s.nodes[c.nodeId];
      }
    }
    for (final id in route) {
      final n = s.nodes[id];
      if (n != null && !n.acceptsTraffic) return n;
    }
    return null;
  }

  static ({String title, String text, String fix}) _downCause(
    SimulationState s,
    SimNode down,
    SimNode symptom,
    String failed,
  ) {
    final crash = s.crashLog.where((c) => c.nodeId == down.id).firstOrNull;
    final what = crash == null
        ? '${down.id} went down'
        : '${down.id} crashed at ${clock(crash.atTime)}';
    return (
      title: crash == null ? '${down.id} went down' : '${down.id} crashed',
      text: down.id == symptom.id
          ? '$what, and requests were $failed there.'
          : '$what. With it down, ${symptom.id} backed up and requests were '
                '$failed there.',
      fix: _capacityFix(down),
    );
  }

  /// What to buy for a node that could not keep up, named by its real term.
  static String _capacityFix(SimNode? node) => switch (node?.type) {
    NodeType.database =>
      'Add a read replica of ${node!.id} (Clone), a cache in front of it, or '
          'an ${Upgrades.byId(UpgradeId.dbIndex).name.toLowerCase()} on it.',
    NodeType.service =>
      'Add a second service beside ${node!.id} (Clone): that is horizontal '
          'scale.',
    NodeType.gateway =>
      'Put an edge after ${node!.id} to answer reads before they come in, '
          'or ${Upgrades.byId(UpgradeId.tlsOffload).name} on it.',
    NodeType.loadBalancer =>
      'Put a second load balancer beside ${node!.id} to split the traffic.',
    NodeType.edge => 'Put a second edge beside ${node!.id}, or Prefetch on it.',
    NodeType.cache => 'Add a second cache beside ${node!.id}, or a bigger one.',
    NodeType.queue =>
      'Give ${node!.id} more workers: a second service it feeds.',
    NodeType.firewall =>
      'Put a second firewall beside ${node!.id} to split the traffic.',
    NodeType.monitoring => 'Add capacity where queues are longest.',
    null => 'Add capacity where queues are longest.',
  };

  static SimNode? _mostRejections(SimulationState s) {
    SimNode? worst;
    for (final n in s.nodes.values) {
      if (n.rejectedHere > (worst?.rejectedHere ?? 0)) worst = n;
    }
    return worst;
  }

  static SimNode? _mostTimeouts(SimulationState s) {
    SimNode? worst;
    for (final n in s.nodes.values) {
      if (n.timeoutsHere > (worst?.timeoutsHere ?? 0)) worst = n;
    }
    return worst;
  }

  static List<TimelineEntry> _timeline(SimulationState s) {
    final entries = <TimelineEntry>[
      for (final MapEntry(:key, :value) in s.gatewayOpenedAt.entries)
        TimelineEntry(value, '$key came online'),
      for (final e in s.incidentLog)
        TimelineEntry(e.atTime, '${e.incident.title}: ${e.text}'),
      for (final c in s.crashLog)
        TimelineEntry(
          c.atTime,
          c.causedById == null
              ? '${c.nodeId} crashed at ${(c.loadAtCrash * 100).round()}% queue'
              : '${c.nodeId} crashed, overloaded by ${c.causedById}\'s traffic',
        ),
    ]..sort((a, b) => a.atTime.compareTo(b.atTime));
    final kept = entries.length > maxTimeline - 1
        ? entries.sublist(entries.length - (maxTimeline - 1))
        : entries;
    return [
      ...kept,
      TimelineEntry(
        s.elapsedTime,
        s.errorBudgetLeft < 0 ? 'Error budget spent' : 'Run ended by hand',
      ),
    ];
  }

  /// mm:ss of simulation time.
  static String clock(double seconds) {
    final d = Duration(seconds: seconds.round());
    return '${d.inMinutes.toString().padLeft(2, '0')}:'
        '${(d.inSeconds % 60).toString().padLeft(2, '0')}';
  }
}
