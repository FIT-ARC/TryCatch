import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:serial/serial.dart';

import 'recording_repository.dart';
import 'signal_topology_svg.dart';

enum RecordingExportFormat { csv, graphs }

/// Exports decoded packets and full-flight chart series from a recording.
abstract final class RecordingExport {
  static Future<String> save({
    required RecordingRevision recording,
    required String destinationPath,
    required String name,
    required RecordingExportFormat format,
  }) async {
    final data = await RecordingRepository.loadForExport(recording);
    if (data == null) throw const FormatException('No decodable packets');
    return Isolate.run(() async {
      if (format == RecordingExportFormat.csv) {
        final hasExtension = destinationPath.toLowerCase().endsWith('.csv');
        final file = File(
          hasExtension ? destinationPath : '$destinationPath.csv',
        );
        final content = '\uFEFFsep=,\r\n${csv(data.packets)}';
        // The native dialog confirms replacement only for the selected path.
        if (!hasExtension) await file.create(exclusive: true);
        await file.writeAsString(content, flush: true);
        return file.path;
      }

      final destination = Directory(destinationPath);
      final separator = Platform.pathSeparator;
      final stem = name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
      final lastBin = data.channelProfile.lastOrNull;
      final durationMs = math.max(
        data.packets.last.receivedAtMs - data.packets.first.receivedAtMs,
        lastBin == null ? 0 : lastBin.startMs + lastBin.durationMs,
      );
      final folder = await destination.createTemp('${stem}_graphs_');
      try {
        for (final (index, graph) in _graphs(data).entries.indexed) {
          final slug = graph.key.toLowerCase().replaceAll(
            RegExp(r'[^a-z0-9]+'),
            '-',
          );
          await File('${folder.path}$separator${index + 1}-$slug.svg')
              .writeAsString(_svg(graph.key, graph.value, durationMs / 1000));
        }
        await File('${folder.path}${separator}network-topology.svg')
            .writeAsString(
              signalTopologySvg(data.connector.mission, data.packets),
            );
        return folder.path;
      } catch (_) {
        await folder.delete(recursive: true);
        rethrow;
      }
    });
  }

  static String csv(List<MissionPacket> packets) {
    final columns = <String>{
      for (final packet in packets) ..._cells(packet).keys,
    };
    final output = StringBuffer();
    void row(Iterable<Object?> cells) {
      output.write(cells.map(_csvCell).join(','));
      output.write('\r\n');
    }

    row(['timestamp_utc', 'elapsed_ms', ...columns]);
    if (packets.isEmpty) return output.toString();
    final origin = packets.first.receivedAtMs;
    for (final packet in packets) {
      final cells = _cells(packet);
      row([
        DateTime.fromMillisecondsSinceEpoch(
          packet.receivedAtMs,
          isUtc: true,
        ).toIso8601String(),
        packet.receivedAtMs - origin,
        for (final column in columns) cells[column],
      ]);
    }
    return output.toString();
  }

  static String _csvCell(Object? value) {
    if (value == null) return '';
    final text = value.toString();
    return text.contains(RegExp('[,"\r\n]'))
        ? '"${text.replaceAll('"', '""')}"'
        : text;
  }

  static Map<String, Object> _cells(MissionPacket packet) {
    final cells = <String, Object>{};
    for (final entry in packet.data.entries) {
      final id = entry.key;
      final update = entry.value;
      if (update.sequence case final value?) cells['$id.sequence'] = value;
      if (update.flags case final value?) cells['$id.flags'] = value;
      for (final field in update.builtIns.entries) {
        final key = '$id.${field.key.name}';
        switch (field.value) {
          case GpsPosition gps:
            cells['$key.latitude'] = gps.latitude;
            cells['$key.longitude'] = gps.longitude;
            cells['$key.hasFix'] = gps.hasFix;
          case HorizontalVelocity velocity:
            cells['$key.north'] = velocity.north;
            cells['$key.east'] = velocity.east;
          case BodyVector vector:
            cells['$key.x'] = vector.x;
            cells['$key.y'] = vector.y;
            cells['$key.z'] = vector.z;
          case Attitude attitude:
            cells['$key.heading'] = attitude.heading;
            cells['$key.roll'] = attitude.roll;
            cells['$key.pitch'] = attitude.pitch;
            cells['$key.yaw'] = attitude.yaw;
          case final value:
            cells[key] = value;
        }
      }
      for (final property in update.custom.entries) {
        cells['$id.custom.${property.key}'] = property.value;
      }
    }
    for (final hop in packet.trace) {
      if (hop.rssiDbm case final rssi?) {
        cells['link.${hop.from}.${hop.to}.rssi_dbm'] = rssi;
      }
    }
    return cells;
  }

  static Map<String, Map<String, List<_Point>>> _graphs(LoadedRecording data) {
    final graphs = <String, Map<String, List<_Point>>>{};
    final origin = data.packets.first.receivedAtMs;
    void add(String graph, String series, double time, num value) {
      if (!value.isFinite) return;
      graphs.putIfAbsent(graph, () => {}).putIfAbsent(series, () => []).add((
        time,
        value.toDouble(),
      ));
    }

    for (final vehicle in data.connector.mission.vehicles) {
      final projection = PrimaryVehicleProjection(vehicle.id);
      final name = vehicle.node.name;
      for (final packet in data.packets) {
        final time = (packet.receivedAtMs - origin) / 1000;
        final update = packet.data[vehicle.id];
        if (update == null) continue;
        for (final property in vehicle.customProperties) {
          if (update.custom[property.id] case final value?) {
            final unit = property.unit.isEmpty ? '' : ' (${property.unit})';
            add('${property.name}$unit', name, time, value);
          }
        }
        final frame = projection.project(packet);
        if (frame == null) continue;
        if (frame.sampled(TelemetryField.baroAltitude)) {
          add('Altitude (m)', name, time, frame.baroAltitude);
        }
        if (frame.sampled(TelemetryField.battery)) {
          add('Battery (V)', name, time, frame.batteryVoltage);
        }
        final horizontal = frame.sampled(TelemetryField.velocityHorizontal);
        final vertical = frame.sampled(TelemetryField.velocityVertical);
        if (horizontal) {
          add(
            'Velocity (m/s)',
            '$name - Horizontal',
            time,
            frame.speedHorizontal,
          );
        }
        if (vertical) {
          add('Velocity (m/s)', '$name - Vertical', time, frame.speedVertical);
        }
        if ((horizontal || vertical) &&
            frame.hasValue(TelemetryField.velocityHorizontal) &&
            frame.hasValue(TelemetryField.velocityVertical)) {
          add('Velocity (m/s)', '$name - Total', time, frame.speedTotal);
        }
        if (frame.sampled(TelemetryField.acceleration)) {
          add(
            'Acceleration (G)',
            '$name - Vertical',
            time,
            frame.accelVertical / 9.80665,
          );
          add(
            'Acceleration (G)',
            '$name - Total',
            time,
            frame.accelTotal / 9.80665,
          );
        }
      }
    }
    for (final bin in data.channelProfile) {
      final time = bin.startMs / 1000;
      add('Channel throughput (B/s)', 'Matched', time, bin.matchedBps);
      add('Channel throughput (B/s)', 'Unmatched', time, bin.unmatchedBps);
    }
    return graphs;
  }

  static String _svg(
    String title,
    Map<String, List<_Point>> series,
    double durationSeconds,
  ) {
    const escape = HtmlEscape();
    const colors = [
      '#1765b1',
      '#a42361',
      '#21734c',
      '#9c4a09',
      '#6242ad',
      '#007285',
    ];
    var min = double.infinity;
    var max = double.negativeInfinity;
    var end = durationSeconds;
    for (final point in series.values.expand((points) => points)) {
      min = math.min(min, point.$2);
      max = math.max(max, point.$2);
      end = math.max(end, point.$1);
    }
    if (max == min) {
      min -= 1;
      max += 1;
    }
    end = math.max(end, 0.001);
    final height = 385 + 20 * series.length;
    final svg = StringBuffer(
      '<svg xmlns="http://www.w3.org/2000/svg" width="960" height="$height" '
      'viewBox="0 0 960 $height" font-family="sans-serif" font-size="13" fill="#202830">'
      '<rect width="100%" height="100%" fill="white"/>'
      '<text x="84" y="30" font-size="20">${escape.convert(title)}</text>'
      '<path d="M84 55V330H930" stroke="#66717b" fill="none"/>',
    );
    for (var tick = 0; tick <= 5; tick++) {
      final x = 84 + 846 * tick / 5;
      final y = 330 - 275 * tick / 5;
      svg.write(
        '<path d="M84 $y H930" stroke="#dce2e7"/>'
        '<text x="75" y="${y + 4}" text-anchor="end">'
        '${(min + (max - min) * tick / 5).toStringAsPrecision(4)}</text>'
        '<text x="$x" y="350" text-anchor="middle">${(end * tick / 5).toStringAsFixed(2)}</text>',
      );
    }
    svg.write(
      '<text x="507" y="371" text-anchor="middle">Elapsed time (s)</text>',
    );
    for (final (index, entry) in series.entries.indexed) {
      final color = colors[index % colors.length];
      final legendY = 388 + index * 20;
      String x(_Point p) => (84 + 846 * p.$1 / end).toStringAsFixed(2);
      String y(_Point p) =>
          (330 - 275 * (p.$2 - min) / (max - min)).toStringAsFixed(2);
      if (entry.value.length == 1) {
        final point = entry.value.single;
        svg.write(
          '<circle cx="${x(point)}" cy="${y(point)}" r="3" fill="$color"/>',
        );
      } else {
        svg.write(
          '<polyline fill="none" stroke="$color" stroke-width="1.5" points="',
        );
        for (final point in entry.value) {
          svg.write('${x(point)},${y(point)} ');
        }
        svg.write('"/>');
      }
      svg.write(
        '<path d="M84 ${legendY - 4}h20" stroke="$color" stroke-width="2"/>'
        '<text x="112" y="$legendY">${escape.convert(entry.key)}</text>',
      );
    }
    svg.write('</svg>');
    return svg.toString();
  }
}

typedef _Point = (double, double);
