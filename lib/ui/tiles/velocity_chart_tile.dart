import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';

import '../../theme/app_colors.dart';
import './shared/time_series_chart.dart';
import './shared/vehicle_property_chart.dart';

/// Vertical (dashed), horizontal and total speed over time (m/s).
/// Series render per connector capabilities: total only when both
/// components are populated, otherwise just the available component(s).
class VelocityChartTile extends StatelessWidget {
  const VelocityChartTile({super.key});

  @override
  Widget build(BuildContext context) {
    return VehiclePropertyChart(
      fields: const {
        TelemetryField.velocityHorizontal,
        TelemetryField.velocityVertical,
      },
      unit: 'm/s',
      series: (vehicle) {
        final hasHorizontal = vehicle.properties.contains(
          TelemetryField.velocityHorizontal,
        );
        final hasVertical = vehicle.properties.contains(
          TelemetryField.velocityVertical,
        );
        return [
          if (hasHorizontal)
            SeriesSpec(
              label: 'Horizontal',
              fields: const {TelemetryField.velocityHorizontal},
              color: AppColors.seriesVelocity,
              value: (f) => f.speedHorizontal,
            ),
          if (hasVertical)
            SeriesSpec(
              label: 'Vertical',
              fields: const {TelemetryField.velocityVertical},
              color: AppColors.seriesVelocityVertical,
              value: (f) => f.speedVertical,
              dashed: true,
            ),
          if (hasHorizontal && hasVertical)
            SeriesSpec(
              label: 'Total',
              fields: const {
                TelemetryField.velocityHorizontal,
                TelemetryField.velocityVertical,
              },
              color: AppColors.foreground,
              value: (f) => f.speedTotal,
            ),
        ];
      },
    );
  }
}
