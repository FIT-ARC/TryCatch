import 'dart:convert';
import 'dart:typed_data';

import '../worker/protocol.dart' show LaunchRef;

import '../telemetry/telemetry_frame.dart';
import 'connector.dart';
import 'mock_connector.dart';
import 'mission.dart';

enum MultiNode {
  rocket('Rocket', 'rocket'),
  satellite('Satellite', 'satellite'),
  ridge('Ridge Relay', 'antenna'),
  valley('Valley Relay', 'antenna'),
  receiver('Receiver', 'receiver');

  const MultiNode(this.displayName, this.icon);

  final String displayName;
  final String icon;
}

typedef MultiHop = ({MultiNode from, MultiNode to, int? rssiDbm});

/// Reception decoded from the simulated receiver's serial output.
typedef MultiReception = ({
  int receivedAtMs,
  TelemetryFrame? rocket,
  double? satelliteBatteryVoltage,
  GpsPosition? satellitePosition,
  double? satelliteAltitude,
  Attitude? satelliteAttitude,
  List<MultiHop> trace,
});

class MockMultiConnector extends MockConnector {
  const MockMultiConnector();

  static const sources = <MultiNode, Set<MultiNode>>{
    MultiNode.rocket: {MultiNode.satellite},
    MultiNode.satellite: {},
    MultiNode.ridge: {MultiNode.rocket},
    MultiNode.valley: {MultiNode.ridge},
  };

  static const relayedSources = <MultiNode, Set<MultiNode>>{
    MultiNode.rocket: {MultiNode.satellite},
    MultiNode.ridge: {MultiNode.rocket, MultiNode.satellite},
    MultiNode.valley: {MultiNode.rocket, MultiNode.satellite},
  };

  static NetworkNode _node(MultiNode node) => (
    id: node.name,
    name: node.displayName,
    icon: node.icon,
    sources: {
      for (final source in sources[node] ?? const <MultiNode>{}) source.name,
    },
  );

  @override
  Mission get mission {
    final rocket = super.mission.vehicles.first;
    return Mission(
      vehicles: [
        Vehicle(
          node: _node(MultiNode.rocket),
          model: rocket.model,
          properties: rocket.properties,
          customProperties: rocket.customProperties,
          states: rocket.states,
          events: rocket.events,
          commands: rocket.commands,
          relayedSources: {
            for (final source in relayedSources[MultiNode.rocket]!) source.name,
          },
        ),
        Vehicle(
          node: _node(MultiNode.satellite),
          model: VehicleModel.satellite,
          colorArgb: 0xFF1686C2,
          properties: const {
            TelemetryField.battery,
            TelemetryField.gpsPosition,
            TelemetryField.baroAltitude,
            TelemetryField.attitude,
          },
        ),
      ],
      relays: [_node(MultiNode.ridge), _node(MultiNode.valley)],
    );
  }

  @override
  List<MissionPacket> decodePackets(
    ConnectorStreamParser parser,
    Uint8List chunk, {
    int? timestampMs,
    LaunchRef? launch,
  }) => [
    for (final reception in (parser as MockMultiParser).feedReceptions(
      chunk,
      timestampMs: timestampMs,
    ))
      MissionPacket(
        receivedAtMs: reception.receivedAtMs,
        data: {
          if (reception.rocket case final rocket?)
            MultiNode.rocket.name: VehicleUpdate.fromFrame(
              rocket,
              capabilities,
            ),
          if (reception.satelliteBatteryVoltage case final voltage?)
            MultiNode.satellite.name: VehicleUpdate(
              battery: voltage,
              gpsPosition: reception.satellitePosition,
              baroAltitude: reception.satelliteAltitude,
              attitude: reception.satelliteAttitude,
            ),
        },
        trace: [
          for (final hop in reception.trace)
            (from: hop.from.name, to: hop.to.name, rssiDbm: hop.rssiDbm),
        ],
      ),
  ];

  @override
  String get id => 'mock-multi';

  @override
  String get displayName => 'MOCK MULTI';

  @override
  String get description =>
      'Rocket and satellite via simulated relays on MOCK-MUL';

  @override
  MockMultiParser createParser() => MockMultiParser();
}

/// Newline-delimited receiver records. The existing rocket frame is retained
/// as the rocket's payload in this simulated wire format.
class MockMultiParser extends ConnectorStreamParser {
  final _rocketParser = MockConnectorParser();
  final _line = <int>[];
  bool _discarding = false;
  int _total = 0;
  int _matched = 0;
  int _packets = 0;

  List<MultiReception> feedReceptions(Uint8List chunk, {int? timestampMs}) {
    final receptions = <MultiReception>[];
    _total += chunk.length;
    for (final byte in chunk) {
      if (byte != 10) {
        if (!_discarding) {
          _line.add(byte);
          if (_line.length > 1024) {
            _line.clear();
            _discarding = true;
          }
        }
        continue;
      }
      if (!_discarding) {
        final reception = _decode(
          timestampMs ?? DateTime.now().millisecondsSinceEpoch,
        );
        if (reception != null) {
          receptions.add(reception);
          _matched += _line.length + 1;
          _packets++;
        }
      }
      _line.clear();
      _discarding = false;
    }
    return receptions;
  }

  MultiReception? _decode(int timestampMs) {
    try {
      final record = jsonDecode(utf8.decode(_line));
      if (record is! Map<String, dynamic>) return null;
      final path = record['trace'];
      if (path is! List) return null;
      final trace = <MultiHop>[];
      for (final hop in path) {
        if (hop is! List || hop.length != 3) return null;
        final (from, to, rssi) = (hop[0], hop[1], hop[2]);
        if (from is! String ||
            to is! String ||
            (rssi != null && rssi is! int)) {
          return null;
        }
        trace.add((
          from: MultiNode.values.byName(from),
          to: MultiNode.values.byName(to),
          rssiDbm: rssi as int?,
        ));
      }
      final rocketPayload = record['rocket'];
      TelemetryFrame? rocket;
      if (rocketPayload != null) {
        if (rocketPayload is! String) return null;
        _rocketParser.reset();
        final frames = _rocketParser.feed(
          base64Decode(rocketPayload),
          timestampMs: timestampMs,
        );
        if (frames.length != 1) return null;
        rocket = frames.single;
      }
      double? number(String key) {
        final value = record[key];
        return value is num ? value.toDouble() : null;
      }

      final latitude = number('satelliteLatitude');
      final longitude = number('satelliteLongitude');
      final yaw = number('satelliteYaw');
      final battery = record['satelliteBatteryVoltage'];
      if (battery != null && battery is! num) return null;
      return (
        receivedAtMs: timestampMs,
        rocket: rocket,
        satelliteBatteryVoltage: (battery as num?)?.toDouble(),
        satellitePosition: latitude == null || longitude == null
            ? null
            : (latitude: latitude, longitude: longitude, hasFix: true),
        satelliteAltitude: number('satelliteAltitude'),
        satelliteAttitude: yaw == null
            ? null
            : (heading: yaw, roll: 15.0, pitch: 30.0, yaw: yaw),
        trace: List.unmodifiable(trace),
      );
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  @override
  List<TelemetryFrame> feed(Uint8List chunk, {int? timestampMs}) => [
    for (final reception in feedReceptions(chunk, timestampMs: timestampMs))
      ?reception.rocket,
  ];

  @override
  void reset() {
    _line.clear();
    _discarding = false;
    _rocketParser.reset();
  }

  @override
  void resetStats() {
    reset();
    _total = 0;
    _matched = 0;
    _packets = 0;
    _rocketParser.resetStats();
  }

  @override
  int get totalBytes => _total;
  @override
  int get matchedBytes => _matched;
  @override
  int get matchedPackets => _packets;
  @override
  int get garbageBytes => _total - _matched - _line.length - crcErrorBytes;
  @override
  int get crcErrorCount => _rocketParser.crcErrorCount;
  @override
  int get crcErrorBytes => _rocketParser.crcErrorBytes;
}
