import 'package:test/test.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_state.dart';

/// The 99.5% SLA (F-2): the error budget and uptime in integer basis points.
void main() {
  SimulationState run({int served = 0, int failed = 0, int grace = 10}) {
    final s = SimulationState(
      seed: 1,
      config: SimulationConfig(errorGrace: grace),
    );
    s.score = served;
    if (failed > 0) s.fail(FailureReason.noRoute, failed);
    return s;
  }

  test('nothing finished: full uptime, the whole grace left', () {
    final s = run();
    expect(s.uptimeBp, 10000);
    expect(s.allowedFailures, 10);
    expect(s.errorBudgetBp, 10000);
  });

  test('allowed failures: grace plus 0.5% of finished, rounded down', () {
    // 1990 + 10 = 2000 finished: 10 from the SLA, 10 grace.
    final s = run(served: 1990, failed: 10);
    expect(s.allowedFailures, 20);
    expect(s.errorBudgetLeft, 10);
    expect(s.errorBudgetBp, 5000);
    expect(s.uptimeBp, 9950);
    // 199 finished is not yet one SLA failure.
    expect(run(served: 199).allowedFailures, 10);
  });

  test('uptime rounds down, so just under the SLA never reads as met', () {
    final s = run(served: 9949, failed: 51);
    expect(s.uptimeBp, 9949);
    expect(bpText(s.uptimeBp), '99.4');
    expect(bpText(9950), '99.5');
    expect(bpText(10000), '100.0');
  });

  test('the budget is spent one failure past the allowance', () {
    final s = run(served: 1990, failed: 20);
    expect(s.errorBudgetLeft, 0);
    expect(s.errorBudgetBp, 0);
    s.fail(FailureReason.noRoute);
    expect(s.errorBudgetLeft, -1);
    expect(s.errorBudgetBp, 0);
  });

  test('a stricter SLA allows fewer failures', () {
    final s = SimulationState(
      seed: 1,
      config: const SimulationConfig(errorGrace: 0, slaBp: 9970),
    )..score = 10000;
    expect(s.allowedFailures, 30);
  });

  test('config: slaBp, or the old slo key from Remote Config', () {
    expect(const SimulationConfig().slaBp, 9950);
    expect(SimulationConfig.fromJson({'slaBp': 9990}).slaBp, 9990);
    expect(SimulationConfig.fromJson({'slo': 0.97}).slaBp, 9700);
    expect(SimulationConfig.fromJson({'errorGrace': 25}).errorGrace, 25);
  });
}
