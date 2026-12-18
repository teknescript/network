import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:network_sim/daily.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/verify.dart';

/// The server's replay, as JavaScript. Built by `tool/build_sim_js.sh`
/// into `functions/lib/sim.js`; the Cloud Function loads it once and calls
/// `globalThis.verifyRun(json)` with
/// `{"seed", "mode", "date", "endTick", "log": [...]}` and gets the verdict
/// back as JSON, or `{"error": "..."}` when the log cannot rank.
@JS('globalThis')
external JSObject get _globalThis;

JSString _verify(JSString input) {
  try {
    final json = jsonDecode(input.toDart) as Map<String, Object?>;
    final mode = json['mode'] as String? ?? 'endless';
    final date = (json['date'] as num?)?.toInt();
    final log = [
      for (final c in (json['log'] as List?) ?? const [])
        PlayerCommand.fromJson((c as Map).cast<String, Object?>()) ??
            (throw const FormatException('unknown command')),
    ];
    if (json['overrides'] case final String overrides) {
      Daily.addOverrides(overrides);
    }
    final verdict = verifyRun(
      seed: (json['seed'] as num).toInt(),
      config: configFor(mode: mode, date: date),
      log: log,
      endTick: (json['endTick'] as num).toInt(),
      goal: goalFor(mode: mode, date: date),
    );
    return jsonEncode(verdict.toJson()).toJS;
  } on Object catch (e) {
    return jsonEncode({'error': '$e'}).toJS;
  }
}

void main() {
  _globalThis.setProperty('verifyRun'.toJS, _verify.toJS);
  _globalThis.setProperty('rulesVersion'.toJS, rulesVersion.toJS);
}
