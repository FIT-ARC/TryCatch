import 'package:serial/serial.dart';

import '../foundation/time/time_series.dart';

typedef HealthProperty = ({String vehicleId, Object property});
typedef HealthEdge = ({String from, String to});

class EdgeHealth {
  int packets = 0;
  int _measurements = 0;
  int _signalSum = 0;

  double get packetsPerSecond => packets / 2;
  double? get rssi => _measurements == 0 ? null : _signalSum / _measurements;

  void observe(int? rssiDbm, {required bool countData}) {
    if (countData) packets++;
    if (rssiDbm != null) {
      _measurements++;
      _signalSum += rssiDbm;
    }
  }
}

class MissionHealth {
  final Map<HealthProperty, int> updatedAt = {};
  final Map<HealthEdge, EdgeHealth> edges = {};
  final Map<String, int> nodeActivity = {};
  int? lastDataAt;
  double dataPacketsPerSecond = 0;

  MissionHealth(
    TimeSeries<MissionPacket> packets,
    Mission mission,
    int nowMs, {
    bool includeTrace = true,
    bool activityOnly = false,
  }) {
    final expected = <HealthProperty>{
      if (!activityOnly)
        for (final vehicle in mission.vehicles) ...{
          for (final property in vehicle.properties)
            (vehicleId: vehicle.id, property: property),
          for (final property in vehicle.customProperties)
            (vehicleId: vehicle.id, property: property.id),
        },
    };
    var dataPackets = 0;
    var start = 0;
    var end = packets.length;
    while (start < end) {
      final mid = (start + end) ~/ 2;
      if (packets.oldest(mid).receivedAtMs <= nowMs) {
        start = mid + 1;
      } else {
        end = mid;
      }
    }
    final windowMs = includeTrace && !activityOnly ? 10000 : 2000;
    for (var i = packets.length - start; i < packets.length; i++) {
      final packet = packets.newest(i);
      final receivedAt = packet.receivedAtMs;
      final age = nowMs - receivedAt;
      if (age > windowMs &&
          (activityOnly ||
              (lastDataAt != null && (!includeTrace || expected.isEmpty)))) {
        break;
      }

      var hasData = false;
      for (final entry in packet.data.entries) {
        final update = entry.value;
        for (final property in [
          ...update.builtIns.entries,
          ...update.custom.entries,
        ]) {
          hasData = true;
          final id = (vehicleId: entry.key, property: property.key);
          if (expected.remove(id)) {
            updatedAt[id] = receivedAt;
          }
        }
      }
      if (hasData) {
        lastDataAt ??= receivedAt;
        if (age <= 2000) dataPackets++;
      }
      if (includeTrace && age <= 10000) {
        if (hasData) {
          nodeActivity.putIfAbsent(Mission.receiverId, () => receivedAt);
        }
        for (final hop in packet.trace) {
          edges
              .putIfAbsent((from: hop.from, to: hop.to), EdgeHealth.new)
              .observe(
                age <= 2000 ? hop.rssiDbm : null,
                countData: hasData && age <= 2000,
              );
          if (hasData) {
            nodeActivity.putIfAbsent(hop.from, () => receivedAt);
            nodeActivity.putIfAbsent(hop.to, () => receivedAt);
          }
        }
        for (final vehicleId in hasData ? packet.data.keys : const <String>[]) {
          nodeActivity.putIfAbsent(vehicleId, () => receivedAt);
        }
      }
    }
    dataPacketsPerSecond = dataPackets / 2;
  }
}

const currentDataAgeMs = 2000;

String dataStalenessLabel(int? ageMs) {
  if (ageMs == null) return 'No data';
  if (ageMs < 0) return 'Upcoming';
  if (ageMs <= currentDataAgeMs) return 'Current';
  return '${ageMs ~/ 1000} s ago';
}
