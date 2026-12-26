import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';
import 'package:trycatch/state/replay_controller.dart';
import 'package:trycatch/ui/tiles/shared/time_series_chart.dart';

class _Replay extends ReplayController {
  void load(ReplayState replay) => state = replay;

  void moveTo(int positionMs) => state = state.copyWith(positionMs: positionMs);

  @override
  ReplayState build() => const ReplayState(
    filePath: 'custom.bin',
    positionMs: 500,
    durationMs: 1000,
    packets: [
      MissionPacket(
        receivedAtMs: 1000,
        data: {
          'rocket': VehicleUpdate(custom: {'sensor': 7}),
        },
      ),
      MissionPacket(receivedAtMs: 1500),
      MissionPacket(
        receivedAtMs: 2000,
        data: {
          'rocket': VehicleUpdate(custom: {'sensor': 9}),
        },
      ),
    ],
  );
}

void main() {
  testWidgets('replay chart only reprocesses the bucket at the playhead', (
    tester,
  ) async {
    final replay = _Replay();
    final container = ProviderContainer(
      overrides: [replayProvider.overrideWith(() => replay)],
    );
    addTearDown(container.dispose);
    container.read(replayProvider);
    replay.load(
      ReplayState(
        filePath: 'dense.bin',
        durationMs: 10000,
        positionMs: 5000,
        packets: [
          for (var i = 0; i <= 10000; i++)
            MissionPacket(
              receivedAtMs: 1000 + i,
              data: {
                'rocket': VehicleUpdate(custom: {'sensor': i}),
              },
            ),
        ],
      ),
    );
    var reads = 0;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: TimeSeriesChart.custom(
              id: (vehicleId: 'rocket', propertyId: 'sensor'),
              config: TimeSeriesConfig(
                unit: 'V',
                series: [
                  ChartSeries(
                    label: 'Sensor',
                    color: const Color(0xFF336699),
                    value: (sample) {
                      reads++;
                      return sample.value.toDouble();
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    reads = 0;
    replay.moveTo(5010);
    await tester.pump();
    expect(reads, lessThan(3000));
    final data = tester.widget<LineChart>(find.byType(LineChart)).data;
    expect(data.lineBarsData[0].spots.last, const FlSpot(5.01, 5010));
    expect(data.lineBarsData[1].spots.first, const FlSpot(5.01, 5010));
    expect(data.lineBarsData[1].spots[1], const FlSpot(5.011, 5011));
  });

  testWidgets(
    'custom replay chart shares the playhead and skips absent samples',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [replayProvider.overrideWith(_Replay.new)],
          child: MaterialApp(
            home: Scaffold(
              body: TimeSeriesChart.custom(
                id: (vehicleId: 'rocket', propertyId: 'sensor'),
                config: TimeSeriesConfig(
                  unit: 'V',
                  series: [
                    ChartSeries(
                      label: 'Sensor',
                      color: const Color(0xFF336699),
                      value: (sample) => sample.value.toDouble(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      final data = tester.widget<LineChart>(find.byType(LineChart)).data;
      expect(data.lineBarsData[0].spots, const [FlSpot(0, 7)]);
      expect(data.lineBarsData[1].spots, const [FlSpot(0, 7), FlSpot(1, 9)]);
      expect(data.extraLinesData.verticalLines.single.x, 0.5);
    },
  );
}
