// Bakes the launch levels from the pool.
//   dart run tool/retune.dart draft   prints the draft manifest (pick rule)
//   dart run tool/retune.dart         reads levels/manifest.json, sets targets,
//                                     gates each level with the bots (swapping
//                                     or lowering on a fail), writes
//                                     levels/region_1..5.json, manifest.json
//                                     and the renumbered titles in strings.json
// Run from packages/network_content. Rerun on every rules bump.
import 'dart:convert';
import 'dart:io';

import 'package:network_content/level_data.dart';
import 'package:network_sim/bots.dart';
import 'package:network_sim/game_simulation.dart';
import 'package:network_sim/objectives.dart';
import 'package:network_sim/player_command.dart';
import 'package:network_sim/simulation_state.dart';
import 'package:network_sim/templates.dart';

const names = [
  'Startup Garage',
  'E-commerce',
  'Streaming',
  'Fintech',
  'Game Launch',
];
const ranges = [
  (9000, 9300),
  (9300, 9600),
  (9500, 9700),
  (9700, 9900),
  (9600, 9900),
];
const r1Order = [
  'r1-01', 'r1-02', 'r1-03', 'r1-12', 'r1-04', 'r1-13', 'r1-05', 'r1-14',
  'r1-06', 'r1-15', //
  'r1-07', 'r1-16', 'r1-08', 'r1-17', 'r1-09', 'r1-18', 'r1-10', 'r1-19',
  'r1-20', 'r1-11',
];
const enc = JsonEncoder.withIndent('  ');

final pool = <String, LevelData>{}; // old id -> level, old order kept
final poolByRegion = <int, List<LevelData>>{};

Object? readJson(String p) => jsonDecode(File(p).readAsStringSync());

int levelIn(LevelData l) => int.parse(l.id.split('-')[1]); // 1-based in chapter

String template(LevelData l) {
  final ids = ChapterPlan.plan[l.chapter]!;
  return ids[(levelIn(l) - 1) % ids.length];
}

/// 4 per chapter: first, two spread, last; the spread two move up to a
/// template not yet picked.
List<String> pick(List<LevelData> ch) {
  final n = ch.length;
  final picked = <int>{1, n};
  final seen = {template(ch[0]), template(ch[n - 1])};
  final all = {for (final l in ch) template(l)};
  for (final base in [1 + (n - 1) ~/ 3, 1 + 2 * (n - 1) ~/ 3]) {
    var i = base;
    while (i < n &&
        (picked.contains(i) || seen.contains(template(ch[i - 1])))) {
      i++;
    }
    // ponytail: no unpicked template left in reach, so keep the plain index.
    if (i >= n || seen.length == all.length) i = base;
    while (picked.contains(i)) {
      i++;
    }
    picked.add(i);
    seen.add(template(ch[i - 1]));
  }
  return [for (final i in (picked.toList()..sort())) ch[i - 1].id];
}

List<List<String>> draft() {
  final out = [r1Order];
  for (var r = 2; r <= 5; r++) {
    final byCh = <int, List<LevelData>>{};
    for (final l in poolByRegion[r]!) {
      (byCh[l.chapter] ??= []).add(l);
    }
    out.add([for (final ch in byCh.values) ...pick(ch)]);
  }
  return out;
}

typedef Stats = ({bool ok, int comp, int hum, String idle, String why});

SimulationState play(LevelData l, void Function(GameSimulation) bot) => playRun(
  startRun(seed: l.seed, config: l.runConfig, goal: l.goal, board: l.board),
  each: (s) {
    if (!s.isOver) bot(s);
  },
).state;

bool hasWaves(Objective o) =>
    o is SurviveWaves || (o is AllOf && o.all.any(hasWaves));

final _cache = <String, Stats>{};

Stats gate(LevelData l) =>
    _cache.putIfAbsent('${l.id}@${l.targetBp}', () => _gate(l));

Stats _gate(LevelData l) {
  final c = play(l, competent);
  final h = play(l, human);
  var idle = 'skip';
  if (hasWaves(l.goal)) {
    final i = play(l, (s) {
      if (s.state.inLull) s.submit(RunWave(s.state.tick));
    });
    idle = i.status == GameStatus.won ? 'WON' : 'lost';
  }
  final why = [
    if (c.status != GameStatus.won || c.errorBudgetBp <= 4000) 'competent',
    if (h.status != GameStatus.won) 'human',
    if (idle == 'WON') 'idle',
  ].join('+');
  return (
    ok: why.isEmpty,
    comp: c.errorBudgetBp,
    hum: h.status == GameStatus.won ? h.errorBudgetBp : -1,
    idle: idle,
    why: why,
  );
}

LevelData bake(LevelData l, int chapter, int number, int bp) => LevelData(
  id: l.id,
  chapter: chapter,
  number: number,
  seed: l.seed,
  config: l.config,
  board: l.board,
  goal: l.goal,
  bonus: l.bonus,
  lesson: l.lesson,
  targetBp: bp,
);

void main(List<String> args) {
  for (var r = 1; r <= 7; r++) {
    final ls = [
      for (final j
          in (readJson('levels/pool/region_$r.json') as Map)['levels'] as List)
        LevelData.fromJson((j as Map).cast<String, Object?>()),
    ];
    poolByRegion[r] = ls;
    for (final l in ls) {
      pool[l.id] = l;
    }
  }
  if (args.contains('draft')) {
    stdout.writeln(enc.convert(_manifest(draft())));
    return;
  }
  final regions = [
    for (final r
        in (readJson('levels/manifest.json') as Map)['regions'] as List)
      ((r as Map)['levels'] as List).cast<String>(),
  ];
  final draftIds = [for (final r in regions) ...r];
  final out = <List<LevelData>>[];
  final table = StringBuffer('id       target  comp  human  idle\n');
  final notes = <String>[];
  var pos = 0;
  final order = [for (final id in pool.keys) id];
  for (var r = 0; r < 5; r++) {
    final (lo, hi) = ranges[r];
    var ids = [...regions[r]];
    final n = ids.length;
    final start = pos;
    late List<LevelData> baked;
    late StringBuffer rows;
    final rnotes = <String>[];
    // A swap can leave the region out of old order; sort and gate again
    // (targets follow position) until it holds.
    for (var attempt = 0; attempt < 6; attempt++) {
      pos = start;
      baked = [];
      rows = StringBuffer();
      for (var i = 0; i < n; i++, pos++) {
        final target = lo + ((hi - lo) * i ~/ (n - 1)) ~/ 50 * 50;
        final chapter = 1 + pos ~/ 10;
        var l = pool[ids[i]]!;
        var bp = target;
        var s = gate(bake(l, chapter, pos + 1, bp));
        if (!s.ok && l.lesson != null) {
          final first = s.why;
          while (!s.ok && bp > lo) {
            bp -= 50;
            s = gate(bake(l, chapter, pos + 1, bp));
          }
          if (!s.ok) {
            stderr.writeln('STOP ${l.id}: lesson fails at $lo (${s.why})');
            exit(1);
          }
          rnotes.add(
            '${l.id}@${pos + 1}: lesson target $target -> $bp ($first failed)',
          );
        } else if (!s.ok) {
          final why = s.why;
          // Sibling swap: same old chapter, same template first, nearest.
          final sibs = poolByRegion[r + 1]!
              .where((x) => x.chapter == l.chapter && !ids.contains(x.id))
              .toList();
          int dist(LevelData x) => (levelIn(x) - levelIn(l)).abs();
          sibs.sort((a, b) {
            final ta = template(a) == template(l) ? 0 : 1;
            final tb = template(b) == template(l) ? 0 : 1;
            return ta != tb ? ta - tb : dist(a) - dist(b);
          });
          LevelData? hit;
          for (final c in sibs) {
            if (c.lesson != null) continue;
            final cs = gate(bake(c, chapter, pos + 1, bp));
            if (cs.ok) {
              hit = c;
              s = cs;
              break;
            }
          }
          if (hit == null) {
            stderr.writeln('STOP ${l.id}: fails ($why), no sibling passes');
            exit(1);
          }
          rnotes.add('${l.id}@${pos + 1}: swapped for ${hit.id} ($why failed)');
          ids[i] = hit.id;
          l = hit;
        }
        baked.add(bake(l, chapter, pos + 1, bp));
        rows.writeln(
          '${l.id.padRight(8)} $bp  ${s.comp.toString().padLeft(5)} '
          '${s.hum.toString().padLeft(5)}  ${s.idle}',
        );
      }
      final sorted = r == 0
          ? ids
          : ([...ids]..sort((a, b) => order.indexOf(a) - order.indexOf(b)));
      if (sorted.join() == ids.join()) break;
      ids = sorted;
    }
    table.write(rows);
    notes.addAll(rnotes);
    out.add(baked);
  }
  for (var r = 0; r < 5; r++) {
    File('levels/region_${r + 1}.json').writeAsStringSync(
      '${enc.convert({
        'region': r + 1,
        'levels': [for (final l in out[r]) l.toJson()],
      })}\n',
    );
  }
  final finalIds = [
    for (final r in out) [for (final l in r) l.id],
  ];
  File('levels/manifest.json')
      .writeAsStringSync('${enc.convert(_manifest(finalIds))}\n');
  _renumberTitles([for (final r in finalIds) ...r]);
  stdout.write(table);
  stdout.writeln(
    notes.isEmpty ? 'no swaps, no lowered targets' : notes.join('\n'),
  );
  stdout.writeln(
    'vs draft: ${finalIds.expand((x) => x).where((x) => !draftIds.contains(x)).length} changed',
  );
}

Map<String, Object?> _manifest(List<List<String>> ids) => {
  // Kept from the manifest on disk; bump it by hand when levels change.
  'contentVersion':
      (readJson('levels/manifest.json') as Map)['contentVersion'] ?? 1,
  'regions': [
    for (var r = 0; r < 5; r++)
      {'region': r + 1, 'name': names[r], 'levels': ids[r]},
  ],
};

/// "Architect 1, 2, 4, 6" becomes "Architect 1..4" in launch order, per title
/// family. Titles without a trailing number stay.
void _renumberTitles(List<String> ids) {
  final f = File('levels/strings.json');
  final s = (jsonDecode(f.readAsStringSync()) as Map).cast<String, Object?>();
  final count = <String, int>{};
  for (final id in ids) {
    final m = s[id] as Map;
    final t = RegExp(r'^(.*) (\d+)$').firstMatch(m['title'] as String);
    if (t == null) continue;
    final k = count[t[1]!] = (count[t[1]!] ?? 0) + 1;
    m['title'] = '${t[1]} $k';
  }
  f.writeAsStringSync('${enc.convert(s)}\n');
}
