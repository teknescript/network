import 'package:test/test.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/incident_report.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_state.dart';

void main() {
  test('an unlinked gateway is named as the root cause, with its time', () {
    final sim = GameSimulation(state: SimulationState(seed: 1));
    startingBoard().forEach(sim.submit);
    while (!sim.isOver) {
      sim.stepExact(60);
    }
    final report = IncidentReport.from(sim.state);

    expect(report.title, 'gw-2 had nowhere to send requests');
    expect(report.rootCause, contains('came online at 00:20'));
    expect(report.timeline.first.text, 'gw-2 came online');
    expect(report.timeline.last.text, 'Error budget spent');
    expect(report.prevention.first, contains('Link each new gateway'));
    expect(report.impact, contains('97.0% availability target'));
  });

  test('timeouts blame the node where requests waited, by its real fix', () {
    final s = SimulationState(seed: 1);
    startingBoard().forEach((c) => c.applyTo(s));
    s.nodes['api-1']!.timeoutsHere = 12;
    s.wave = 2;
    s.fail(FailureReason.timeout, 120);

    final report = IncidentReport.from(s);
    expect(report.title, 'Requests timed out at api-1');
    expect(report.prevention.first, contains('horizontal scale'));
    expect(report.timeline.single.text, 'Error budget spent');
  });

  test('a crash on the route outranks the box that turned visitors away '
      '(I19)', () {
    final s = SimulationState(seed: 1);
    startingBoard().forEach((c) => c.applyTo(s));
    // db-1 went down; api-1 backed up in front of it and refused the most.
    s.nodes['api-1']!.rejectedHere = 30;
    s.crashLog.add(
      const CrashEvent(nodeId: 'db-1', atTime: 31, loadAtCrash: 1),
    );
    s.wave = 2;
    s.fail(FailureReason.rejected, 120);

    final report = IncidentReport.from(s);
    expect(report.title, 'db-1 crashed');
    expect(report.rootCause, contains('db-1 crashed at 00:31'));
    expect(report.rootCause, contains('api-1 backed up'));
    expect(report.prevention.first, contains('read replica of db-1'));
  });

  test('a crash off the route leaves the fullest box named (I19)', () {
    final s = SimulationState(seed: 1);
    startingBoard().forEach((c) => c.applyTo(s));
    s.nodes['db-1']!.rejectedHere = 30;
    // api-1 sits before db-1, not on its route onward.
    s.crashLog.add(
      const CrashEvent(nodeId: 'api-1', atTime: 31, loadAtCrash: 1),
    );
    s.wave = 2;
    s.fail(FailureReason.rejected, 120);
    expect(IncidentReport.from(s).title, 'Requests were turned away at db-1');
  });

  test(
    'a run ended by hand says so rather than claiming the budget ran out',
    () {
      final s = SimulationState(seed: 1);
      startingBoard().forEach((c) => c.applyTo(s));
      final report = IncidentReport.from(s);
      expect(report.title, 'The system went quiet');
      expect(report.timeline.last.text, 'Run ended by hand');
    },
  );
}
