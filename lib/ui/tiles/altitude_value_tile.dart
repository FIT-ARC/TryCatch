import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';

import '../../theme/app_colors.dart';
import 'shared/vehicle_values.dart';
import '../../core/format.dart';

class AltitudeValueTile extends StatelessWidget {
  const AltitudeValueTile({super.key});

  @override
  Widget build(BuildContext context) => VehiclePropertyValue(
    fields: const {TelemetryField.baroAltitude},
    format: (_, f) => f.hasValue(TelemetryField.baroAltitude)
        ? formatAltitudeM(f.baroAltitude)
        : null,
    color: AppColors.seriesAltitude,
  );
}
