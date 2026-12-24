import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:serial/serial.dart';

import '../foundation/store.dart';
import '../session/feedback.dart';
import '../session/flight_reset.dart';
import 'replay_controller.dart';
import './connector_provider.dart';
import './recording_provider.dart';
import './launch_site_store.dart';

// ─── Core worker provider ──────────────────────────────────────────────────────

/// Holds the live [SerialWorker] handle.
///
/// Overridden in [main] with the instance spawned before [runApp].
final serialWorkerProvider = Provider<SerialWorker>((ref) {
  throw UnimplementedError(
    'serialWorkerProvider must be overridden in main() via ProviderScope.overrides.',
  );
});

// ─── Event-derived stream providers ───────────────────────────────────────────

/// Stream of [TelemetryFrame]s decoded by the worker's active connector.
///
/// Raw bytes never leave the serial package — the UI only deals in internal
/// frames. In tiles: `ref.watch(telemetryStreamProvider)`
///   → `AsyncValue<TelemetryFrame>` (loading / data / error)
final telemetryStreamProvider = StreamProvider<TelemetryFrame>((ref) {
  return ref.watch(serialWorkerProvider).frameStream;
});

/// Current serial worker status (connected, recording, active port, etc.).
///
/// Yields [SerialWorkerStatus] immediately with the latest cached value, then
/// streams every subsequent change.
final serialStatusProvider = StreamProvider<SerialWorkerStatus>((ref) {
  final worker = ref.watch(serialWorkerProvider);
  return _withSnapshot(worker.statusStream, () => worker.currentStatus);
});

Stream<T> _withSnapshot<T>(Stream<T> updates, T Function() current) =>
    Stream.multi((controller) {
      final subscription = updates.listen(
        controller.add,
        onError: controller.addError,
        onDone: controller.close,
      );
      controller.onCancel = subscription.cancel;
      controller.add(current());
    });

/// Stream of cumulative link-health snapshots from the serial worker.
///
/// Emitted ~2 Hz while connected (plus throttled updates on traffic bursts).
/// The channel-health monitor derives bytes/s rates from counter deltas.
final linkStatsStreamProvider = StreamProvider<LinkStats>((ref) {
  final worker = ref.watch(serialWorkerProvider);
  return worker.linkStatsStream;
});

/// Most recently reported list of available serial ports.
///
/// Dev-gated: the MOCK / MOCK-BQ / Brno / MOCK-DC simulator ports only show in debug builds.
/// Release builds list physical ports alone (the worker still accepts a mock
/// name via `connect()` for tests, it just isn't offered in the picker).
final availablePortsProvider = StreamProvider<List<String>>((ref) {
  List<String> visible(List<String> ports) => kDebugMode
      ? ports
      : ports.where((p) => !SerialService.isMockPortName(p)).toList();
  final worker = ref.watch(serialWorkerProvider);
  return _withSnapshot(
    worker.portsStream,
    () => worker.currentPorts,
  ).map(visible);
});

/// Stream of uplink attempt reports from the serial worker (one per
/// handled [SendBytesCommand], sent or failed).
final commandEventsProvider = StreamProvider<CommandResultEvent>((ref) {
  final worker = ref.watch(serialWorkerProvider);
  return worker.commandStream;
});

/// Stream of worker-side errors (connect failures, unexpected disconnects,
/// failed transmits).
///
/// The serial toast bridge watches this and surfaces each message as a
/// toast; widgets that need one-shot error text can watch it directly.
final serialErrorsProvider = StreamProvider<ErrorEvent>((ref) {
  final worker = ref.watch(serialWorkerProvider);
  return worker.errorStream;
});

// ─── Live command log ────────────────────────────────────────────────────────

/// Operator uplink attempts this session (sent and failed), oldest first.
///
/// The worker reports every dispatched attempt via [commandEventsProvider];
/// attempts blocked before dispatch (not connected) are filed by
/// [SerialConfigNotifier.sendBytes] directly, so the log — and the
/// Commands tile reading it — sees *all* attempts. Bounded to the newest
/// [CommandLog.maxEntries] entries; the recording's command section is the
/// durable copy.
final commandLogProvider = NotifierProvider<CommandLog, List<SentCommand>>(
  CommandLog.new,
);

class CommandLog extends SessionStore<List<SentCommand>> {
  /// Ring cap for the in-memory log (the file keeps everything).
  static const int maxEntries = 2000;

  @override
  List<SentCommand> build() {
    // Worker-side outcomes (dispatched attempts, sent or failed).
    ref.listen(commandEventsProvider, (previous, next) {
      next.whenData((event) {
        add(
          SentCommand(
            tsUs: event.timestampMs * 1000,
            bytes: event.bytes,
            status: event.ok ? CommandStatus.sent : CommandStatus.failed,
            source: CommandSource.fromValue(event.source),
          ),
        );
      });
    });
    return const [];
  }

  /// Appends [command], dropping the oldest entries past [maxEntries].
  void add(SentCommand command) {
    final next = [...state, command];
    if (next.length > maxEntries) {
      next.removeRange(0, next.length - maxEntries);
    }
    state = next;
  }

  /// Clears the session log (new connection, test reset...).
  @override
  void clear() => state = const [];
}

// ─── UI-side connection config ─────────────────────────────────────────────────

/// Stores the selected port before the user clicks Connect.
class SerialConfig {
  final String? selectedPort;

  /// Port of the in-flight connect attempt, or `null` when idle.
  ///
  /// Set while [SerialConfigNotifier.connect] awaits the worker's reply.
  /// The port control renders progress for this specific request.
  final String? connectingPort;

  /// Whether a port rescan is awaiting its fresh list.
  ///
  /// Set by [SerialConfigNotifier.refreshPorts]; [SerialToastBridge]
  /// consumes it to toast exactly one "Ports refreshed" acknowledgment per
  /// explicit rescan (startup scans stay silent).
  final bool refreshPending;
  final bool recordingPending;

  const SerialConfig({
    this.selectedPort,
    this.connectingPort,
    this.refreshPending = false,
    this.recordingPending = false,
  });

  static const _absent = Object();

  SerialConfig copyWith({
    Object? selectedPort = _absent,
    Object? connectingPort = _absent,
    bool? refreshPending,
    bool? recordingPending,
  }) {
    return SerialConfig(
      selectedPort: identical(selectedPort, _absent)
          ? this.selectedPort
          : selectedPort as String?,
      connectingPort: identical(connectingPort, _absent)
          ? this.connectingPort
          : connectingPort as String?,
      refreshPending: refreshPending ?? this.refreshPending,
      recordingPending: recordingPending ?? this.recordingPending,
    );
  }
}

final serialConfigProvider =
    NotifierProvider<SerialConfigNotifier, SerialConfig>(
      SerialConfigNotifier.new,
    );

/// Manages the pending serial config and dispatches commands to the worker.
class SerialConfigNotifier extends Notifier<SerialConfig> {
  /// Give up waiting for the worker this long after a connect attempt
  /// (success/failure normally answers in well under a second; a stuck
  /// isolate must not pin the pill on "connecting" forever).
  static const connectTimeout = Duration(seconds: 10);

  @override
  SerialConfig build() => const SerialConfig();

  void setPort(String? port) {
    if (ref.read(currentLaunchSiteProvider) == null) return;
    // The mock simulator ports are dev-only: ignore them in release builds
    // (the picker never offers them there).
    if (port != null && !kDebugMode && SerialService.isMockPortName(port)) {
      return;
    }
    state = state.copyWith(selectedPort: port);
  }

  Future<void> connect() async {
    if (ref.read(replayProvider).isActive) return;
    final port = state.selectedPort;
    if (port == null || state.connectingPort != null) return;
    final worker = ref.read(serialWorkerProvider);
    final status = worker.currentStatus;
    if (status.isConnected || status.launch == null) return;
    state = state.copyWith(connectingPort: port);
    try {
      await worker.request(
        ConnectCommand(
          port,
          connectorId: status.connectorId,
          requiresFlight: true,
        ),
      );
    } catch (_) {
      if (ref.mounted) {
        ref.errorToast(
          'Could not confirm connection to $port — check the cable and retry.',
          title: 'Serial error',
        );
      }
    } finally {
      if (ref.mounted) state = state.copyWith(connectingPort: null);
    }
  }

  Future<bool> enableFlight({LaunchSite? launchSite, String? connector}) async {
    final site = launchSite ?? ref.read(currentLaunchSiteProvider);
    if (site == null || ref.read(replayProvider).isActive) return false;
    try {
      final connectorId =
          connector ?? (await ref.read(activeConnectorIdProvider.future));
      if (connectorId == null ||
          !ref.mounted ||
          ref.read(replayProvider).isActive) {
        return false;
      }
      final status = await ref
          .read(serialWorkerProvider)
          .request(
            EnableFlightCommand(
              connectorId,
              LaunchRef(
                latitude: site.latitude,
                longitude: site.longitude,
                mslM: site.altitudeMsl,
                name: site.name,
              ),
            ),
          );
      if (!ref.mounted ||
          status.launch == null ||
          status.connectorId != connectorId) {
        return false;
      }
      if (connector != null) {
        await ref.read(activeConnectorIdProvider.notifier).set(connector);
      }
      if (launchSite != null && ref.mounted) {
        await ref.read(launchSiteProvider.notifier).select(launchSite);
      }
      return true;
    } catch (_) {
      if (ref.mounted) ref.errorToast('Could not enable flight — retry.');
      return false;
    }
  }

  Future<bool> clearFlightSetup() async {
    final worker = ref.read(serialWorkerProvider);
    if (state.recordingPending || state.connectingPort != null) {
      return false;
    }
    try {
      final status = await worker.request(const ClearFlightSetupCommand());
      if (!ref.mounted || status.launch != null) return false;
      FlightReset.clearFlightRef(ref);
      return true;
    } catch (_) {
      if (ref.mounted) {
        ref.errorToast('Could not clear the flight setup — retry.');
      }
      return false;
    }
  }

  /// Consumes the pending rescan acknowledgment after toasting it.
  void consumeRefresh() {
    if (!state.refreshPending) return;
    state = state.copyWith(refreshPending: false);
  }

  Future<void> setConnector(String id) async {
    if (!isKnownConnectorId(id) || ref.read(replayProvider).isActive) return;
    final status = ref.read(serialStatusProvider).value;
    if (status?.launch != null ||
        status?.isRecording == true ||
        state.connectingPort != null ||
        state.recordingPending) {
      return;
    }
    await ref.read(activeConnectorIdProvider.notifier).set(id);
  }

  void disconnect() {
    ref.read(serialWorkerProvider).send(const DisconnectCommand());
  }

  Future<List<String>> scanPorts() async {
    final ports = await ref.read(serialWorkerProvider).scanPorts();
    return kDebugMode
        ? ports
        : ports.where((port) => !SerialService.isMockPortName(port)).toList();
  }

  /// Asks the worker to re-scan and push an updated port list.
  ///
  /// The fresh list is acknowledged with a "Ports refreshed" toast (see
  /// [SerialToastBridge]).
  void refreshPorts() {
    if (ref.read(currentLaunchSiteProvider) == null) return;
    state = state.copyWith(refreshPending: true);
    ref.read(serialWorkerProvider).send(const ListPortsCommand());
  }

  /// Starts a recording session with an auto-generated timestamp file in the documents recordings folder.
  Future<void> startRecording() async {
    if (ref.read(currentLaunchSiteProvider) == null ||
        ref.read(serialStatusProvider).value?.isConnected != true ||
        ref.read(serialStatusProvider).value?.launch == null) {
      return;
    }
    if (state.recordingPending ||
        ref.read(serialStatusProvider).value?.isRecording == true) {
      return;
    }
    state = state.copyWith(recordingPending: true);
    try {
      await RecordingService.startRecording(ref);
    } catch (e) {
      if (!ref.mounted) return;
      ref.errorToast(
        'Could not start recording: $e — check the folder and retry.',
      );
    } finally {
      if (ref.mounted) state = state.copyWith(recordingPending: false);
    }
  }

  /// Stops the active recording session.
  void stopRecording() => RecordingService.stopRecording(ref);

  /// Transmits raw [bytes] to the rocket over the active connection.
  ///
  /// Used by the data-driven control panel and the FSM state chips;
  /// [source] files the attempt's origin in the command log. Returns
  /// whether the command was dispatched at all. Blocked attempts (not
  /// connected) are filed as failed immediately; dispatched attempts are
  /// filed by the worker's [CommandResultEvent] with their true outcome.
  bool sendBytes(
    List<int> bytes, {
    CommandSource source = CommandSource.unknown,
  }) {
    ref.read(commandLogProvider);
    final status = ref.read(serialStatusProvider).value;
    if (ref.read(replayProvider).isActive ||
        status?.isConnected != true ||
        ref.read(currentLaunchSiteProvider) == null) {
      ref
          .read(commandLogProvider.notifier)
          .add(
            SentCommand(
              tsUs: DateTime.now().microsecondsSinceEpoch,
              bytes: Uint8List.fromList(bytes),
              status: CommandStatus.failed,
              source: source,
            ),
          );
      return false;
    }
    ref
        .read(serialWorkerProvider)
        .send(
          SendBytesCommand(Uint8List.fromList(bytes), source: source.index),
        );
    return true;
  }
}
