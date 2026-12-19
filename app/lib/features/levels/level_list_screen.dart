import 'package:material_ui/material_ui.dart';

import '../run/run_screen.dart';
import 'level_repository.dart';

class LevelListScreen extends StatelessWidget {
  const LevelListScreen({super.key, required this.set});

  final LevelSet set;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    int? chapter;
    for (final l in set.levels) {
      if (l.chapter != chapter) {
        chapter = l.chapter;
        rows.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text(
              'Chapter ${l.chapter}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        );
      }
      rows.add(
        ListTile(
          key: ValueKey(l.id),
          title: Text(l.id),
          subtitle: Text('Level ${l.number}'),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  RunScreen(level: l, contentVersion: set.contentVersion),
            ),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text('NETWORK, ${set.levels.length} levels')),
      body: ListView(children: rows),
    );
  }
}
