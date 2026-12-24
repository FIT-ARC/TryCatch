import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:serial/serial.dart';
import 'package:vector_math/vector_math_64.dart';

import '../../../foundation/time/decimation.dart';
import '../../../state/vehicle_frames_provider.dart';
import 'flight_scene_builder.dart';

/// Position samples and display color for a secondary vehicle in a flight view.
typedef FlightVehicleTrack = ({
  String vehicleId,
  int colorArgb,
  VehicleModel? model,
  List<Vector3> points,
});

List<FlightVehicleTrack> watchFlightVehicleTracks(
  WidgetRef ref,
  Mission mission,
  FlightAnchor? anchor,
) {
  if (anchor == null) return const [];
  final tracks = <FlightVehicleTrack>[];
  for (final vehicle in mission.vehicles.skip(1)) {
    if (!vehicle.properties.contains(TelemetryField.gpsPosition)) continue;
    final frames = ref.watch(vehicleFramesProvider(vehicle.id));
    final fixes = frames
        .where(
          (frame) =>
              frame.gpsHasFix && frame.sampled(TelemetryField.gpsPosition),
        )
        .toList(growable: false);
    if (fixes.isEmpty) continue;
    tracks.add((
      vehicleId: vehicle.id,
      colorArgb: vehicle.colorArgb,
      model: vehicle.model,
      points: [
        for (final index in strideStableIndices(fixes.length, 400))
          worldFromLatLon(
            fixes[index].latitude,
            fixes[index].longitude,
            fixes[index].baroAltitude,
            anchor.lat,
            anchor.lon,
            anchor.cosLat,
          ),
      ],
    ));
  }
  return tracks;
}

/// A camera target while position telemetry is available only on a secondary vehicle.
FlightScene? secondaryFlightScene(List<FlightVehicleTrack> tracks) {
  if (tracks.isEmpty) return null;
  final point = tracks.first.points.last;
  return FlightScene(
    trail: const [],
    rocketPos: point,
    rocketIsDeadReckoning: false,
    maxAlt: 0,
    maxHoriz: 0,
    pitchDeg: 0,
    yawDeg: 0,
    rollDeg: 0,
    showNoseCone: false,
    showParachute: false,
    siteName: null,
  );
}
