import 'package:material_ui/material_ui.dart';

import '../features/levels/level_list_screen.dart';
import '../features/levels/level_repository.dart';

class App extends StatelessWidget {
  const App({super.key, required this.repository});

  final LevelRepository repository;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'NETWORK',
    theme: ThemeData.dark(),
    home: FutureBuilder<LevelSet>(
      future: repository.load(),
      builder: (context, snap) {
        final set = snap.data;
        if (set != null) return LevelListScreen(set: set);
        final error = snap.error;
        return Scaffold(
          body: Center(
            child: error == null
                ? const CircularProgressIndicator()
                : Text('Could not load levels: $error'),
          ),
        );
      },
    ),
  );
}
