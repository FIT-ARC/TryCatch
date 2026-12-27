import 'dart:typed_data';
import 'dart:isolate';

import 'package:flutter/services.dart' show AssetManifest, rootBundle;
import 'package:serial/serial.dart';

import '../core/channel_health.dart';
import '../core/flight_events.dart';
import './flight_trim.dart';
import '../foundation/async_gate.dart';

/// Single owner of recording file I/O + decode (layer 3 service).
///
/// State (`ReplayController`) and UI (`recording_card`, `trim_dialog`,
/// `lab_tab`, `recordings_screen`) must go through here instead of calling
/// `FileParser` / `readRecordingChunks` directly, so chunk framing, header
/// validation and connector decode stay in one place.
///
/// Recordings come from two sources with one decode path: user files on disk
/// and read-only bundled assets under `assets/recordings/`. Assets are
/// decoded from bytes in memory and never copied to disk.
abstract final class RecordingRepository {
  static final _decodes = AsyncGate(2);

  /// Loads a recording in a single pass: header + chunks are read once,
  /// then frames/profile are derived in memory. The trailing
  /// command log is loaded alongside (empty for command-free files).
  ///
  /// The header's [RecordingHeader.connectorId] selects the connector that
  /// decodes the chunk stream; unknown connector ids yield `null` (the
  /// recording needs a connector this build doesn't ship).
  static Future<LoadedRecording?> loadReplay(String path) =>
      _decodes.run(() => Isolate.run(() => _loadReplay(path)));

  /// Export can decode legacy recordings without a launch reference.
  static Future<LoadedRecording?> loadForExport(
    RecordingRevision revision,
  ) async {
    final bytes = revision.bundled ? await readAssetBytes(revision.path) : null;
    return _decodes.run(
      () => Isolate.run(
        () => bytes == null
            ? _loadReplay(revision.path, requireLaunch: false)
            : _decodeAsset(bytes, requireLaunch: false),
      ),
    );
  }

  static Future<LoadedRecording?> _loadReplay(
    String path, {
    bool requireLaunch = true,
  }) async {
    final header = await tryReadRecordingHeader(path);
    if (header == null) return null;
    final connector = connectorById(header.connectorId);
    if (connector == null) return null;
    if (requireLaunch && header.launchRef == null) return null;
    final chunks = await readRecordingChunks(path);
    if (chunks.isEmpty) return null;
    final commands = await readRecordingCommands(path);
    return _assemble(header, connector, chunks, commands);
  }

  /// [loadReplay] for a bundled asset (bytes in memory, never on disk).
  static Future<LoadedRecording?> loadReplayFromAsset(String assetKey) async {
    final bytes = await readAssetBytes(assetKey);
    return _decodes.run(() => Isolate.run(() => _decodeAsset(bytes)));
  }

  static LoadedRecording? _decodeAsset(
    Uint8List bytes, {
    bool requireLaunch = true,
  }) {
    final data = decodeRecordingBytes(bytes);
    if (data == null) return null;
    final connector = connectorById(data.header.connectorId);
    if (connector == null || (requireLaunch && data.header.launchRef == null)) {
      return null;
    }
    return _assemble(data.header, connector, data.chunks, data.commands);
  }

  static final _previews = <RecordingRevision, Future<RecordingPreview>>{};

  static Future<RecordingPreview> preview(RecordingRevision revision) =>
      _previews.putIfAbsent(revision, () async {
        try {
          final bytes = revision.bundled
              ? await readAssetBytes(revision.path)
              : null;
          return await _decodes.run(
            () => Isolate.run(() async {
              final flight = bytes == null
                  ? await decodeRecordingFrames(revision.path)
                  : await decodeRecordingFramesFromBytes(bytes);
              final connector = connectorById(revision.connectorId);
              double? maxAltitude;
              for (final frame in flight.frames) {
                final altitude = frame.baroAltitude;
                if (altitude.isFinite &&
                    (maxAltitude == null || altitude > maxAltitude)) {
                  maxAltitude = altitude;
                }
              }
              return (
                durationMs: flight.durationMs,
                packets: flight.frames.length,
                maxAltitude: maxAltitude,
                altitude: List<AltitudePoint>.unmodifiable(
                  buildAltProfile(flight.frames, originMs: flight.originMs),
                ),
                track: List<TrackPoint>.unmodifiable(
                  buildTrackProfile(flight.frames),
                ),
                events: List<FlightEvent>.unmodifiable(
                  detectFlightEvents(
                    flight.frames,
                    connector: connector,
                    timelineStartMs: flight.originMs,
                  ),
                ),
              );
            }),
          );
        } finally {
          _previews.remove(revision);
        }
      });

  static Future<int> trim({
    required String srcPath,
    required String dstPath,
    required int startMs,
    required int endMs,
  }) => _decodes.run(
    () => Isolate.run(
      () => trimRecording(
        srcPath: srcPath,
        dstPath: dstPath,
        startMs: startMs,
        endMs: endMs,
        requirePackets: true,
      ),
    ),
  );

  /// Raw bytes of a bundled recording asset.
  static Future<Uint8List> readAssetBytes(String assetKey) async {
    final data = await rootBundle.load(assetKey);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  /// Asset keys of every bundled recording shipped under `assets/recordings/`,
  /// sorted for stable display. Empty when the manifest is unavailable.
  static Future<List<String>> bundledRecordingKeys() async {
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      return manifest
          .listAssets()
          .where(
            (a) => a.startsWith('assets/recordings/') && a.endsWith('.bin'),
          )
          .toList()
        ..sort();
    } catch (_) {
      return const [];
    }
  }

  static LoadedRecording? _assemble(
    RecordingHeader header,
    TelemetryConnector connector,
    List<RecordingChunk> chunks,
    List<SentCommand> commands,
  ) {
    if (chunks.isEmpty) return null;
    final frames = <TelemetryFrame>[];
    final packets = <MissionPacket>[];
    final profile = buildChannelProfile(
      chunks,
      connector: connector,
      launch: header.launchRef,
      onFrames: frames.addAll,
      onPackets: packets.addAll,
    );
    if (packets.isEmpty) return null;
    return LoadedRecording(
      header: header,
      connector: connector,
      frames: frames,
      packets: packets,
      channelProfile: profile,
      commands: commands,
    );
  }
}

/// Fully decoded recording for replay (frames drive the ticker, fix
/// chart axes and carry the recording's connector; profile drives the
/// channel-health view, commands drive the commands tile).
class LoadedRecording {
  final RecordingHeader header;

  /// Connector the recording was made with (from the header stamp).
  final TelemetryConnector connector;
  final List<TelemetryFrame> frames;
  final List<MissionPacket> packets;
  final List<ChannelBin> channelProfile;

  /// Operator uplink attempts filed during the recording, oldest first.
  /// Empty for command-free files.
  final List<SentCommand> commands;

  const LoadedRecording({
    required this.header,
    required this.connector,
    required this.frames,
    this.packets = const [],
    required this.channelProfile,
    this.commands = const [],
  });
}

typedef RecordingRevision = ({
  String path,
  int sizeBytes,
  DateTime modified,
  bool bundled,
  String connectorId,
});

typedef RecordingPreview = ({
  int durationMs,
  int packets,
  double? maxAltitude,
  List<AltitudePoint> altitude,
  List<TrackPoint> track,
  List<FlightEvent> events,
});
