// Regenerate: cd packages/network_content && dart run tool/goldens.dart
import 'dart:convert';
import 'dart:io';

import 'package:network_content/goldens.dart';
import 'package:network_content/level_data.dart';
import 'package:network_sim/bots.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/verify.dart';

void main() {
  final files =
      Directory('levels')
          .listSync()
          .whereType<File>()
          .where((f) => RegExp(r'region_\d+\.json$').hasMatch(f.path))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  var total = 0;
  for (final f in files) {
    final runs = <Map<String, Object?>>[];
    for (final j
        in (jsonDecode(f.readAsStringSync()) as Map)['levels'] as List) {
      final l = LevelData.fromJson((j as Map).cast<String, Object?>());
      final sim = playRun(
        startRun(
          seed: l.seed,
          config: l.runConfig,
          goal: l.goal,
          board: l.board,
        ),
        // A command after the end is a no-op live, and strict replay refuses it.
        each: (s) {
          if (!s.isOver) competent(s);
        },
      );
      final log = sim.commandLog.toList();
      final end = sim.state.tick;
      final live = goldenVerdict(l, sim.state);
      // The golden is what the server's replay yields; it must equal live.
      final replayed = goldenVerdict(
        l,
        replayGolden(l, [
          for (final c in log) PlayerCommand.fromJson(c.toJson())!,
        ], end),
      );
      if (jsonEncode(live) != jsonEncode(replayed)) {
        stderr.writeln('${l.id}: replay != live\n $live\n $replayed');
        exitCode = 1;
      }
      runs.add({
        'levelId': l.id,
        'seed': l.seed,
        'endTick': end,
        'log': [for (final c in log) c.toJson()],
        'verdict': replayed,
      });
    }
    final n = RegExp(r'region_(\d+)').firstMatch(f.path)![1];
    // Gzipped: logs are ~12 MB raw, ~1 MB compressed, and every rules bump
    // rewrites them in git history.
    File('goldens/region_$n.json.gz').writeAsBytesSync(
      gzip.encode(
        utf8.encode(jsonEncode({'rulesVersion': rulesVersion, 'runs': runs})),
      ),
    );
    total += runs.length;
  }
  stdout.writeln('$total runs, replay==live unless reported above');
}
