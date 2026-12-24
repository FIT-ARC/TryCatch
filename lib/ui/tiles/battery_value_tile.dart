import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';

import '../../theme/app_colors.dart';
import 'shared/vehicle_values.dart';

class BatteryValueTile extends StatelessWidget {
  const BatteryValueTile({super.key});

  @override
  Widget build(BuildContext context) => VehiclePropertyValue(
    fields: const {TelemetryField.battery},
    format: (_, f) => f.hasValue(TelemetryField.battery)
        ? '${f.batteryVoltage.toStringAsFixed(2)} V'
        : null,
    color: AppColors.seriesBattery,
  );
}
