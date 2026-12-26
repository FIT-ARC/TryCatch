import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:serial/serial.dart';
import 'package:vector_math/vector_math_64.dart';

import '../../../foundation/time/decimation.dart';
import '../../../foundation/time/time_series.dart';
import '../../../state/replay_controller.dart';
import '../../../state/vehicle_frames_provider.dart';
import 'flight_scene_builder.dart';

/// Position samples and display color for a secondary vehicle in a flight view.
typedef FlightVehicleTrack = ({
  String vehicleId,
  int colorArgb,
  VehicleModel? model,
  List<Vector3> points,
});

bool _isPositionSample(TelemetryFrame frame) =>
    frame.gpsHasFix && frame.sampled(TelemetryField.gpsPosition);

int _frameTime(TelemetryFrame frame) => frame.receivedAtMs;

/// Filter the decoded recording once per vehicle. Display frames only sample
/// the bounded, decimated prefix at the replay clock.
final _replayPositionSamplesProvider = Provider.autoDispose
    .family<ListTimeSeries<TelemetryFrame>, String>((ref, vehicleId) {
      final frames = ref.watch(replayVehicleFramesProvider(vehicleId));
      return ListTimeSeries(
        _frameTime,
        frames.where(_isPositionSample).toList(),
      );
    });

List<FlightVehicleTrack> watchFlightVehicleTracks(
  WidgetRef ref,
  Mission mission,
  FlightAnchor? anchor,
) {
  if (anchor == null || mission.vehicles.length <= 1) return const [];
  final replayClock = ref.watch(
    replayProvider.select(
      (state) =>
          state.isActive ? state.timelineStartMs + state.positionMs : null,
    ),
  );
  final tracks = <FlightVehicleTrack>[];
  for (final vehicle in mission.vehicles.skip(1)) {
    if (!vehicle.properties.contains(TelemetryField.gpsPosition)) continue;
    final TimeSeries<TelemetryFrame> fixes;
    if (replayClock != null) {
      fixes = ref
          .watch(_replayPositionSamplesProvider(vehicle.id))
          .prefixThrough(replayClock);
    } else {
      final frames = ref.watch(vehicleFramesProvider(vehicle.id));
      fixes = ListTimeSeries(
        _frameTime,
        frames.where(_isPositionSample).toList(),
      );
    }
    if (fixes.isEmpty) continue;
    tracks.add((
      vehicleId: vehicle.id,
      colorArgb: vehicle.colorArgb,
      model: vehicle.model,
      points: [
        for (final index in strideStableIndices(fixes.length, 400))
          _worldPosition(fixes.oldest(index), anchor),
      ],
    ));
  }
  return tracks;
}

Vector3 _worldPosition(TelemetryFrame frame, FlightAnchor anchor) =>
    worldFromLatLon(
      frame.latitude,
      frame.longitude,
      frame.baroAltitude,
      anchor.lat,
      anchor.lon,
      anchor.cosLat,
    );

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
