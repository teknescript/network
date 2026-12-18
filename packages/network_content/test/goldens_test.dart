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
    for (final f in Directory('goldens').listSync().whereType<File>())
      jsonDecode(utf8.decode(gzip.decode(f.readAsBytesSync())))
          as Map<String, Object?>,
  ];
  final levels = {
    for (final f in Directory(
      'levels',
    ).listSync().whereType<File>().where((f) => f.path.contains('region_')))
      for (final l
          in (jsonDecode(f.readAsStringSync()) as Map)['levels'] as List)
        (l as Map)['id'] as String: LevelData.fromJson(
          l.cast<String, Object?>(),
        ),
  };

  test('goldens replay to their stored verdicts', () {
    expect(gs.length, 7);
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
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}
