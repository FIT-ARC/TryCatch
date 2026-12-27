import 'package:serial/serial.dart' show TelemetryField;

import '../components/tool_button.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/replay_controller.dart';
import '../../state/connector_provider.dart';
import '../../state/telemetry_store.dart';
import '../components/waiting_for_data.dart';
import './shared/flight_3d_common.dart';
import './shared/flight_3d_shell.dart';
import './shared/flight_vehicle_tracks.dart';
import './shared/gpu/flight_gpu_view.dart';
import './shared/orbit_camera.dart';
import './shared/replay_vsync.dart';
import './shared/satellite_terrain_state.dart';

/// 3D flight path over satellite imagery: the same scene and orbit cameras
/// as the plain Flight path tile, but the ground plane is textured with Esri
/// World Imagery around the launch site (the "Google Earth" view). Offline
/// or while tiles load it falls back to the plain ground.
///
/// Imagery covers a fixed 20×20 km around the launch site (nested outer /
/// mid / sharp-pad tiers plus true-scale DEM relief) and is cached per
/// site. Rendered on the GPU (`FlightGpuView`).
class Flight3dSatelliteTile extends ConsumerStatefulWidget {
  const Flight3dSatelliteTile({super.key});

  @override
  ConsumerState<Flight3dSatelliteTile> createState() =>
      _Flight3dSatelliteWidgetState();
}

class _Flight3dSatelliteWidgetState extends ConsumerState<Flight3dSatelliteTile>
    with
        SatelliteTerrainState,
        Flight3dShellState,
        SingleTickerProviderStateMixin,
        ReplayVsync {
  String? _chaseVehicleId;

  @override
  Widget build(BuildContext context) {
    final camera = ref.watch(orbitCameraProvider);
    final replay = ref.watch(replayRenderStateProvider);
    final resolved = resolveTerrainScene(
      positionMsOverride: replayDisplayMs(replay),
    );
    final mission = ref.watch(activeConnectorProvider).mission;
    final anchor =
        resolved?.anchor ??
        flightAnchor(
          ref.watch(telemetryStoreProvider),
          ref.watch(effectiveLaunchSiteProvider),
        );
    final tracks = watchFlightVehicleTracks(ref, mission, anchor);
    final scene = resolved?.scene ?? secondaryFlightScene(tracks);
    if (scene == null) {
      return const Center(child: WaitingForData());
    }
    final positionVehicles = mission.vehicles
        .where((v) => v.properties.contains(TelemetryField.gpsPosition))
        .toList();
    final selected = _chaseVehicleId ?? mission.vehicles.first.id;
    final target = tracks
        .where((track) => track.vehicleId == selected)
        .firstOrNull
        ?.points
        .last;
    return Flight3dShell(
      modes: positionVehicles.length > 1
          ? FlightCameraMode.values
                .where((m) => m != FlightCameraMode.chase)
                .toList()
          : FlightCameraMode.values,
      mode: mode,
      onMode: setShellMode,
      onZoomBy: zoomBy,
      onResetZoom: resetZoom,
      onOrbit: orbitBy,
      cameraButtons: [
        if (positionVehicles.length > 1)
          for (final vehicle in positionVehicles)
            ToolFab(
              icon: switch (vehicle.node.icon) {
                'rocket' => Icons.rocket_launch_outlined,
                'satellite' => Icons.satellite_alt_outlined,
                _ => Icons.center_focus_strong,
              },
              tooltip: 'Chase ${vehicle.node.name}',
              active: mode == FlightCameraMode.chase && selected == vehicle.id,
              onTap: () {
                setState(() => _chaseVehicleId = vehicle.id);
                setShellMode(FlightCameraMode.chase);
              },
            ),
      ],
      extraOverlays: [
        if (terrainLoading) satelliteLoadingOverlay(),
        if (terrain != null) satelliteAttributionOverlay(),
      ],
      child: FlightGpuView(
        scene: scene,
        primaryColorArgb: mission.vehicles.first.colorArgb,
        vehicleTracks: tracks,
        vehicles: mission.vehicles,
        showAirframe: resolved != null,
        lens: OrbitLens(
          mode: mode,
          azimuthDeg: camera.azimuthDeg,
          elevationDeg: camera.elevationDeg,
          zoom: zoom,
          chaseTarget: target,
        ),
        terrain: terrain,
        meshes: terrainMeshes,
        anchor: anchor,
      ),
    );
  }
}
