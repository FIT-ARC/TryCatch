import '../../state/connector_provider.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:serial/serial.dart';

import '../../state/replay_controller.dart';
import '../../state/vehicle_frames_provider.dart';
import '../components/waiting_for_data.dart';
import './shared/flight_3d_common.dart';
import './shared/vehicle_data_tooltip.dart';
import './shared/gpu/rocket_gpu_view.dart';
import './shared/orbit_camera.dart';
import './shared/orbit_gestures.dart';
import './shared/replay_vsync.dart';
import './shared/trackpad_zoom.dart' show scrollZoomFactor;

/// 3D rocket orientation view: the parametric rocket mesh rendered on the
/// GPU (`RocketGpuView`), transformed by the rocket's attitude. Drag and
/// two-finger pan orbit the shared camera, pinch/wheel zooms, double-tap
/// resets the zoom; a corner compass shows the North / East / Up world axes
/// with the same colours as the flight-path view.
///
/// Attitude is rocket-oriented: pitch = tilt from vertical, yaw = heading,
/// roll = spin around the longitudinal axis.
class Rocket3dTile extends ConsumerStatefulWidget {
  const Rocket3dTile({super.key});

  @override
  ConsumerState<Rocket3dTile> createState() => _Rocket3dWidgetState();
}

const double _rocketMinZoom = 0.5;
const double _rocketMaxZoom = 3.0;

/// Wheel-zoom step for the orientation viewer: scroll up (negative dy) zooms
/// in, scroll down zooms out — same sense and curve as [scrollZoomFactor],
/// clamped to the usable framing range.
@visibleForTesting
double zoomAfterWheel(double current, double scrollDeltaDy) =>
    (current * scrollZoomFactor(scrollDeltaDy)).clamp(
      _rocketMinZoom,
      _rocketMaxZoom,
    );

class _Rocket3dWidgetState extends ConsumerState<Rocket3dTile>
    with SingleTickerProviderStateMixin, ReplayVsync {
  double _zoom = 1.0;

  void _zoomBy(double factor) {
    setState(() {
      _zoom = (_zoom * factor).clamp(_rocketMinZoom, _rocketMaxZoom);
    });
  }

  void _resetZoom() {
    setState(() => _zoom = 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final connector = ref.watch(activeConnectorProvider);
    final vehicles = connector.mission.vehicles
        .where(
          (vehicle) => vehicle.properties.contains(TelemetryField.attitude),
        )
        .toList(growable: false);
    if (vehicles.isEmpty) {
      return Center(
        child: NotProvidedByConnector(
          field: 'Orientation',
          connectorName: connector.displayName,
        ),
      );
    }

    final camera = ref.watch(orbitCameraProvider);
    final replay = ref.watch(replayRenderStateProvider);
    final displayPosition = replayDisplayMs(replay);
    return OrbitGestureDetector(
      onOrbit: (delta) => ref
          .read(orbitCameraProvider.notifier)
          .orbit(Offset(-delta.dx, delta.dy)),
      onZoom: _zoomBy,
      onDoubleTap: _resetZoom,
      child: Row(
        children: [
          for (final (index, vehicle) in vehicles.indexed)
            Expanded(
              child: Column(
                children: [
                  Expanded(
                    child: _vehicleView(
                      vehicle,
                      camera,
                      replay,
                      displayPosition,
                      showCompass: index == 0,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _vehicleView(
    Vehicle vehicle,
    OrbitCameraState camera,
    ReplayState replay,
    int? displayPosition, {
    required bool showCompass,
  }) {
    final latest = ref.watch(vehicleFramesProvider(vehicle.id)).lastOrNull;
    if (latest == null || !latest.hasValue(TelemetryField.attitude)) {
      return RocketGpuView(
        pitchDeg: 0,
        yawDeg: 0,
        rollDeg: 0,
        showCompass: showCompass,
        cameraAzimuthDeg: camera.azimuthDeg,
        cameraElevationDeg: camera.elevationDeg,
        placeholder: const Center(child: WaitingForData()),
      );
    }
    final airframe = vehicle.stateForId(latest.fsmStateId);
    final primary = ref
        .watch(activeConnectorProvider)
        .mission
        .vehicles
        .first
        .id;
    final recordedFrames = !replay.isActive || vehicle.id == primary
        ? replay.frames
        : ref.watch(replayVehicleFrameListProvider(vehicle.id));
    final origin =
        recordedFrames.firstOrNull?.receivedAtMs ?? replay.timelineStartMs;
    final position =
        (displayPosition ?? replay.positionMs) +
        replay.timelineStartMs -
        origin;
    final attitude = resolveDisplayAttitude(
      pitchDeg: latest.pitch,
      yawDeg: latest.yaw,
      rollDeg: latest.roll,
      replay: replay.copyWith(frames: recordedFrames),
      positionMsOverride: position,
    );

    return VehicleDataTooltip(
      vehicle: vehicle,
      fields: const {TelemetryField.attitude},
      child: RocketGpuView(
        showCompass: showCompass,
        pitchDeg: attitude.pitchDeg,
        yawDeg: attitude.yawDeg,
        rollDeg: attitude.rollDeg,
        cameraAzimuthDeg: camera.azimuthDeg,
        cameraElevationDeg: camera.elevationDeg,
        showNoseCone: airframe?.hasNosecone ?? true,
        showParachute: airframe?.showsParachute ?? false,
        satellite: vehicle.model == VehicleModel.satellite,
        zoom: _zoom,
      ),
    );
  }
}
