import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:network_content/level_data.dart';

/// All launch levels in manifest order, and the content version they ship as.
class LevelSet {
  const LevelSet(this.contentVersion, this.levels);

  final int contentVersion;
  final List<LevelData> levels;
}

/// Loads the bundled launch levels. The files come from network_content's
/// own `flutter: assets:` list, so the app and the server read the same bytes.
class LevelRepository {
  LevelRepository({AssetBundle? bundle}) : _bundle = bundle ?? rootBundle;

  static const _dir = 'packages/network_content/levels';

  final AssetBundle _bundle;

  Future<Map<String, Object?>> _json(String name) async =>
      (jsonDecode(await _bundle.loadString('$_dir/$name')) as Map)
          .cast<String, Object?>();

  Future<LevelSet> load() async {
    final manifest = await _json('manifest.json');
    final regions = (manifest['regions']! as List).cast<Map<String, Object?>>();
    final byId = <String, LevelData>{};
    for (final r in regions) {
      final file = await _json('region_${r['region']}.json');
      for (final j in file['levels']! as List) {
        final l = LevelData.fromJson((j as Map).cast<String, Object?>());
        byId[l.id] = l;
      }
    }
    return LevelSet(manifest['contentVersion']! as int, [
      for (final r in regions)
        for (final id in r['levels']! as List) byId[id]!,
    ]);
  }
}
