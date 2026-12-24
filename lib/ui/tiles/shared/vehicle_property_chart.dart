import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';

import '../../../state/connector_provider.dart';
import '../../components/connector_gate.dart';
import 'time_series_chart.dart';

class VehiclePropertyChart extends ConsumerWidget {
  final Set<TelemetryField> fields;
  final String unit;
  final List<SeriesSpec> Function(Vehicle vehicle) series;
  final bool showLegend;

  const VehiclePropertyChart({
    super.key,
    required this.fields,
    required this.unit,
    required this.series,
    this.showLegend = true,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final connector = ref.watch(activeConnectorProvider);
    final vehicles = connector.mission.vehicles
        .where((vehicle) => vehicle.properties.any(fields.contains))
        .toList();
    if (vehicles.isEmpty) {
      return connector.unsupportedPlaceholder(fields.first)!;
    }
    if (vehicles.length == 1 &&
        vehicles.single.id == connector.mission.vehicles.first.id) {
      return TimeSeriesChart(
        config: TimeSeriesConfig(
          unit: unit,
          showLegend: showLegend,
          series: series(vehicles.single),
        ),
      );
    }

    return VehicleTimeSeriesChart(
      unit: unit,
      showLegend: vehicles.length > 1 || showLegend,
      tracks: [
        for (final vehicle in vehicles)
          for (final spec in series(vehicle))
            (
              vehicle: vehicle,
              label: vehicles.length == 1
                  ? spec.label
                  : '${vehicle.node.name} · ${spec.label}',
              color: vehicles.length == 1
                  ? spec.color
                  : Color(vehicle.colorArgb),
              dashed: spec.dashed,
              frameValue: spec.sampledValue,
              customProperty: null,
            ),
      ],
    );
  }
}
