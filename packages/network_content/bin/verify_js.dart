import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:network_content/goldens.dart';
import 'package:network_content/level_data.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/verify.dart';

/// Server entry: `globalThis.verifyLevel(levelJson, logJson, endTick)` refuses
/// a crafted log or replays it and returns the verdict as JSON. Anything
/// refused or malformed comes back as `{"error": "..."}`; it never throws.
/// `globalThis.rulesVersion` is the rules the build replays under.
/// Built by `tool/build_sim_js.sh`, driven by `tool/parity.mjs`.
@JS('globalThis')
external JSObject get _globalThis;

JSString _verify(JSString level, JSString log, JSNumber endTick) {
  try {
    final l = LevelData.fromJson(
      (jsonDecode(level.toDart) as Map).cast<String, Object?>(),
    );
    final cmds = [
      for (final c in jsonDecode(log.toDart) as List)
        PlayerCommand.fromJson((c as Map).cast<String, Object?>())!,
    ];
    final s = verifyLevelRun(l, cmds, endTick.toDartInt);
    return jsonEncode(goldenVerdict(l, s)).toJS;
  } on Object catch (e) {
    return jsonEncode({'error': e.toString()}).toJS;
  }
}

void main() {
  _globalThis.setProperty('verifyLevel'.toJS, _verify.toJS);
  _globalThis.setProperty('rulesVersion'.toJS, rulesVersion.toJS);
}
