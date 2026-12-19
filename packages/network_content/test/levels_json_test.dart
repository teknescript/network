import 'dart:convert';
import 'dart:io';

import 'package:network_content/level_data.dart';
import 'package:test/test.dart';

/// Launch levels: levels/manifest.json is the pick list, levels/region_1..5
/// bake it (new chapter, number, target). levels/pool/ keeps every old level.
void main() {
  Map<String, Object?> json(String path) =>
      (jsonDecode(File(path).readAsStringSync()) as Map)
          .cast<String, Object?>();
  List<Map<String, Object?>> levelsOf(String path) => [
    for (final l in json(path)['levels'] as List)
      (l as Map).cast<String, Object?>(),
  ];
  final manifest = [
    for (final r in json('levels/manifest.json')['regions'] as List)
      (r as Map).cast<String, Object?>(),
  ];
  final files = Directory('levels')
      .listSync()
      .whereType<File>()
      .where((f) => RegExp(r'region_\d+\.json$').hasMatch(f.path))
      .toList();
  const ranges = [
    (9000, 9300),
    (9300, 9600),
    (9500, 9700),
    (9700, 9900),
    (9600, 9900),
  ];
  final launch = [
    for (var r = 1; r <= 5; r++) ...levelsOf('levels/region_$r.json'),
  ];

  test('the manifest pins contentVersion 1', () {
    expect(json('levels/manifest.json')['contentVersion'], 1);
  });

  test('5 launch files, 100 levels, as the manifest says', () {
    expect(files.length, 5);
    expect(manifest.length, 5);
    final ids = [
      for (final r in manifest) ...(r['levels'] as List).cast<String>(),
    ];
    expect(ids.length, 100);
    expect(ids.toSet().length, 100);
    expect(launch.map((l) => l['id']), ids);
    for (var r = 1; r <= 5; r++) {
      expect(manifest[r - 1]['region'], r);
      expect(
        levelsOf('levels/region_$r.json').map((l) => l['id']),
        manifest[r - 1]['levels'],
      );
    }
  });
  test('chapter and number follow the position, target the region ramp', () {
    var pos = 0;
    for (var r = 0; r < 5; r++) {
      for (final x in levelsOf('levels/region_${r + 1}.json')) {
        expect(x['number'], pos + 1, reason: '${x['id']}');
        expect(x['chapter'], 1 + pos ~/ 10, reason: '${x['id']}');
        final bp = x['targetBp'] as int;
        expect(
          bp,
          inInclusiveRange(ranges[r].$1, ranges[r].$2),
          reason: '${x['id']}',
        );
        pos++;
      }
    }
  });
  test('every launch level parses, validates and round-trips', () {
    for (final x in launch) {
      final l = LevelData.fromJson(x);
      expect(validate(l), isEmpty, reason: l.id);
      expect(l.toJson(), x, reason: l.id);
    }
  });
  test('pool: 7 files, 311 levels, ids unique, all valid', () {
    final pool = Directory('levels/pool').listSync().whereType<File>().toList();
    expect(pool.length, 7);
    final raw = [for (final f in pool) ...levelsOf(f.path)];
    expect(raw.length, 311);
    expect(raw.map((l) => l['id']).toSet().length, 311);
    for (final x in raw) {
      final l = LevelData.fromJson(x);
      expect(validate(l), isEmpty, reason: l.id);
      expect(l.toJson(), x, reason: l.id);
    }
  });
  test('every launch level has its words', () {
    final s = json('levels/strings.json');
    for (final x in launch) {
      expect(s[x['id']], isA<Map>(), reason: '${x['id']}');
    }
  });
}
