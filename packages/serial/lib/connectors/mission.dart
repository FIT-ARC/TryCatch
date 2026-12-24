import 'connector.dart';
import '../telemetry/telemetry_frame.dart';

enum VehicleModel { rocket, satellite }

class CustomProperty {
  final String id;
  final String name;
  final String unit;
  const CustomProperty(this.id, this.name, this.unit);

  static const hall = CustomProperty('hall', 'Hall sensor', '');
}

typedef NetworkNode = ({
  String id,
  String name,
  String icon,
  Set<String> sources,
});
typedef ReceptionHop = ({String from, String to, int? rssiDbm});

class Vehicle {
  final NetworkNode node;
  final VehicleModel? model;
  final int colorArgb;
  final Set<TelemetryField> properties;
  final List<CustomProperty> customProperties;
  final List<ConnectorFsmState> states;
  final List<ConnectorEventDef> events;
  final List<ConnectorCommand> commands;
  final Set<String> relayedSources;

  const Vehicle({
    required this.node,
    this.model,
    this.colorArgb = 0xFFFF00A1,
    this.properties = const {},
    this.customProperties = const [],
    this.states = const [],
    this.events = const [],
    this.commands = const [],
    this.relayedSources = const {},
  });

  String get id => node.id;

  ConnectorFsmState? stateForId(int id) {
    for (final state in states) {
      if (state.id == id) return state;
    }
    return null;
  }
}

class Mission {
  static const receiverId = 'receiver';

  final List<Vehicle> vehicles;
  final List<NetworkNode> relays;

  const Mission({required this.vehicles, this.relays = const []});

  Iterable<String> targetsOf(String sourceId) => nodes
      .where((node) => node.sources.contains(sourceId))
      .map((node) => node.id);

  Iterable<NetworkNode> get nodes sync* {
    for (final vehicle in vehicles) {
      yield vehicle.node;
    }
    yield* relays;
    yield (
      id: receiverId,
      name: 'Receiver',
      icon: 'receiver',
      sources: {
        for (final vehicle in vehicles) vehicle.id,
        for (final relay in relays) relay.id,
      },
    );
  }
}

typedef GpsPosition = ({double latitude, double longitude, bool hasFix});
typedef HorizontalVelocity = ({double north, double east});
typedef BodyVector = ({double x, double y, double z});
typedef Attitude = ({double heading, double roll, double pitch, double yaw});

/// A null field is absent from this reception.
class VehicleUpdate {
  final GpsPosition? gpsPosition;
  final double? baroAltitude;
  final HorizontalVelocity? velocityHorizontal;
  final double? velocityVertical;
  final BodyVector? acceleration;
  final BodyVector? gyro;
  final Attitude? attitude;
  final double? battery;
  final int? fsm;
  final Map<String, num> custom;

  final int? sequence;
  final int? flags;

  const VehicleUpdate({
    this.gpsPosition,
    this.baroAltitude,
    this.velocityHorizontal,
    this.velocityVertical,
    this.acceleration,
    this.gyro,
    this.attitude,
    this.battery,
    this.fsm,
    this.custom = const {},
    this.sequence,
    this.flags,
  });

  factory VehicleUpdate.fromFrame(
    TelemetryFrame frame,
    FieldCapabilities capabilities,
  ) {
    final supports = capabilities.supports;
    return VehicleUpdate(
      sequence: frame.sequence,
      flags: frame.flags,
      gpsPosition: supports(TelemetryField.gpsPosition)
          ? (
              latitude: frame.latitude,
              longitude: frame.longitude,
              hasFix: frame.gpsHasFix,
            )
          : null,
      baroAltitude: supports(TelemetryField.baroAltitude)
          ? frame.baroAltitude
          : null,
      velocityHorizontal: supports(TelemetryField.velocityHorizontal)
          ? (north: frame.velocityNorth, east: frame.velocityEast)
          : null,
      velocityVertical: supports(TelemetryField.velocityVertical)
          ? frame.velocityUp
          : null,
      acceleration: supports(TelemetryField.acceleration)
          ? (x: frame.accelX, y: frame.accelY, z: frame.accelZ)
          : null,
      gyro: supports(TelemetryField.gyro)
          ? (x: frame.gyroX, y: frame.gyroY, z: frame.gyroZ)
          : null,
      attitude: supports(TelemetryField.attitude)
          ? (
              heading: frame.heading,
              roll: frame.roll,
              pitch: frame.pitch,
              yaw: frame.yaw,
            )
          : null,
      battery: supports(TelemetryField.battery) ? frame.batteryVoltage : null,
      fsm: supports(TelemetryField.fsm) ? frame.fsmStateId : null,
      custom: {
        if (capabilities.hallSensor) CustomProperty.hall.id: frame.hallRaw,
      },
    );
  }

  Map<TelemetryField, Object> get builtIns => {
    TelemetryField.gpsPosition: ?gpsPosition,
    TelemetryField.baroAltitude: ?baroAltitude,
    TelemetryField.velocityHorizontal: ?velocityHorizontal,
    TelemetryField.velocityVertical: ?velocityVertical,
    TelemetryField.acceleration: ?acceleration,
    TelemetryField.gyro: ?gyro,
    TelemetryField.attitude: ?attitude,
    TelemetryField.battery: ?battery,
    TelemetryField.fsm: ?fsm,
  };
}

class MissionPacket {
  final int receivedAtMs;
  final Map<String, VehicleUpdate> data;
  final List<ReceptionHop> trace;

  const MissionPacket({
    required this.receivedAtMs,
    this.data = const {},
    this.trace = const [],
  });
}
