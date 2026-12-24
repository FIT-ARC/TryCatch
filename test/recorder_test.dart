import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:serial/serial.dart';

void main() {
  group('Recorder', () {
    late Directory tempDir;
    late String testFilePath;
    late Recorder recorder;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('trycatch_rec_test_');
      testFilePath = '${tempDir.path}${Platform.pathSeparator}test_dump.bin';
      recorder = Recorder();
    });

    tearDown(() async {
      await recorder.stop();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('records framed binary data with 12-byte headers per chunk', () async {
      final beforeMicros = DateTime.now().microsecondsSinceEpoch;

      await recorder.start(
        testFilePath,
        launch: const LaunchRef(
          latitude: 50.0,
          longitude: 14.0,
          mslM: 300,
          name: 'Test pad',
        ),
        connectorId: mockConnector.id,
      );
      expect(recorder.isRecording, isTrue);

      final chunk1 = Uint8List.fromList([
        0xDE,
        0xAD,
        0xBE,
        0xEF,
      ]); // Garbage preamble
      final chunk2 = Uint8List.fromList([
        0xAA,
        0x55,
        0x01,
        0x02,
      ]); // Partial packet
      final chunk3 = Uint8List.fromList([0x03, 0x04]);

      recorder.recordBytes(chunk1);
      recorder.recordBytes(chunk2);
      recorder.recordBytes(chunk3);

      // 3 chunks * 12-byte header + (4 + 4 + 2) payload bytes = 46 bytes
      // of body; the file opens with the provisional v3 header (garbage
      // chunks decode to nothing, so finalize leaves it in place with
      // zero stats — but it already carries the launch site + connector).
      expect(recorder.bytesWritten, 46);

      await recorder.stop();
      expect(recorder.isRecording, isFalse);

      final afterMicros = DateTime.now().microsecondsSinceEpoch;

      final file = File(testFilePath);
      expect(await file.exists(), isTrue);

      final savedBytes = await file.readAsBytes();
      expect(savedBytes.length, recordingHeaderLength + 46);

      // Verify file header.
      final fileHeader = RecordingHeader.decode(
        savedBytes.sublist(0, recordingHeaderLength),
      )!;
      expect(fileHeader.hasStats, isFalse);
      expect(fileHeader.hasLaunchSite, isTrue);
      expect(fileHeader.launchRef!.name, 'Test pad');
      expect(fileHeader.packetCount, 0);
      expect(fileHeader.payloadLength, TelemetryFraming.payloadLength);
      expect(fileHeader.commandCount, 0);
      expect(fileHeader.connectorId, 'mock');

      // Verify Frame 1 (body starts past the file header).
      var offset = recordingHeaderLength;
      var header1 = ByteData.sublistView(savedBytes, offset, offset + 12);
      var ts1 = header1.getInt64(0, Endian.big);
      var len1 = header1.getUint32(8, Endian.big);
      expect(ts1, greaterThanOrEqualTo(beforeMicros));
      expect(ts1, lessThanOrEqualTo(afterMicros));
      expect(len1, 4);
      expect(savedBytes.sublist(offset + 12, offset + 12 + len1), chunk1);

      // Verify Frame 2
      offset += 12 + len1;
      var header2 = ByteData.sublistView(savedBytes, offset, offset + 12);
      var ts2 = header2.getInt64(0, Endian.big);
      var len2 = header2.getUint32(8, Endian.big);
      expect(ts2, greaterThanOrEqualTo(ts1));
      expect(ts2, lessThanOrEqualTo(afterMicros));
      expect(len2, 4);
      expect(savedBytes.sublist(offset + 12, offset + 12 + len2), chunk2);

      // Verify Frame 3
      offset += 12 + len2;
      var header3 = ByteData.sublistView(savedBytes, offset, offset + 12);
      var ts3 = header3.getInt64(0, Endian.big);
      var len3 = header3.getUint32(8, Endian.big);
      expect(ts3, greaterThanOrEqualTo(ts2));
      expect(ts3, lessThanOrEqualTo(afterMicros));
      expect(len3, 2);
      expect(savedBytes.sublist(offset + 12, offset + 12 + len3), chunk3);
    });

    test(
      'startup keeps telemetry off the sink while flushing the header',
      () async {
        final file = File(testFilePath);
        final sink = _StartupSink();
        final start = IOOverrides.runZoned(
          () => recorder.start(
            testFilePath,
            launch: const LaunchRef(latitude: 50, longitude: 14, mslM: 300),
            connectorId: mockConnector.id,
          ),
          createFile: (_) => _StartupFile(file, sink),
        );
        final failure = StateError('Header flush failed');
        final failed = expectLater(start, throwsA(same(failure)));
        await sink.flushing.future;
        try {
          expect(recorder.isRecording, isFalse);
          expect(recorder.filePath, isNull);
          recorder.recordBytes(Uint8List.fromList([1, 2, 3]));
          expect(sink.writes, 1);
        } finally {
          sink.headerFlush.completeError(failure);
          await failed;
        }
        expect(sink.closed, isTrue);
        expect(await file.exists(), isFalse);
        expect(recorder.isRecording, isFalse);
      },
    );

    test('ignores empty byte chunks', () async {
      await recorder.start(
        testFilePath,
        launch: const LaunchRef(
          latitude: 50.0,
          longitude: 14.0,
          mslM: 300,
          name: 'Test pad',
        ),
        connectorId: mockConnector.id,
      );
      recorder.recordBytes(Uint8List(0));
      expect(recorder.bytesWritten, 0);
      await recorder.stop();

      final file = File(testFilePath);
      expect(await file.readAsBytes(), isEmpty);
    });
  });
}

class _StartupFile implements File {
  _StartupFile(this.file, this.sink);

  final File file;
  final IOSink sink;

  @override
  Directory get parent => file.parent;

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) =>
      file.create(recursive: recursive, exclusive: exclusive);

  @override
  IOSink openWrite({
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
  }) => sink;

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      file.delete(recursive: recursive);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StartupSink implements IOSink {
  final flushing = Completer<void>();
  final headerFlush = Completer<void>();
  final _done = Completer<void>();
  int writes = 0;
  bool closed = false;

  @override
  Future<void> get done => _done.future;

  @override
  void add(List<int> data) => writes++;

  @override
  Future<void> flush() {
    flushing.complete();
    return headerFlush.future;
  }

  @override
  Future<void> close() async {
    closed = true;
    _done.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
