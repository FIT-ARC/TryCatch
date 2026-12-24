import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../telemetry/flight_simulator.dart';
import '../telemetry/frame_codec.dart';

class MockMultiSerialPort {
  static const portName = 'MOCK-MUL';
  static const impairedPortName = 'MOCK-MUL-B';

  static bool matches(String name) =>
      name == portName || name == impairedPortName;

  final _bytes = StreamController<Uint8List>.broadcast();
  Timer? _timer;

  Stream<Uint8List> get byteStream => _bytes.stream;
  bool get isConnected => _timer != null;

  bool connect({bool impaired = false}) {
    disconnect();
    final simulator = FlightSimulator();
    _timer = Timer.periodic(const Duration(milliseconds: 100), (timer) {
      final frame = simulator.step(0.1);
      // A 48-second cycle leaves each outage visible beyond the freshness
      // threshold and lets active routes fade during the probe-only phase.
      final phaseTick = timer.tick % 480;
      final partial = impaired && phaseTick >= 120 && phaseTick < 240;
      final probesOnly = impaired && phaseTick >= 240 && phaseTick < 360;
      final corruptOnly = impaired && phaseTick >= 360 && phaseTick < 440;
      if (impaired && phaseTick >= 440 && phaseTick < 470) return;
      if (impaired && (corruptOnly || timer.tick % 5 == 0)) {
        _bytes.add(
          Uint8List.fromList(utf8.encode('unidentified radio traffic\n')),
        );
      }
      if (corruptOnly) return;
      int signal(int baseline, int link) {
        if (!impaired) return baseline;
        final jitter = (timer.tick * 7 + link * 11) % 9 - 4;
        final fade = partial
            ? 8
            : probesOnly
            ? 14
            : phaseTick >= 470
            ? 6
            : 0;
        return baseline + jitter - fade;
      }

      final rocket = FrameCodec.encodePacket(frame);
      if (!probesOnly) {
        _emit({
          'rocket': base64Encode(rocket),
          'trace': timer.tick.isEven
              ? [
                  ['rocket', 'receiver', signal(-71, 0)],
                ]
              : [
                  ['rocket', 'ridge', signal(-69, 1)],
                  ['ridge', 'valley', null],
                  ['valley', 'receiver', signal(-62, 2)],
                ],
        });
      }
      if (!probesOnly && timer.tick % (partial ? 20 : 5) == 0) {
        _emit({
          if (!partial)
            'satelliteBatteryVoltage': 4.2 - (timer.tick % 500) / 1000,
          if (!partial && frame.gpsHasFix) ...{
            'satelliteLatitude': frame.latitude + 0.0007,
            'satelliteLongitude': frame.longitude + 0.001,
            'satelliteAltitude': frame.baroAltitude + 70,
          },
          'satelliteYaw': (timer.tick * 1.5) % 360,
          'trace': [
            ['satellite', 'rocket', signal(-84, 3)],
            ['rocket', 'ridge', signal(-72, 4)],
            ['ridge', 'valley', null],
            ['valley', 'receiver', signal(-64, 5)],
          ],
        });
      }
      if (timer.tick % 10 == 0) {
        _emit({
          'trace': [
            ['ridge', 'receiver', signal(-66, 6)],
          ],
        });
      }
    });
    return true;
  }

  void _emit(Map<String, Object> record) =>
      _bytes.add(Uint8List.fromList(utf8.encode('${jsonEncode(record)}\n')));

  void disconnect() {
    _timer?.cancel();
    _timer = null;
  }

  bool sendBytes(Uint8List bytes) => isConnected;
}
