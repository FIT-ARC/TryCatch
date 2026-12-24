import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:serial/serial.dart';

import '../foundation/time/time_series.dart';
import 'connector_provider.dart';
import 'mission_store.dart';
import 'replay_controller.dart';
import 'telemetry_store.dart';

int _frameTime(TelemetryFrame frame) => frame.receivedAtMs;

/// Full recorded frames for one vehicle, with sparse updates carried forward.
final replayVehicleFramesProvider =
    Provider.family<TimeSeries<TelemetryFrame>, String>((ref, vehicleId) {
      final packets = ref.watch(
        replayProvider.select((state) => state.packets),
      );
      final projection = PrimaryVehicleProjection(vehicleId);
      return ListTimeSeries(_frameTime, [
        for (final packet in packets) ?projection.project(packet),
      ]);
    });

/// The vehicle's live frame history or recorded history up to the playhead.
final vehicleFramesProvider =
    Provider.family<TimeSeries<TelemetryFrame>, String>((ref, vehicleId) {
      final connector = ref.watch(activeConnectorProvider);
      if (vehicleId == connector.mission.vehicles.first.id) {
        return ref.watch(telemetryStoreProvider).history;
      }
      final (active, clock) = ref.watch(
        replayProvider.select(
          (state) => (state.isActive, state.timelineStartMs + state.positionMs),
        ),
      );
      if (active) {
        final recorded = ref.watch(replayVehicleFramesProvider(vehicleId));
        return ListTimeSeries(_frameTime, recorded.splitAt(clock).$1);
      }
      ref.watch(missionStoreProvider);
      return ref.read(missionStoreProvider.notifier).vehicleFrames(vehicleId);
    });

final replayVehicleFrameListProvider =
    Provider.family<List<TelemetryFrame>, String>((ref, vehicleId) {
      return ref
          .watch(replayVehicleFramesProvider(vehicleId))
          .toChronological();
    });
