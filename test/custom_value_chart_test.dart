import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';
import 'package:trycatch/state/replay_controller.dart';
import 'package:trycatch/ui/tiles/shared/time_series_chart.dart';

class _Replay extends ReplayController {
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
