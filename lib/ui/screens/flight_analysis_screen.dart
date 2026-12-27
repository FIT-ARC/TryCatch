import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';

import '../../core/mission_health.dart';
import '../../core/recorded_links.dart';
import '../../foundation/time/time_series.dart';
import '../../state/connector_provider.dart';
import '../../state/replay_controller.dart';
import '../../theme/app_colors.dart';
import '../components/app_card.dart';
import '../tiles/flight_3d_satellite_tile.dart';
import '../tiles/shared/time_series_chart.dart';
import 'monitor_screen.dart';
import 'router.dart';

final _recordedLinksProvider = Provider.autoDispose((ref) {
  return recordedLinks(
    ref.watch(activeConnectorProvider).mission,
    ref.watch(replayProvider.select((state) => state.packets)),
  );
});

final _topologyPacketsProvider = Provider.autoDispose((ref) {
  final packets = ref.watch(replayProvider.select((state) => state.packets));
  return ListTimeSeries<MissionPacket>(
    (packet) => packet.receivedAtMs,
    packets,
  );
});

class FlightAnalysisScreen extends ConsumerWidget {
  const FlightAnalysisScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(replayProvider.select((state) => state.isActive));
    if (!active) {
      return Center(
        child: TextButton(
          onPressed: () =>
              ref.read(appRouterProvider.notifier).go(AppScreen.flights),
          child: const Text('Back to recorded flights'),
        ),
      );
    }
    final mission = ref.watch(activeConnectorProvider).mission;
    final links = ref.watch(_recordedLinksProvider);
    final edgeCharts = {
      for (final entry in links.entries)
        entry.key: _LinkChart(samples: entry.value),
    };
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 3,
            child: AppCard(
              title: 'Network topology',
              fillChild: true,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Consumer(
                    builder: (context, ref, _) {
                      final packets = ref.watch(_topologyPacketsProvider);
                      final nowMs = ref.watch(
                        replayProvider.select(
                          (state) => state.timelineStartMs + state.positionMs,
                        ),
                      );
                      return NetworkTopology(
                        mission: mission,
                        health: MissionHealth(
                          packets,
                          mission,
                          nowMs,
                          activityOnly: true,
                        ),
                        nowMs: nowMs,
                        edgeCharts: edgeCharts,
                      );
                    },
                  ),
                  if (links.isEmpty)
                    const Align(
                      alignment: Alignment.bottomCenter,
                      child: Text('No link observations in this recording'),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 16),
          const Expanded(
            flex: 1,
            child: AppCard(
              title: 'Satellite flight view',
              padding: EdgeInsets.zero,
              fillChild: true,
              child: Flight3dSatelliteTile(),
            ),
          ),
        ],
      ),
    );
  }
}

class _LinkChart extends StatelessWidget {
  final ListTimeSeries<LinkSample> samples;

  const _LinkChart({required this.samples});

  @override
  Widget build(BuildContext context) {
    var rateMax = 1.0;
    double? signalMin;
    double? signalMax;
    for (final sample in samples) {
      rateMax = math.max(rateMax, sample.rate);
      if (sample.rssi case final signal?) {
        signalMin = math.min(signalMin ?? signal, signal);
        signalMax = math.max(signalMax ?? signal, signal);
      }
    }
    rateMax = rateMax.ceilToDouble();
    final hasSignal = signalMin != null;
    final low = ((signalMin ?? -120) / 10).floor() * 10.0;
    final high = math.max(low + 10, ((signalMax ?? -40) / 10).ceil() * 10.0);
    double rateAt(double value) => value * rateMax / 100;
    double signalAt(double value) => low + value * (high - low) / 100;
    final rateColor = AppColors.success;
    final signalColor = AppColors.info;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.card,
        border: Border.all(color: AppColors.border),
        borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'pkt/s',
                  style: AppText.microLabel.copyWith(color: rateColor),
                ),
                Text(
                  hasSignal ? 'dBm' : 'dBm · no data',
                  style: AppText.microLabel.copyWith(color: signalColor),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: RecordedTimeSeriesChart<LinkSample>(
                samples: samples,
                config: TimeSeriesConfig(
                  unit: '',
                  showLegend: false,
                  showEndTimeLabel: false,
                  yMin: 0,
                  yMax: 100,
                  leftAxisLabel: (value) =>
                      rateAt(value).toStringAsFixed(rateMax <= 5 ? 1 : 0),
                  rightAxisLabel: hasSignal
                      ? (value) => signalAt(value).round().toString()
                      : null,
                  seriesTooltipValue: (series, value) => series == 0
                      ? '${rateAt(value).toStringAsFixed(1)} pkt/s'
                      : '${signalAt(value).toStringAsFixed(1)} dBm',
                  series: [
                    ChartSeries<LinkSample>(
                      label: 'Rate',
                      color: rateColor,
                      value: (sample) => sample.rate * 100 / rateMax,
                    ),
                    if (hasSignal) _SignalSeries(low, high, signalColor),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SignalSeries extends ChartSeries<LinkSample> {
  _SignalSeries(double low, double high, Color color)
    : super(
        label: 'RSSI',
        color: color,
        value: (sample) => (sample.rssi! - low) * 100 / (high - low),
      );

  @override
  bool hasSample(LinkSample sample) => sample.rssi != null;
}
