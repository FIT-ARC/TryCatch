import '../../state/connector_provider.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:serial/serial.dart';

import '../../state/telemetry_store.dart';
import '../../theme/app_colors.dart';
import './shared/time_series_chart.dart';
import './shared/vehicle_property_chart.dart';

/// Battery voltage over time, plus the 1-minute discharge average.
class BatteryChartTile extends ConsumerWidget {
  const BatteryChartTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vehicles = ref.watch(activeConnectorProvider).mission.vehicles;
    final batteries = vehicles.where(
      (v) => v.properties.contains(TelemetryField.battery),
    );
    final dischargeRate =
        batteries.length == 1 && batteries.first.id == vehicles.first.id
        ? _dischargeRateMvPerMin(ref.watch(telemetryStoreProvider))
        : null;

    return LayoutBuilder(
      builder: (context, constraints) {
        // The discharge average is a nice-to-have: short tiles keep the
        // chart on its own.
        final showRate = dischargeRate != null && constraints.maxHeight >= 170;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showRate)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  // Negative when the battery is draining.
                  '${dischargeRate >= 0 ? '+' : '−'}'
                  '${dischargeRate.abs().toStringAsFixed(0)} mV/min avg · last min',
                  style: AppText.mono.copyWith(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: AppColors.mutedForeground,
                  ),
                ),
              ),
            Expanded(
              child: VehiclePropertyChart(
                fields: const {TelemetryField.battery},
                unit: 'V',
                // Single line — no legend needed.
                showLegend: false,
                series: (_) => [
                  SeriesSpec(
                    label: 'Battery',
                    fields: const {TelemetryField.battery},
                    color: AppColors.seriesBattery,
                    value: (f) => f.batteryVoltage,
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// Average discharge rate over the last 60 s, in mV/min (positive when the
  /// voltage is rising). `null` with less than a usable window of data.
  double? _dischargeRateMvPerMin(TelemetryState state) {
    final history = state.history;
    TelemetryFrame? newest;
    TelemetryFrame? oldest;
    for (var i = 0; i < history.length; i++) {
      final frame = history.newest(i);
      if (!frame.sampled(TelemetryField.battery)) continue;
      newest ??= frame;
      if (frame.receivedAtMs < newest.receivedAtMs - 60000) break;
      oldest = frame;
    }
    if (newest == null || oldest == null || identical(oldest, newest)) {
      return null;
    }

    final minutes = (newest.receivedAtMs - oldest.receivedAtMs) / 60000.0;
    if (minutes <= 0) return null;
    return (newest.batteryVoltage - oldest.batteryVoltage) * 1000 / minutes;
  }
}
