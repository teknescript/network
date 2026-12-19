import 'dart:convert';

import 'package:flutter/scheduler.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:network_content/level_data.dart';
import 'package:network_sim/entities.dart';

import 'board_painter.dart';
import 'run_cubit.dart';

class RunScreen extends StatelessWidget {
  const RunScreen({
    super.key,
    required this.level,
    required this.contentVersion,
  });

  final LevelData level;
  final int contentVersion;

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => RunCubit(level, contentVersion),
    child: _RunView(level),
  );
}

class _RunView extends StatefulWidget {
  const _RunView(this.level);

  final LevelData level;

  @override
  State<_RunView> createState() => _RunViewState();
}

class _RunViewState extends State<_RunView>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  NodeType? _pick;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((elapsed) {
      context.read<RunCubit>().tick((elapsed - _last).inMicroseconds / 1e6);
      _last = elapsed;
    })..start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _tap(Offset at, RunState s, Size size) {
    final cubit = context.read<RunCubit>();
    final v = BoardView(size, widget.level.runConfig, s.frame);
    final id = v.nodeAt(at, s.frame);
    if (id != null) {
      cubit.tapNode(id);
    } else if (_pick != null) {
      cubit.place(_pick!, v.toBoard(at));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<RunCubit>();
    final config = widget.level.runConfig;
    return BlocConsumer<RunCubit, RunState>(
      listenWhen: (a, b) => a.result == null && b.result != null,
      listener: (context, s) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => _EndSheet(s.result!),
      ),
      builder: (context, s) {
        final f = s.frame;
        return Scaffold(
          appBar: AppBar(title: Text(widget.level.id)),
          body: Row(
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) => GestureDetector(
                    onTapUp: (d) => _tap(d.localPosition, s, box.biggest),
                    onLongPressStart: (d) {
                      final id = BoardView(
                        box.biggest,
                        config,
                        f,
                      ).nodeAt(d.localPosition, f);
                      if (id != null) cubit.remove(id);
                    },
                    child: CustomPaint(
                      size: box.biggest,
                      painter: BoardPainter(f, config),
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 220,
                child: ListView(
                  padding: const EdgeInsets.all(8),
                  children: [
                    Text(
                      'Wave ${f.wave}  served ${f.score}  failed ${f.failed}\n'
                      'ring ${(f.errorBudgetBp / 100).toStringAsFixed(0)}%  credits ${f.credits}\n'
                      '${s.planning
                          ? 'Plan'
                          : s.inLull
                          ? 'Between waves'
                          : f.status.name}',
                    ),
                    Wrap(
                      spacing: 4,
                      children: [
                        for (final t in config.shopTypes)
                          ChoiceChip(
                            label: Text(t.name),
                            selected: _pick == t,
                            onSelected: (on) =>
                                setState(() => _pick = on ? t : null),
                          ),
                      ],
                    ),
                    FilledButton(
                      onPressed: cubit.runWave,
                      child: const Text('Run wave'),
                    ),
                    OutlinedButton(
                      onPressed: cubit.end,
                      child: const Text('End'),
                    ),
                    OutlinedButton(
                      onPressed: cubit.botPlays,
                      child: const Text('Bot plays'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _EndSheet extends StatefulWidget {
  const _EndSheet(this.result);

  final RunResult result;

  @override
  State<_EndSheet> createState() => _EndSheetState();
}

class _EndSheetState extends State<_EndSheet> {
  bool _show = false;

  @override
  Widget build(BuildContext context) {
    final v = widget.result.verdict;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${v['status']}, ${v['stars']} stars, tick ${v['tick']}'),
            TextButton(
              onPressed: () => setState(() => _show = !_show),
              child: const Text('Show claim JSON'),
            ),
            if (_show) SelectableText(jsonEncode(widget.result.claim)),
          ],
        ),
      ),
    );
  }
}
