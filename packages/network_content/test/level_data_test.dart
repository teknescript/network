import 'dart:convert';

import 'package:network_content/level_data.dart';
import 'package:network_sim/bots.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/objectives.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/vec2.dart';
import 'package:test/test.dart';

import 'samples.dart';

/// Through real JSON text, as a file would carry it.
LevelData viaJson(LevelData l) => LevelData.fromJson(
  jsonDecode(jsonEncode(l.toJson())) as Map<String, Object?>,
);

/// What a run ended as: the bot plays the level to its end.
(GameStatus, int, int, int) verdict(LevelData l) {
  final sim = playRun(
    startRun(seed: l.seed, config: l.runConfig, goal: l.goal, board: l.board),
    each: competent,
  );
  final s = sim.state;
  return (s.status, s.score, s.tick, l.starsFor(s));
}

void main() {
  group('objective codec', () {
    final all = <Objective>[
      const Served(20),
      const SurviveWaves(5),
      const NoCrashes(),
      const MaxNodes(4),
      const UnderBudget(),
      const UnderBudget(15),
      const P95Under(4.5),
      const SurvivedIncident(),
      const AllOf([
        Served(3),
        AllOf([P95Under(7), NoCrashes()]),
      ]),
    ];
    for (final o in all) {
      test('${o.runtimeType} round-trips', () {
        final json = objectiveToJson(o);
        expect(objectiveToJson(objectiveFromJsonStrict(json)), json);
        expect(objectiveFromJsonStrict(json).runtimeType, o.runtimeType);
      });
    }
    test('unknown kind, extra key or bad flag throws', () {
      for (final bad in <Object?>[
        {'bogus': 1},
        {'served': 1, 'extra': 2},
        {'noCrashes': false},
        {
          'all': [
            {'bogus': 1},
          ],
        },
        'served',
        <String, Object?>{},
      ]) {
        expect(() => objectiveFromJsonStrict(bad), throwsFormatException);
      }
    });
  });

  group('LevelData json', () {
    for (final l in samples) {
      test('${l.id} round-trips', () {
        final back = viaJson(l);
        expect(back.toJson(), l.toJson());
        expect(back.lesson, l.lesson);
        expect(back.targetBp, l.targetBp);
        expect(back.board.length, l.board.length);
      });
    }
    test('unknown key throws', () {
      final j = tooBusy.toJson()..['title'] = 'x';
      expect(() => LevelData.fromJson(j), throwsFormatException);
    });
    test('unknown rule key in config throws', () {
      final j = tooBusy.toJson()..['config'] = {'nope': 1};
      expect(() => LevelData.fromJson(j), throwsFormatException);
    });
    test('unknown command type throws', () {
      final j = tooBusy.toJson()
        ..['board'] = [
          {'type': 'nope'},
        ];
      expect(() => LevelData.fromJson(j), throwsFormatException);
    });
  });

  test(
    'bot gets the same verdict on the original and the round-tripped level',
    () {
      for (final l in samples) {
        expect(verdict(viaJson(l)), verdict(l), reason: l.id);
      }
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  group('validate', () {
    test('samples are clean', () {
      for (final l in samples) {
        expect(validate(l), isEmpty, reason: l.id);
      }
    });
    test('names each problem', () {
      final bad = LevelData(
        id: '',
        chapter: 0,
        number: 0,
        config: tooBusy.config,
        board: [
          const RemoveNode(0, id: ''),
          const PlaceNode(0, id: 'a', type: NodeType.service, at: Vec2(0, 0)),
        ],
        goal: const NoCrashes(),
        bonus: const NoCrashes(),
        targetBp: 10000,
      );
      expect(validate(bad), hasLength(7));
    });
    test('targetBp bounds', () {
      expect(validate(_withTarget(0)), isNotEmpty);
      expect(validate(_withTarget(10000)), isNotEmpty);
      expect(validate(_withTarget(1)), isEmpty);
      expect(validate(_withTarget(9999)), isEmpty);
    });
  });

  group('hearts and stars', () {
    test('heartsFor is fifths of the budget, rounded up', () {
      expect(heartsFor(10000), 5);
      expect(heartsFor(8001), 5);
      expect(heartsFor(8000), 4);
      expect(heartsFor(1), 1);
      expect(heartsFor(0), 0);
      expect(heartsFor(-50), 0);
    });
    LevelData withBonus(Objective b) => LevelData(
      id: tooBusy.id,
      chapter: 1,
      number: 1,
      config: tooBusy.config,
      board: tooBusy.board,
      goal: tooBusy.goal,
      bonus: b,
      targetBp: 9500,
    );
    SimulationState won(LevelData l, int failed, {int easeBp = 10000}) {
      final s = SimulationState(
        seed: 1,
        config: l.runConfig.copyWith(easeBp: easeBp),
      );
      s.wave = 2;
      s.score = 400 - failed;
      s.fail(FailureReason.noRoute, failed);
      s.status = GameStatus.won;
      return s;
    }

    test('stars: ring at exactly 40% is one, over it two, bonus three', () {
      final l = withBonus(const Served(0));
      final never = withBonus(const Served(100000));
      expect(l.starsFor(won(l, 12)), 1);
      expect(never.starsFor(won(never, 11)), 2);
      expect(l.starsFor(won(l, 11)), 3);
    });
    test('easing no longer caps the third star', () {
      final l = withBonus(const Served(0));
      expect(l.starsFor(won(l, 11, easeBp: 8000)), 3);
    });
    test('runConfig: the target is the SLA, 90% when none is set', () {
      expect(withBonus(const Served(0)).runConfig.slaBp, 9500);
      expect(tooBusy.runConfig.slaBp, 9000);
    });
    test('starsFor: 0 unless won', () {
      expect(tooBusy.starsFor(SimulationState(seed: 1)), 0);
    });
    test('a bot win on the sample is worth at least one star', () {
      final (status, _, _, stars) = verdict(tooBusy);
      expect(status, GameStatus.won);
      expect(stars, greaterThanOrEqualTo(1));
    });
  });
}

LevelData _withTarget(int bp) => LevelData(
  id: tooBusy.id,
  chapter: 1,
  number: 1,
  config: tooBusy.config,
  board: tooBusy.board,
  goal: tooBusy.goal,
  bonus: tooBusy.bonus,
  targetBp: bp,
);
