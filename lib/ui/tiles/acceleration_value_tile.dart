import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';

import '../../theme/app_colors.dart';
import 'shared/vehicle_values.dart';

class AccelerationValueTile extends StatelessWidget {
  const AccelerationValueTile({super.key});

  @override
  Widget build(BuildContext context) => VehiclePropertyValue(
    fields: const {TelemetryField.acceleration},
    format: (_, f) => f.hasValue(TelemetryField.acceleration)
        ? '${(f.accelTotal / 9.80665).toStringAsFixed(1)} G'
        : null,
    color: AppColors.seriesAccel,
  );
}
