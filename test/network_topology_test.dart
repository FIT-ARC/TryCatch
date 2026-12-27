import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';
import 'package:trycatch/core/mission_health.dart';
import 'package:trycatch/foundation/time/time_series.dart';
import 'package:trycatch/ui/screens/monitor_screen.dart';

void main() {
  test('bounded activity tracks the same visible colors as live health', () {
    const mission = Mission(vehicles: []);
    const edge = (from: 'rocket', to: Mission.receiverId);
    final packets = ListTimeSeries<MissionPacket>(
      (packet) => packet.receivedAtMs,
      const [
        MissionPacket(
          receivedAtMs: 1000,
          data: {'rocket': VehicleUpdate(baroAltitude: 10)},
          trace: [(from: 'rocket', to: Mission.receiverId, rssiDbm: -80)],
        ),
        MissionPacket(
          receivedAtMs: 4000,
          data: {'rocket': VehicleUpdate(baroAltitude: 12)},
          trace: [(from: 'rocket', to: Mission.receiverId, rssiDbm: -75)],
        ),
      ],
    );
    for (final clock in [0, 1000, 3000, 3001, 4500, 15000]) {
      final live = MissionHealth(packets, mission, clock);
      final bounded = MissionHealth(
        packets,
        mission,
        clock,
        activityOnly: true,
      );
      expect(bounded.edges[edge]?.packets ?? 0, live.edges[edge]?.packets ?? 0);
      int age(MissionHealth health) =>
          (clock - (health.nodeActivity['rocket'] ?? clock - 2000)).clamp(
            0,
            2000,
          );
      expect(age(bounded), age(live));
    }
  });

  testWidgets('dense topology keeps every link chart in its own rectangle', (
    tester,
  ) async {
    const mission = Mission(
      vehicles: [
        Vehicle(
          node: (id: 'rocket', name: 'Rocket', icon: 'rocket', sources: {}),
        ),
        Vehicle(
          node: (
            id: 'satellite',
            name: 'Satellite',
            icon: 'satellite',
            sources: {},
          ),
        ),
      ],
      relays: [
        (
          id: 'ridge',
          name: 'Ridge Relay',
          icon: 'antenna',
          sources: {'rocket', 'satellite'},
        ),
        (
          id: 'valley',
          name: 'Valley Relay',
          icon: 'antenna',
          sources: {'rocket', 'satellite'},
        ),
      ],
    );
    const edges = [
      (from: 'satellite', to: 'rocket'),
      (from: 'rocket', to: Mission.receiverId),
      (from: 'rocket', to: 'ridge'),
      (from: 'satellite', to: 'valley'),
      (from: 'ridge', to: Mission.receiverId),
      (from: 'valley', to: Mission.receiverId),
    ];
    for (final width in [700.0, 430.0]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: width,
              height: 520,
              child: NetworkTopology(
                mission: mission,
                health: MissionHealth(
                  ListTimeSeries<MissionPacket>(
                    (packet) => packet.receivedAtMs,
                    const [],
                  ),
                  mission,
                  0,
                ),
                nowMs: 0,
                edgeCharts: {
                  for (final (index, edge) in edges.indexed)
                    edge: SizedBox.expand(key: ValueKey(index)),
                },
              ),
            ),
          ),
        ),
      );
      final rects = [
        for (var i = 0; i < edges.length; i++)
          tester.getRect(find.byKey(ValueKey(i))),
      ];
      final names = {
        for (final node in mission.nodes) node.id: node.name,
        Mission.receiverId: 'Ground Station',
      };
      for (final (index, rect) in rects.indexed) {
        final edge = edges[index];
        final source = tester.getCenter(find.text(names[edge.from]!));
        final destination = tester.getCenter(find.text(names[edge.to]!));
        expect(rect.left, greaterThan(source.dx));
        expect(rect.right, lessThan(destination.dx));
        expect(rect.width, greaterThan(0));
        expect(rect.height, greaterThan(0));
        expect(rects.take(index).any(rect.overlaps), isFalse);
      }
      expect(tester.takeException(), isNull);
    }
  });
}
