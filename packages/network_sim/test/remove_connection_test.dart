import 'package:test/test.dart';
import 'package:network_sim/entities.dart';
import 'package:network_sim/player_command.dart';

import 'board.dart';

void main() {
  test('removing a link disconnects both ends and survives a save', () {
    final s = board([('g', NodeType.gateway), ('a', NodeType.service)]);
    const command = RemoveConnection(5, id: 'c0');
    final restored = PlayerCommand.fromJson(command.toJson())!;
    restored.applyTo(s);

    expect(restored, isA<RemoveConnection>());
    expect(restored.tick, 5);
    expect(s.connections, isEmpty);
    expect(s.areConnected('g', 'a'), isFalse);
    expect(s.nodes['g']!.connectionIds, isEmpty);
    expect(s.findPath('g', 'a'), isNull);
  });

  test('node ids are short, per type, and never collide', () {
    final s = board([('api-1', NodeType.service), ('gw-1', NodeType.gateway)]);
    expect(s.nextNodeId(NodeType.service), 'api-2');
    expect(s.nextNodeId(NodeType.gateway), 'gw-2');
    expect(s.nextNodeId(NodeType.database), 'db-1');
    expect(s.nextNodeId(NodeType.loadBalancer), 'lb-1');
  });

  test(
    'only links that can carry a request, the way it flows, are allowed',
    () {
      const g = NodeType.gateway, s = NodeType.service;
      const d = NodeType.database, lb = NodeType.loadBalancer;
      for (final (a, b) in [(g, s), (g, lb), (s, d), (s, s), (lb, s)]) {
        expect(canLink(a, b), isTrue, reason: '$a-$b');
      }
      for (final (a, b) in [(g, g), (g, d), (lb, d), (s, g), (d, s)]) {
        expect(canLink(a, b), isFalse, reason: '$a-$b');
        expect(whyNoLink(a, b), isNotEmpty);
      }
    },
  );
}
