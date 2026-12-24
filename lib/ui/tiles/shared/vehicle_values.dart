import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';

import '../../../state/connector_provider.dart';
import '../../../state/vehicle_frames_provider.dart';
import '../../components/centered_stat.dart';
import '../../components/connector_gate.dart';
import '../../components/waiting_for_data.dart';

typedef VehicleReadout = ({Vehicle vehicle, String? value});

class VehicleValues extends StatelessWidget {
  final List<VehicleReadout> readouts;
  final Color? color;

  const VehicleValues({super.key, required this.readouts, this.color});

  @override
  Widget build(BuildContext context) {
    if (readouts.length == 1) {
      final value = readouts.single.value;
      return Center(
        child: value == null
            ? const WaitingForData(compact: true)
            : CenteredValue(value: value, valueColor: color),
      );
    }
    return Row(
      children: [
        for (final readout in readouts)
          Expanded(
            child: CenteredValue(
              value: readout.value ?? '—',
              valueColor: Color(readout.vehicle.colorArgb),
              sublabel: readout.vehicle.node.name,
            ),
          ),
      ],
    );
  }
}

class VehiclePropertyValue extends ConsumerWidget {
  final Set<TelemetryField> fields;
  final String? Function(Vehicle vehicle, TelemetryFrame frame) format;
  final Color color;

  const VehiclePropertyValue({
    super.key,
    required this.fields,
    required this.format,
    required this.color,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final connector = ref.watch(activeConnectorProvider);
    final vehicles = connector.mission.vehicles.where(
      (vehicle) => vehicle.properties.any(fields.contains),
    );
    final readouts = <VehicleReadout>[];
    for (final vehicle in vehicles) {
      final frames = ref.watch(vehicleFramesProvider(vehicle.id));
      final frame = frames.isEmpty ? null : frames.newest(0);
      readouts.add((
        vehicle: vehicle,
        value: frame == null ? null : format(vehicle, frame),
      ));
    }
    if (readouts.isEmpty) {
      return connector.unsupportedPlaceholder(fields.first)!;
    }
    return VehicleValues(readouts: readouts, color: color);
  }
}
