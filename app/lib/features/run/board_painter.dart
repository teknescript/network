import 'package:material_ui/material_ui.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/simulation_config.dart';
import 'package:network_sim/simulation_frame.dart';
import 'package:network_sim/vec2.dart';

/// Maps board units to the canvas and back: the board rectangle, grown to
/// hold every box, scaled to fit and centred.
class BoardView {
  factory BoardView(Size size, SimulationConfig c, SimulationFrame f) {
    var board = Rect.fromLTRB(
      c.boardLeft,
      c.boardTop,
      c.boardRight,
      c.boardBottom,
    );
    for (final n in f.nodes) {
      board = board.expandToInclude(
        Rect.fromCircle(
          center: Offset(n.position.x, n.position.y),
          radius: c.tile,
        ),
      );
    }
    final scale = (size.width / board.width) < (size.height / board.height)
        ? size.width / board.width
        : size.height / board.height;
    final origin = Offset(
      (size.width - board.width * scale) / 2 - board.left * scale,
      (size.height - board.height * scale) / 2 - board.top * scale,
    );
    return BoardView._(scale, origin, c.tile);
  }

  BoardView._(this.scale, this._origin, this.tile);

  final double scale;
  final double tile;
  final Offset _origin;

  Offset toScreen(Vec2 p) => Offset(p.x * scale, p.y * scale) + _origin;
  Vec2 toBoard(Offset o) =>
      Vec2((o.dx - _origin.dx) / scale, (o.dy - _origin.dy) / scale);

  /// The box under [o], or null.
  String? nodeAt(Offset o, SimulationFrame f) {
    for (final n in f.nodes) {
      if ((toScreen(n.position) - o).distance <= tile * scale * 0.6) {
        return n.id;
      }
    }
    return null;
  }
}

class BoardPainter extends CustomPainter {
  BoardPainter(this.frame, this.config);

  final SimulationFrame frame;
  final SimulationConfig config;

  @override
  void paint(Canvas canvas, Size size) {
    final v = BoardView(size, config, frame);
    final line = Paint()
      ..strokeWidth = 2
      ..color = const Color(0xFF8899AA);
    for (final c in frame.connections) {
      line.color = c.dead ? const Color(0xFFCC4444) : const Color(0xFF8899AA);
      canvas.drawLine(v.toScreen(c.a), v.toScreen(c.b), line);
    }
    final half = v.tile * v.scale * 0.45;
    for (final n in frame.nodes) {
      final r = Rect.fromCenter(
        center: v.toScreen(n.position),
        width: half * 2,
        height: half * 2,
      );
      canvas.drawRect(
        r,
        Paint()
          ..color = n.status == NodeStatus.crashed
              ? const Color(0xFF662222)
              : const Color(0xFF223344),
      );
      canvas.drawRect(
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = n.selected ? 3 : 1
          ..color = n.selected
              ? const Color(0xFFFFCC00)
              : const Color(0xFFAABBCC),
      );
      final label = TextPainter(
        text: TextSpan(
          text: n.id,
          style: TextStyle(
            color: const Color(0xFFFFFFFF),
            fontSize: half * 0.5,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: half * 2);
      label.paint(canvas, r.center - Offset(label.width / 2, label.height / 2));
    }
    for (final p in frame.packets) {
      canvas.drawCircle(
        v.toScreen(p.position),
        3,
        Paint()
          ..color = p.junk
              ? const Color(0xFFFF4444)
              : p.isResponse
              ? const Color(0xFF44DD88)
              : const Color(0xFF55AAFF),
      );
    }
  }

  @override
  bool shouldRepaint(BoardPainter old) => old.frame != frame;
}
