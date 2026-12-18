import 'dart:convert';
import 'dart:io';

import 'package:network_content/goldens.dart';
import 'package:network_content/level_data.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_state.dart';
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
}
