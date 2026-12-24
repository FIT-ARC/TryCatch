import 'mission.dart';
import '../telemetry/telemetry_frame.dart';

/// Adapts the selected vehicle's sparse fields to the specialized flight views.
class PrimaryVehicleProjection {
  final String vehicleId;
  TelemetryFrame? _latest;

  PrimaryVehicleProjection(this.vehicleId);

  void clear() => _latest = null;

  TelemetryFrame? project(MissionPacket packet) {
    final update = packet.data[vehicleId];
    if (update == null) return null;
    final fields = update.builtIns.keys.toSet();
    if (fields.isEmpty) return null;

    final previous = _latest ?? const TelemetryFrame();
    final gps = update.gpsPosition;
    final baseFlags = update.flags ?? previous.flags;
    final flags = switch (gps?.hasFix) {
      true => baseFlags | FrameFlags.gpsFix,
      false => baseFlags & ~FrameFlags.gpsFix,
      null => baseFlags,
    };
    return _latest = TelemetryFrame(
      receivedAtMs: packet.receivedAtMs,
      updatedFields: fields,
      availableFields: {...?previous.availableFields, ...fields},
      flags: flags,
      sequence: update.sequence ?? previous.sequence,
      hallRaw:
          update.custom[CustomProperty.hall.id]?.toInt() ?? previous.hallRaw,
      latitude: gps?.latitude ?? previous.latitude,
      longitude: gps?.longitude ?? previous.longitude,
      baroAltitude: update.baroAltitude ?? previous.baroAltitude,
      velocityNorth: update.velocityHorizontal?.north ?? previous.velocityNorth,
      velocityEast: update.velocityHorizontal?.east ?? previous.velocityEast,
      velocityUp: update.velocityVertical ?? previous.velocityUp,
      accelX: update.acceleration?.x ?? previous.accelX,
      accelY: update.acceleration?.y ?? previous.accelY,
      accelZ: update.acceleration?.z ?? previous.accelZ,
      gyroX: update.gyro?.x ?? previous.gyroX,
      gyroY: update.gyro?.y ?? previous.gyroY,
      gyroZ: update.gyro?.z ?? previous.gyroZ,
      heading: update.attitude?.heading ?? previous.heading,
      roll: update.attitude?.roll ?? previous.roll,
      pitch: update.attitude?.pitch ?? previous.pitch,
      yaw: update.attitude?.yaw ?? previous.yaw,
      batteryVoltage: update.battery ?? previous.batteryVoltage,
      fsmStateId: update.fsm ?? previous.fsmStateId,
    );
  }
}
