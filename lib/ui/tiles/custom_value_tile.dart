import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';

import '../../foundation/time/time_series.dart';
import '../../state/connector_provider.dart';
import '../../state/mission_store.dart';
import '../../state/replay_controller.dart';
import '../../theme/app_colors.dart';
import '../components/waiting_for_data.dart';
import '../screens/tile_leaf_scope.dart';
import 'shared/time_series_chart.dart';
import 'shared/vehicle_values.dart';

const customPropertySetting = 'customProperty';

List<CustomProperty> missionCustomProperties(Mission mission) {
  final properties = <String, CustomProperty>{};
  for (final vehicle in mission.vehicles) {
    for (final property in vehicle.customProperties) {
      properties.putIfAbsent(property.id, () => property);
    }
  }
  return properties.values.toList();
}

CustomProperty? selectedCustomProperty(
  List<CustomProperty> properties,
  Map<String, String> settings,
) {
  final id = settings[customPropertySetting];
  for (final property in properties) {
    if (property.id == id) return property;
  }
  return properties.firstOrNull;
}

class CustomValueTile extends ConsumerWidget {
  final bool graph;

  const CustomValueTile({super.key, this.graph = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final connector = ref.watch(activeConnectorProvider);
    final mission = connector.mission;
    final properties = missionCustomProperties(mission);
    final property = selectedCustomProperty(
      properties,
      TileLeafScope.of(context)?.settings ?? const {},
    );
    if (property == null) {
      return Center(
        child: NotProvidedByConnector(
          field: 'Custom properties',
          connectorName: connector.displayName,
          compact: true,
        ),
      );
    }

    final vehicles = [
      for (final vehicle in mission.vehicles)
        if (vehicle.customProperties.any((item) => item.id == property.id))
          vehicle,
    ];
    if (graph && vehicles.length == 1) {
      return TimeSeriesChart.custom(
        id: (vehicleId: vehicles.single.id, propertyId: property.id),
        config: TimeSeriesConfig(
          unit: property.unit,
          showLegend: false,
          series: [
            ChartSeries(
              label: property.name,
              color: AppColors.seriesBattery,
              value: (sample) => sample.value.toDouble(),
            ),
          ],
        ),
      );
    }
    if (graph) {
      return VehicleTimeSeriesChart(
        unit: property.unit,
        tracks: [
          for (final vehicle in vehicles)
            (
              vehicle: vehicle,
              label: vehicle.node.name,
              color: Color(vehicle.colorArgb),
              dashed: false,
              customProperty: property.id,
              frameValue: null,
            ),
        ],
      );
    }

    final (replaying, clock) = ref.watch(
      replayProvider.select(
        (state) => (state.isActive, state.timelineStartMs + state.positionMs),
      ),
    );
    final readouts = <VehicleReadout>[];
    for (final vehicle in vehicles) {
      final id = (vehicleId: vehicle.id, propertyId: property.id);
      final series = replaying
          ? ref.watch(replayCustomSeriesProvider(id))
          : _watchLive(ref, id);
      final samples = replaying ? series.splitAt(clock).$1 : series;
      final unit = vehicle.customProperties
          .firstWhere((item) => item.id == property.id)
          .unit;
      readouts.add((
        vehicle: vehicle,
        fields: const {},
        sampleMs: samples.lastOrNull?.receivedAtMs,
        value: samples.isEmpty
            ? null
            : '${samples.last.value}${unit.isEmpty ? '' : ' $unit'}',
      ));
    }
    return VehicleValues(readouts: readouts);
  }

  TimeSeries<PropertySample<num>> _watchLive(WidgetRef ref, CustomSeriesId id) {
    ref.watch(missionStoreProvider);
    return ref.read(missionStoreProvider.notifier).custom(id);
  }
}
