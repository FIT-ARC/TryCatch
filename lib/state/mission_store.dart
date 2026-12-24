import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:serial/serial.dart';

import '../core/app_config.dart';
import '../core/flight_peaks.dart';
import '../foundation/store.dart';
import '../foundation/time/time_series.dart';
import 'connector_provider.dart';
import 'replay_controller.dart';
import 'telemetry_provider.dart';

typedef PropertySample<T> = ({int receivedAtMs, T value});
typedef BuiltInSeriesId = ({String vehicleId, TelemetryField property});
typedef CustomSeriesId = ({String vehicleId, String propertyId});

int _sampleTime<T>(PropertySample<T> sample) => sample.receivedAtMs;
int _packetTime(MissionPacket packet) => packet.receivedAtMs;

final missionPacketStreamProvider = StreamProvider<MissionPacket>(
  (ref) => ref.watch(serialWorkerProvider).packetStream,
);

final missionStoreProvider = NotifierProvider<MissionStore, int>(
  MissionStore.new,
);

class MissionStore extends SessionStore<int> {
  String? _sourcePort;
  final _vehicleFrames = <String, RingTimeSeries<TelemetryFrame>>{};
  final _vehiclePeaks = <String, FlightPeaks>{};
  final _projections = <String, PrimaryVehicleProjection>{};
  static int _frameTime(TelemetryFrame frame) => frame.receivedAtMs;

  TimeSeries<TelemetryFrame> vehicleFrames(String vehicleId) =>
      TimeSeriesView(_vehicleFrames[vehicleId] ?? const [], _frameTime);
  FlightPeaks vehiclePeaks(String vehicleId) =>
      _vehiclePeaks[vehicleId] ?? FlightPeaks.empty;

  final _builtIns = <BuiltInSeriesId, RingTimeSeries<PropertySample<Object>>>{};
  final _custom = <CustomSeriesId, RingTimeSeries<PropertySample<num>>>{};
  final _receptions = RingTimeSeries<MissionPacket>(
    AppConfig.telemetryHistoryCapacity,
    _packetTime,
  );

  TimeSeries<MissionPacket> get receptions =>
      TimeSeriesView(_receptions, _packetTime);

  TimeSeries<PropertySample<Object>> builtIn(BuiltInSeriesId id) =>
      TimeSeriesView(_builtIns[id] ?? const [], _sampleTime);

  TimeSeries<PropertySample<num>> custom(CustomSeriesId id) =>
      TimeSeriesView(_custom[id] ?? const [], _sampleTime);

  @override
  int build() {
    ref.listen(missionPacketStreamProvider, (_, next) {
      if (ref.read(replayProvider).isActive) return;
      next.whenData((packet) {
        _sourcePort =
            ref.read(serialStatusProvider).value?.connectedPort ?? _sourcePort;
        ingest(packet);
      });
    });
    ref.listen(activeConnectorIdProvider, (previous, next) {
      final previousId = previous?.value ?? defaultConnectorId;
      final nextId = next.value ?? defaultConnectorId;
      if (previousId != nextId) clear();
    });
    ref.listen(
      serialStatusProvider.select((status) => status.value?.connectedPort),
      (_, next) {
        if (next != null && _sourcePort != null && next != _sourcePort) {
          clear();
        }
      },
    );
    return 0;
  }

  void ingest(MissionPacket packet) {
    _receptions.push(packet);
    final receivedAtMs = packet.receivedAtMs;
    for (final entry in packet.data.entries) {
      final vehicleId = entry.key;
      final projection = _projections.putIfAbsent(
        vehicleId,
        () => PrimaryVehicleProjection(vehicleId),
      );
      if (projection.project(packet) case final frame?) {
        _vehiclePeaks[vehicleId] = vehiclePeaks(vehicleId).add(frame);
        _vehicleFrames
            .putIfAbsent(
              vehicleId,
              () => RingTimeSeries(
                AppConfig.telemetryHistoryCapacity,
                _frameTime,
              ),
            )
            .push(frame);
      }
      for (final property in entry.value.builtIns.entries) {
        _builtIns
            .putIfAbsent(
              (vehicleId: vehicleId, property: property.key),
              () => RingTimeSeries(
                AppConfig.telemetryHistoryCapacity,
                _sampleTime,
              ),
            )
            .push((receivedAtMs: receivedAtMs, value: property.value));
      }
      for (final property in entry.value.custom.entries) {
        _custom
            .putIfAbsent(
              (vehicleId: vehicleId, propertyId: property.key),
              () => RingTimeSeries(
                AppConfig.telemetryHistoryCapacity,
                _sampleTime,
              ),
            )
            .push((receivedAtMs: receivedAtMs, value: property.value));
      }
    }
    state++;
  }

  @override
  void clear() {
    _sourcePort = null;
    _vehiclePeaks.clear();
    for (final frames in _vehicleFrames.values) {
      frames.clear();
    }
    _vehicleFrames.clear();
    _projections.clear();
    for (final series in _builtIns.values) {
      series.clear();
    }
    for (final series in _custom.values) {
      series.clear();
    }
    _builtIns.clear();
    _custom.clear();
    _receptions.clear();
    state++;
  }
}

/// Replay histories are indexed once per recording. Seeking only changes the
/// cutoff used by consumers.
final replayCustomSeriesProvider =
    Provider.family<TimeSeries<PropertySample<num>>, CustomSeriesId>((ref, id) {
      final packets = ref.watch(
        replayProvider.select((state) => state.packets),
      );
      return ListTimeSeries(_sampleTime, [
        for (final packet in packets)
          if (packet.data[id.vehicleId]?.custom[id.propertyId]
              case final value?)
            (receivedAtMs: packet.receivedAtMs, value: value),
      ]);
    });

final replayBuiltInSeriesProvider =
    Provider.family<TimeSeries<PropertySample<Object>>, BuiltInSeriesId>((
      ref,
      id,
    ) {
      final packets = ref.watch(
        replayProvider.select((state) => state.packets),
      );
      return ListTimeSeries(_sampleTime, [
        for (final packet in packets)
          if (packet.data[id.vehicleId]?.builtIns[id.property]
              case final value?)
            (receivedAtMs: packet.receivedAtMs, value: value),
      ]);
    });
