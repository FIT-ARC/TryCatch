import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';

import '../../theme/app_colors.dart';
import 'shared/vehicle_values.dart';

class VelocityValueTile extends StatelessWidget {
  const VelocityValueTile({super.key});

  @override
  Widget build(BuildContext context) => VehiclePropertyValue(
    fields: const {
      TelemetryField.velocityHorizontal,
      TelemetryField.velocityVertical,
    },
    format: _formatSpeed,
    color: AppColors.seriesVelocity,
  );
}

String? _formatSpeed(Vehicle vehicle, TelemetryFrame frame) {
  final horizontal =
      vehicle.properties.contains(TelemetryField.velocityHorizontal) &&
      frame.hasValue(TelemetryField.velocityHorizontal);
  final vertical =
      vehicle.properties.contains(TelemetryField.velocityVertical) &&
      frame.hasValue(TelemetryField.velocityVertical);
  if (!horizontal && !vertical) return null;
  final speed = horizontal && vertical
      ? frame.speedTotal
      : vertical
      ? frame.speedVertical
      : frame.speedHorizontal;
  return '${speed.toStringAsFixed(1)} m/s';
}
