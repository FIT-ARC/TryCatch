import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';

import '../../../state/connector_provider.dart';
import '../../../state/vehicle_frames_provider.dart';
import '../../components/centered_stat.dart';
import '../../components/connector_gate.dart';
import '../../components/waiting_for_data.dart';

import 'vehicle_data_tooltip.dart';

typedef VehicleReadout = ({
  Vehicle vehicle,
  String? value,
  Set<TelemetryField> fields,
  int? sampleMs,
});

class VehicleValues extends StatelessWidget {
  final List<VehicleReadout> readouts;
  final Color? color;
  final bool showTooltip;

  const VehicleValues({
    super.key,
    required this.readouts,
    this.color,
    this.showTooltip = true,
  });

  @override
  Widget build(BuildContext context) {
    if (readouts.length == 1) return _readout(readouts.single, single: true);
    return Row(
      children: [
        for (final readout in readouts)
          Expanded(child: _readout(readout, single: false)),
      ],
    );
  }

  Widget _readout(VehicleReadout readout, {required bool single}) {
    final value = readout.value;
    if (value == null) return const Center(child: WaitingForData());
    final content = CenteredValue(
      value: value,
      valueColor: single ? color : Color(readout.vehicle.colorArgb),
      sublabel: single ? null : readout.vehicle.node.name,
    );
    if (!showTooltip) return content;
    return VehicleDataTooltip(
      vehicle: readout.vehicle,
      fields: readout.fields,
      sampleMs: readout.sampleMs,
      child: content,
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
        fields: {
          for (final field in fields)
            if (vehicle.properties.contains(field) &&
                (frame?.hasValue(field) ?? false))
              field,
        },
        sampleMs: null,
        value: frame == null ? null : format(vehicle, frame),
      ));
    }
    if (readouts.isEmpty) {
      return connector.unsupportedPlaceholder(fields.first)!;
    }
    return VehicleValues(readouts: readouts, color: color);
  }
}
