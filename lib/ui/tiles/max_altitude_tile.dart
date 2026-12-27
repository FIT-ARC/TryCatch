import '../../state/connector_provider.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:serial/serial.dart';

import '../../core/format.dart';
import '../../state/telemetry_store.dart';
import '../../state/vehicle_frames_provider.dart';
import '../../theme/app_colors.dart';
import 'shared/vehicle_values.dart';
import '../components/connector_gate.dart';

/// Peak barometric altitude (m AGL) reached in the current session.
///
/// Split out of the old stats panel so the headline number can live in its
/// own tile; the GPS position and dead-reckoning tiles keep the live
/// position readouts.
/// Just the peak — no live value.
class MaxAltitudeTile extends ConsumerWidget {
  const MaxAltitudeTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final connector = ref.watch(activeConnectorProvider);
    const field = TelemetryField.baroAltitude;
    final primaryId = connector.mission.vehicles.first.id;
    final readouts = <VehicleReadout>[];
    for (final vehicle in connector.mission.vehicles) {
      if (!vehicle.properties.contains(field)) continue;
      final frames = ref.watch(vehicleFramesProvider(vehicle.id));
      double? altitude;
      for (final frame in frames) {
        if (frame.sampled(field) &&
            (altitude == null || frame.baroAltitude > altitude)) {
          altitude = frame.baroAltitude;
        }
      }
      if (altitude != null && vehicle.id == primaryId) {
        final sessionPeak = ref.watch(
          telemetryStoreProvider.select((state) => state.maxAltitude),
        );
        altitude = sessionPeak;
      }
      readouts.add((
        vehicle: vehicle,
        fields: const {},
        sampleMs: null,
        value: altitude == null ? null : formatAltitudeM(altitude),
      ));
    }
    if (readouts.isEmpty) return connector.unsupportedPlaceholder(field)!;
    return VehicleValues(
      readouts: readouts,
      color: AppColors.seriesAltitude,
      showTooltip: false,
    );
  }
}
