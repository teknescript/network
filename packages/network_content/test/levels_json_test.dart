import 'dart:convert';
import 'dart:io';

import 'package:network_content/level_data.dart';
import 'package:test/test.dart';

/// The shipped level files (levels/region_N.json) are valid and canonical.
void main() {
  final files = Directory('levels')
      .listSync()
      .whereType<File>()
      .where((f) => RegExp(r'region_\d+\.json$').hasMatch(f.path))
      .toList();
  final raw = <Map<String, Object?>>[
    for (final f in files)
      for (final l
          in (jsonDecode(f.readAsStringSync()) as Map)['levels'] as List)
        (l as Map).cast<String, Object?>(),
  ];

  test('7 region files, 302 levels', () {
    expect(files.length, 7);
    expect(raw.length, 302);
  });
  test('ids unique', () {
    final ids = raw.map((l) => l['id']).toList();
    expect(ids.toSet().length, ids.length);
  });
  test('every level parses, validates and round-trips', () {
    for (final x in raw) {
      final l = LevelData.fromJson(x);
      expect(validate(l), isEmpty, reason: l.id);
      expect(l.toJson(), x, reason: l.id);
    }
  });
}
