import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';

import '../../theme/app_colors.dart';
import './shared/time_series_chart.dart';
import './shared/vehicle_property_chart.dart';

/// Barometric altitude over time (m AGL) — the headline series, team pink.
class AltitudeChartTile extends StatelessWidget {
  const AltitudeChartTile({super.key});

  @override
  Widget build(BuildContext context) {
    return VehiclePropertyChart(
      fields: const {TelemetryField.baroAltitude},
      unit: 'm',
      // Single line — no legend needed.
      showLegend: false,
      series: (_) => [
        SeriesSpec(
          label: 'Altitude',
          fields: const {TelemetryField.baroAltitude},
          color: AppColors.seriesAltitude,
          value: (f) => f.baroAltitude,
        ),
      ],
    );
  }
}
