import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';

import '../../theme/app_colors.dart';
import './shared/time_series_chart.dart';
import './shared/vehicle_property_chart.dart';

/// Standard gravity — the chart reads out in G-force.
const double _g0 = 9.80665;

/// Vertical (dashed) and total body acceleration over time (G).
class AccelerationChartTile extends StatelessWidget {
  const AccelerationChartTile({super.key});

  @override
  Widget build(BuildContext context) {
    return VehiclePropertyChart(
      fields: const {TelemetryField.acceleration},
      unit: 'G',
      series: (_) => [
        SeriesSpec(
          label: 'Vertical',
          fields: const {TelemetryField.acceleration},
          color: AppColors.seriesAccel,
          value: (f) => f.accelVertical / _g0,
          dashed: true,
        ),
        SeriesSpec(
          label: 'Total',
          fields: const {TelemetryField.acceleration},
          color: AppColors.foreground,
          value: (f) => f.accelTotal / _g0,
        ),
      ],
    );
  }
}
