// One-off (kept for the record): appends 9 generated levels r1-12..r1-20 to
// levels/pool/region_1.json and their words to levels/strings.json.
// Run: cd packages/network_content && dart run tool/grow_region_1.dart
import 'dart:convert';
import 'dart:io';

import 'package:network_content/level_data.dart';
import 'package:network_sim/difficulty.dart';
import 'package:network_sim/level_generator.dart';

void main() {
  const picks = [
    (1, 1),
    (1, 2),
    (1, 4),
    (2, 1),
    (2, 2),
    (2, 3),
    (2, 4),
    (2, 5),
    (2, 6),
  ];
  const enc = JsonEncoder.withIndent('  ');
  final f = File('levels/pool/region_1.json');
  final region = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
  final levels = (region['levels'] as List).cast<Object?>();
  final sf = File('levels/strings.json');
  final strings = jsonDecode(sf.readAsStringSync()) as Map<String, Object?>;
  var n = levels.length;
  for (var i = 0; i < picks.length; i++) {
    final g = LevelGenerator.generate(
      const DifficultyCurve(),
      picks[i].$1,
      picks[i].$2,
    );
    final id = 'r1-${n + 1 + i}';
    final l = LevelData(
      id: id,
      chapter: 1,
      number: n + 1 + i,
      seed: g.seed,
      config: g.config,
      board: g.board(),
      goal: g.goal,
      bonus: g.bonus,
      lesson: g.teaches,
    );
    levels.add(l.toJson());
    strings[id] = {
      'title': '${g.template.name} ${i + 1}',
      'brief': g.brief,
      'goalText': g.goalText,
      'bonusText': g.maxNodesBonus == null
          ? 'No crashes'
          : 'Use at most ${g.maxNodesBonus} boxes',
      'debrief': g.template.debrief,
    };
  }
  f.writeAsStringSync('${enc.convert(region)}\n');
  sf.writeAsStringSync('${enc.convert(strings)}\n');
}
