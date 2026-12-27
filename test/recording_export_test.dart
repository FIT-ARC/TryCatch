import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:serial/serial.dart';
import 'package:trycatch/services/recording_export.dart';

void main() {
  test('CSV preserves repeated values and blanks absent cells', () {
    final csv = RecordingExport.csv(const [
      MissionPacket(
        receivedAtMs: 1000,
        data: {
          'rocket': VehicleUpdate(
            baroAltitude: 5,
            velocityHorizontal: (north: 1, east: 2),
          ),
        },
      ),
      MissionPacket(receivedAtMs: 1010),
      MissionPacket(
        receivedAtMs: 1020,
        data: {
          'rocket': VehicleUpdate(
            baroAltitude: 5,
            velocityHorizontal: (north: 1, east: 3),
          ),
          'satellite': VehicleUpdate(baroAltitude: 5),
        },
      ),
    ]);
    final rows = csv
        .trimRight()
        .split('\r\n')
        .map((row) => row.split(','))
        .toList();
    expect(rows.first, [
      'timestamp_utc',
      'elapsed_ms',
      'rocket.baroAltitude',
      'rocket.velocityHorizontal.north',
      'rocket.velocityHorizontal.east',
      'satellite.baroAltitude',
    ]);
    expect(rows[1], ['1970-01-01T00:00:01.000Z', '0', '5.0', '1.0', '2.0', '']);
    expect(rows[2].skip(1), ['10', '', '', '', '']);
    expect(rows[3].skip(1), ['20', '5.0', '1.0', '3.0', '5.0']);
  });

  test('saves CSV and SVGs from a recorded flight', () async {
    final destination = await Directory.systemTemp.createTemp(
      'trycatch-export-',
    );
    addTearDown(() => destination.delete(recursive: true));
    final input = File('assets/recordings/CRC2026_fix.bin');
    final stat = await input.stat();
    Future<String> save(RecordingExportFormat format) => RecordingExport.save(
      recording: (
        path: input.absolute.path,
        sizeBytes: stat.size,
        modified: stat.modified,
        bundled: false,
        connectorId: defaultConnectorId,
      ),
      destinationPath: format == RecordingExportFormat.csv
          ? '${destination.path}${Platform.pathSeparator}flight'
          : destination.path,
      name: 'flight',
      format: format,
    );

    final csvFile = File(await save(RecordingExportFormat.csv));
    expect(csvFile.path, endsWith('flight.csv'));
    expect((await csvFile.readAsBytes()).take(3), [0xEF, 0xBB, 0xBF]);
    final csv = await csvFile.readAsLines();
    expect(csv.first, 'sep=,');
    expect(csv[1], startsWith('timestamp_utc,elapsed_ms,'));
    expect(csv.length, greaterThan(1));

    final graphs = await Directory(await save(RecordingExportFormat.graphs))
        .list()
        .where((file) => file.path.endsWith('.svg'))
        .toList();
    expect(graphs.length, greaterThan(1));
    for (final graph in graphs) {
      final svg = await File(graph.path).readAsString();
      expect(svg, startsWith('<svg '));
      expect(svg, contains('Elapsed time (s)'));
      expect(svg, endsWith('</svg>'));
    }
  });
}
