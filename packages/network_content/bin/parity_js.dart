import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:network_content/goldens.dart';
import 'package:network_content/level_data.dart';
import 'package:network_sim/player_command.dart';

/// Replay-parity entry: `globalThis.replayGolden(levelJson, logJson, endTick)`
/// runs the same path as the Dart golden test and returns the verdict as JSON.
/// Built by `tool/build_parity_js.sh`, driven by `tool/parity.mjs`.
@JS('globalThis')
external JSObject get _globalThis;

JSString _replay(JSString level, JSString log, JSNumber endTick) {
  final l = LevelData.fromJson(
    (jsonDecode(level.toDart) as Map).cast<String, Object?>(),
  );
  final cmds = [
    for (final c in jsonDecode(log.toDart) as List)
      PlayerCommand.fromJson((c as Map).cast<String, Object?>())!,
  ];
  return jsonEncode(goldenVerdict(l, replayGolden(l, cmds, endTick.toDartInt)))
      .toJS;
}

void main() => _globalThis.setProperty('replayGolden'.toJS, _replay.toJS);
