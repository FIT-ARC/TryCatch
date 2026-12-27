import 'package:serial/serial.dart';

import '../foundation/time/time_series.dart';
import 'mission_health.dart';

typedef LinkSample = ({int timeMs, double rate, double? rssi});

Map<HealthEdge, ListTimeSeries<LinkSample>> recordedLinks(
  Mission mission,
  List<MissionPacket> packets,
) {
  if (packets.isEmpty) return <HealthEdge, ListTimeSeries<LinkSample>>{};
  final origin = packets.first.receivedAtMs;
  const binMs = 2000;
  final bins = <HealthEdge, Map<int, EdgeHealth>>{
    for (final node in mission.nodes)
      for (final source in node.sources) (from: source, to: node.id): {},
  };
  for (final packet in packets) {
    final index = (packet.receivedAtMs - origin) ~/ binMs;
    final hasData = packet.data.values.any(
      (update) => update.builtIns.isNotEmpty || update.custom.isNotEmpty,
    );
    for (final hop in packet.trace) {
      bins
          .putIfAbsent((from: hop.from, to: hop.to), () => {})
          .putIfAbsent(index, EdgeHealth.new)
          .observe(hop.rssiDbm, countData: hasData);
    }
  }
  final lastBin = (packets.last.receivedAtMs - origin) ~/ binMs;
  return {
    for (final edge in bins.entries)
      edge.key: ListTimeSeries<LinkSample>((sample) => sample.timeMs, [
        for (var i = 0; i <= lastBin; i++)
          (
            timeMs: origin + i * binMs,
            rate: edge.value[i]?.packetsPerSecond ?? 0,
            rssi: edge.value[i]?.rssi,
          ),
        if (lastBin == 0)
          (
            timeMs: origin,
            rate: edge.value[0]?.packetsPerSecond ?? 0,
            rssi: edge.value[0]?.rssi,
          ),
      ]),
  };
}
