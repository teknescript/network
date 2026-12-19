import 'dart:convert';
import 'dart:io';

import 'package:network_content/goldens.dart';
import 'package:network_content/level_data.dart';
import 'package:network_sim/bots.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/vec2.dart';
import 'package:network_sim/verify.dart';
import 'package:test/test.dart';

/// A rules change either keeps every verdict or raises rulesVersion.
void main() {
  final gs = [
    for (final f
        in Directory('goldens').listSync().whereType<File>().toList()
          ..sort((a, b) => a.path.compareTo(b.path)))
      jsonDecode(utf8.decode(gzip.decode(f.readAsBytesSync())))
          as Map<String, Object?>,
  ];
  final levels = {
    for (final f in Directory('levels').listSync().whereType<File>().where(
      (f) => RegExp(r'region_\d+\.json$').hasMatch(f.path),
    ))
      for (final l
          in (jsonDecode(f.readAsStringSync()) as Map)['levels'] as List)
        (l as Map)['id'] as String: LevelData.fromJson(
          l.cast<String, Object?>(),
        ),
  };

  test('goldens replay to their stored verdicts', () {
    expect(gs.length, 5);
    for (final g in gs) {
      expect(
        g['rulesVersion'],
        rulesVersion,
        reason:
            'rulesVersion changed: regenerate goldens with '
            'dart run tool/goldens.dart',
      );
    }
    final runs = [
      for (final g in gs) ...(g['runs'] as List).cast<Map<String, Object?>>(),
    ];
    final manifest = [
      for (final r
          in (jsonDecode(File('levels/manifest.json').readAsStringSync())
                  as Map)['regions']
              as List)
        ...((r as Map)['levels'] as List).cast<String>(),
    ];
    expect(runs.map((r) => r['levelId']), manifest);
    expect(runs.length, levels.length);
    for (final r in runs) {
      final l = levels[r['levelId']]!;
      final log = [
        for (final c in r['log'] as List)
          PlayerCommand.fromJson((c as Map).cast<String, Object?>())!,
      ];
      final SimulationState s;
      try {
        s = replayGolden(l, log, r['endTick'] as int);
      } on Object catch (e) {
        fail('${r['levelId']}: replay threw $e');
      }
      expect(goldenVerdict(l, s), r['verdict'], reason: '${r['levelId']}');
      // CI's "the bot wins every launch level".
      final v = r['verdict'] as Map;
      expect(v['status'], 'won', reason: '${r['levelId']}');
      expect(
        v['stars'] as int,
        greaterThanOrEqualTo(2),
        reason: '${r['levelId']}',
      );
    }
  }, timeout: const Timeout(Duration(minutes: 10)));

  group('verifyLevelRun', () {
    final runs = [
      for (final g in gs) ...(g['runs'] as List).cast<Map<String, Object?>>(),
    ];
    List<PlayerCommand> logOf(Map<String, Object?> r) => [
      for (final c in r['log'] as List)
        PlayerCommand.fromJson((c as Map).cast<String, Object?>())!,
    ];
    final r0 = runs.first;
    final l0 = levels[r0['levelId']]!;
    final log0 = logOf(r0);
    final end0 = r0['endTick'] as int;
    Matcher refused() => throwsA(isA<FormatException>());

    test('all goldens pass with identical verdicts', () {
      for (final r in runs) {
        final l = levels[r['levelId']]!;
        expect(
          goldenVerdict(l, verifyLevelRun(l, logOf(r), r['endTick'] as int)),
          r['verdict'],
          reason: '${r['levelId']}',
        );
      }
    }, timeout: const Timeout(Duration(minutes: 10)));

    test('an extra free box is refused', () {
      final log = [
        ...log0,
        PlaceNode(
          end0,
          id: 'x',
          type: NodeType.values.first,
          at: const Vec2(0, 0),
          free: true,
        ),
      ];
      expect(() => verifyLevelRun(l0, log, end0), refused());
    });

    test('a changed board is refused', () {
      final log = [...log0]..removeAt(0);
      expect(() => verifyLevelRun(l0, log, end0), refused());
      final json = log0.first.toJson();
      json['id'] = 'tampered';
      final swapped = [PlayerCommand.fromJson(json)!, ...log0.skip(1)];
      expect(() => verifyLevelRun(l0, swapped, end0), refused());
    });

    test('commands out of tick order are refused', () {
      final log = [...log0];
      expect(log.last.tick, greaterThan(0));
      log.add(const EndRun(0));
      expect(() => verifyLevelRun(l0, log, end0), refused());
    });

    test('endTick beyond maxTicks or below zero is refused', () {
      expect(() => verifyLevelRun(l0, log0, 30001), refused());
      expect(() => verifyLevelRun(l0, log0, -1), refused());
      expect(() => verifyLevelRun(l0, log0, 100, maxTicks: 99), refused());
    });

    test('a short endTick leaves the run running', () {
      final s = verifyLevelRun(l0, log0.take(l0.board.length).toList(), 5);
      expect(goldenVerdict(l0, s)['status'], 'running');
    });

    test('a board-only run loses, and the tick stays at the fail tick', () {
      var lost = 0;
      for (final l in levels.values) {
        // The player's edits dropped: the board, then only "run wave".
        final sim = startRun(
          seed: l.seed,
          config: l.runConfig,
          goal: l.goal,
          board: l.board,
        );
        for (var i = 0; i < 1500 && !sim.isOver; i++) {
          if (sim.state.planning || sim.state.inLull) {
            sim.submit(RunWave(sim.state.tick));
          } else {
            sim.stepExact(30);
          }
        }
        // A few levels win or idle on a bare board; the rest must lose.
        if (sim.state.status != GameStatus.gameOver) continue;
        lost++;
        final failTick = sim.state.tick;
        final log = sim.commandLog.toList();
        final at = goldenVerdict(
          l,
          verifyLevelRun(l, log, failTick, maxTicks: 1 << 30),
        );
        final later = goldenVerdict(
          l,
          verifyLevelRun(l, log, failTick + 2000, maxTicks: 1 << 30),
        );
        expect(later, at, reason: '${l.id}: tick froze at game over');
        expect(at['tick'], failTick);
        expect(at['status'], 'gameOver');
      }
      expect(lost, greaterThan(90));
    }, timeout: const Timeout(Duration(minutes: 5)));
  });
}
