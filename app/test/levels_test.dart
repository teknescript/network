import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:network/app/app.dart';
import 'package:network/features/levels/level_repository.dart';
import 'package:network/features/run/run_cubit.dart';
import 'package:network_content/goldens.dart';
import 'package:network_sim/player_command.dart';

class _Loaded extends LevelRepository {
  _Loaded(this.set);

  final LevelSet set;

  @override
  Future<LevelSet> load() async => set;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('all 100 levels load from the bundle in manifest order', () async {
    final set = await LevelRepository().load();
    final manifest = jsonDecode(
      await rootBundle.loadString(
        'packages/network_content/levels/manifest.json',
      ),
    ) as Map<String, Object?>;
    final ids = [
      for (final r in manifest['regions']! as List)
        for (final id in (r as Map)['levels'] as List) id,
    ];
    expect(set.levels, hasLength(100));
    expect([for (final l in set.levels) l.id], ids);
    expect(set.contentVersion, manifest['contentVersion']);
  });

  test(
    'bot run logs replay on the server path with the same verdict',
    () async {
      final set = await LevelRepository().load();
      for (final l in set.levels.take(3)) {
        final cubit = RunCubit(l, set.contentVersion)..botPlays();
        final r = cubit.state.result!;
        expect(r.verdict['status'], 'won', reason: l.id);
        final claim = r.claim;
        final log = [
          for (final c in claim['log']! as List)
            PlayerCommand.fromJson((c as Map).cast<String, Object?>())!,
        ];
        final replayed = verifyLevelRun(l, log, claim['endTick']! as int);
        expect(goldenVerdict(l, replayed), r.verdict, reason: l.id);
        await cubit.close();
      }
    },
  );

  testWidgets('list renders and the first level opens the run screen', (
    tester,
  ) async {
    // Bundle reads need real async; the widget tree gets the loaded set.
    final set = (await tester.runAsync(LevelRepository().load))!;
    await tester.pumpWidget(App(repository: _Loaded(set)));
    await tester.pumpAndSettle();
    expect(find.text('Chapter 1'), findsOneWidget);
    await tester.tap(find.text('r1-01'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Run wave'), findsOneWidget);
    expect(find.text('r1-01'), findsOneWidget);
  });
}
