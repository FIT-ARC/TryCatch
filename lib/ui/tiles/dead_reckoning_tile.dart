import 'shared/vehicle_data_tooltip.dart';
import '../../state/connector_provider.dart';

import 'package:dead_reckoning/dead_reckoning.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:serial/serial.dart'
    show TelemetryField, TelemetryFrame, Vehicle;

import '../../core/format.dart';
import '../../core/dead_reckoning_adapter.dart';
import '../../foundation/time/time_series.dart';
import '../../state/launch_site_store.dart' show LaunchSite;
import '../../state/vehicle_frames_provider.dart';
import '../../state/replay_controller.dart';
import '../../state/telemetry_store.dart';
import '../components/connector_gate.dart';
import '../../theme/app_colors.dart';
import '../components/position_readout.dart';
import '../components/waiting_for_data.dart';

final _deadReckoningClock = StreamProvider.autoDispose<int>(
  (ref) => Stream.periodic(
    const Duration(milliseconds: TelemetryStore.deadReckoningUpdateIntervalMs),
    (_) => DateTime.now().millisecondsSinceEpoch,
  ),
);

/// Dead-reckoning estimate panel: the ground-side gap filler that bridges
/// GPS / link outages by projecting the last packet forward (velocity +
/// acceleration + gravity).
///
/// Live-only and loss-gated:
/// * disabled during replays (the store never computes dead reckoning then
///   — the tile says so instead of showing a frozen estimate);
/// * while the link is healthy the tile reports link-nominal instead of
///   duplicating the GPS fix — the estimate only appears on packet loss
///   (no packets for over [TelemetryStore.deadReckoningStaleMs], the same
///   threshold the store extrapolator, the GPS tile and the 3D views use).
///
/// On loss the tile shows the extrapolated coordinates plus altitude,
/// drift (horizontal distance from the launch site) and the 3D distance
/// from the last known GPS position, so recovery knows both how far the
/// rocket drifted and how far the estimate has travelled since the fix.
/// The readout clamps at the site MSL: the blind velocity integral can sink
/// below ground after a landing or a long gap.
///
/// Centred in the available space; the whole readout scales down in short
/// tiles instead of clipping.
class DeadReckoningTile extends ConsumerWidget {
  const DeadReckoningTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Dead reckoning is a live-only gap filler — replays show the recorded
    // GPS track as-is (no synthetic estimates). Guard covers custom layouts
    // that still contain this tile; the Replay workspace omits it entirely.
    if (ref.watch(replayProvider.select((s) => s.isActive))) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.block, size: 22, color: AppColors.faint),
            const SizedBox(height: 8),
            Text(
              'Disabled during replay',
              style: TextStyle(fontSize: 12, color: AppColors.mutedForeground),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    final connector = ref.watch(activeConnectorProvider);
    final vehicles = connector.mission.vehicles;
    final sources = vehicles.where(
      (vehicle) =>
          vehicle.properties.contains(TelemetryField.gpsPosition) &&
          vehicle.properties.any(
            const {
              TelemetryField.velocityHorizontal,
              TelemetryField.velocityVertical,
            }.contains,
          ),
    );
    if (sources.isEmpty) {
      return connector.unsupportedPlaceholder(TelemetryField.gpsPosition)!;
    }
    final site = ref.watch(effectiveLaunchSiteProvider);
    final nowMs =
        ref.watch(_deadReckoningClock).value ??
        DateTime.now().millisecondsSinceEpoch;
    final panels = [
      for (final vehicle in sources)
        (
          vehicle: vehicle,
          frames: ref.watch(vehicleFramesProvider(vehicle.id)),
        ),
    ];
    Widget readout(int index) {
      final panel = panels[index];
      final frames = panel.frames;
      final latest = frames.lastOrNull;
      final DeadReckoningPosition? position;
      if (panel.vehicle.id == vehicles.first.id) {
        position = ref.watch(
          telemetryStoreProvider.select((state) => state.deadReckoning),
        );
      } else if (latest != null &&
          latest.gpsHasFix &&
          (latest.hasValue(TelemetryField.velocityHorizontal) ||
              latest.hasValue(TelemetryField.velocityVertical))) {
        position = projectDeadReckoning(
          last: deadReckoningSampleFromFrame(latest),
          elapsedS: (nowMs - latest.receivedAtMs).clamp(0, 3000) / 1000,
        );
      } else {
        position = null;
      }
      return _readout(
        frames,
        latest,
        position,
        nowMs,
        site,
        vehicle: panel.vehicle,
        showVehicle: panels.length > 1,
      );
    }

    if (panels.length == 1) return readout(0);
    return Row(
      children: [
        for (var index = 0; index < panels.length; index++)
          Expanded(child: readout(index)),
      ],
    );
  }

  Widget _readout(
    TimeSeries<TelemetryFrame> frames,
    TelemetryFrame? latest,
    DeadReckoningPosition? deadReckoning,
    int nowMs,
    LaunchSite? site, {
    required Vehicle vehicle,
    required bool showVehicle,
  }) {
    if (latest == null) {
      return Center(child: WaitingForData());
    }

    // Packet loss = the link itself is silent, not just the GPS fix.
    final linkStale =
        nowMs - latest.receivedAtMs > TelemetryStore.deadReckoningStaleMs;

    if (!linkStale) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.satellite_alt_outlined,
              size: 22,
              color: AppColors.success,
            ),
            const SizedBox(height: 8),
            Text(
              'LINK HEALTHY',
              style: AppText.microLabel.copyWith(
                fontSize: 10,
                letterSpacing: 1.6,
                color: AppColors.success,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 3),
            Text(
              'No packet loss — estimate hidden',
              style: TextStyle(fontSize: 11, color: AppColors.mutedForeground),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    if (deadReckoning == null) {
      return Center(
        child: WaitingForData(hint: 'Signal lost — no fix to project yet'),
      );
    }

    final deadReckoningAlt = deadReckoning.altitude;

    final drift = site == null
        ? null
        : haversineDistanceM(
            site.latitude,
            site.longitude,
            deadReckoning.latitude,
            deadReckoning.longitude,
          );

    // Last known GPS position: the newest frame in history carrying a fix
    // (the latest frame itself usually has none — that is why the estimate
    // is showing). The 3D distance from it is what recovery walks.
    TelemetryFrame? lastFix;
    for (final frame in frames.toChronological().reversed) {
      if (frame.gpsHasFix) {
        lastFix = frame;
        break;
      }
    }
    final travelled = lastFix == null
        ? null
        : distance3dM(
            lastFix.latitude,
            lastFix.longitude,
            lastFix.baroAltitude,
            deadReckoning.latitude,
            deadReckoning.longitude,
            deadReckoningAlt,
          );

    return VehicleDataTooltip(
      vehicle: vehicle,
      sampleMs: lastFix?.receivedAtMs,
      child: PositionReadout(
        vehicleName: showVehicle ? vehicle.node.name : null,
        vehicleColor: showVehicle ? Color(vehicle.colorArgb) : null,
        coords: formatLatLon(deadReckoning.latitude, deadReckoning.longitude),
        copyText: formatLatLonPlain(
          deadReckoning.latitude,
          deadReckoning.longitude,
        ),
        qrLatitude: deadReckoning.latitude,
        qrLongitude: deadReckoning.longitude,
        qrTitle: 'Dead reckoning',
        details: [
          (
            text: 'Altitude ${formatAltitudeM(deadReckoningAlt)}',
            tooltip: null,
          ),
          if (drift != null)
            (
              text: 'Drift ${formatDistanceM(drift)}',
              tooltip: 'Horizontal distance from the launch site',
            ),
        ],
        footer: travelled == null
            ? null
            : (
                text: '${formatDistanceM(travelled)} from last known position',
                tooltip: '3D distance from the last GPS fix, altitude included',
              ),
      ),
    );
  }
}
