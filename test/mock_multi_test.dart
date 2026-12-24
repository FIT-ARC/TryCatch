import 'package:flutter_test/flutter_test.dart';
import 'package:serial/serial.dart';

void main() {
  test('primary view carries values without creating new samples', () {
    final projection = PrimaryVehicleProjection('rocket');
    final first = projection.project(
      const MissionPacket(
        receivedAtMs: 100,
        data: {'rocket': VehicleUpdate(baroAltitude: 8)},
      ),
    )!;
    expect(first.hasValue(TelemetryField.battery), isFalse);

    final second = projection.project(
      const MissionPacket(
        receivedAtMs: 200,
        data: {'rocket': VehicleUpdate(battery: 4.1)},
      ),
    )!;
    expect(second.baroAltitude, 8);
    expect(second.sampled(TelemetryField.baroAltitude), isFalse);
    expect(second.sampled(TelemetryField.battery), isTrue);
    expect(projection.project(const MissionPacket(receivedAtMs: 300)), isNull);

    projection.clear();
    final restarted = projection.project(
      const MissionPacket(
        receivedAtMs: 400,
        data: {'rocket': VehicleUpdate(battery: 4)},
      ),
    )!;
    expect(restarted.hasValue(TelemetryField.baroAltitude), isFalse);
  });

  test('MOCK-MUL emits rocket, satellite and trace-only receptions', () async {
    final serial = SerialService();
    final connector = connectorById('mock-multi')! as MockMultiConnector;
    final parser = connector.createParser();
    final receptions = serial.byteStream
        .expand((bytes) => parser.feedReceptions(bytes, timestampMs: 42))
        .takeWhile(
          (packet) =>
              packet.rocket != null || packet.satelliteBatteryVoltage != null,
        )
        .toList();
    expect(serial.connect(MockMultiSerialPort.portName), isTrue);
    try {
      final packets = await receptions.timeout(const Duration(seconds: 5));
      expect(packets.any((packet) => packet.rocket != null), isTrue);
      final satellite = packets.firstWhere(
        (packet) => packet.satelliteBatteryVoltage != null,
      );
      expect(satellite.receivedAtMs, 42);
      expect(satellite.trace.first.from, MultiNode.satellite);
      expect(satellite.trace.last.to, MultiNode.receiver);
      expect(satellite.trace.any((hop) => hop.rssiDbm == null), isTrue);
      expect(parser.matchedPackets, packets.length + 1);
    } finally {
      serial.disconnect();
    }
  });
}
