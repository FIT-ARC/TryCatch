import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:serial/serial.dart';

import '../foundation/store.dart';
import '../services/prefs_keys.dart';
import 'replay_controller.dart';
import 'telemetry_provider.dart';

/// Stable id of the active telemetry connector (e.g. `'mock'`).
///
/// Persisted in [SharedPreferences]; unknown stored ids fall back to
/// [defaultConnectorId]. The settings toggle writes through [ConnectorIdStore.set];
/// replay resolves its own connector independently.
final activeConnectorIdProvider =
    AsyncNotifierProvider<ConnectorIdStore, String>(ConnectorIdStore.new);

/// The active [TelemetryConnector], resolved from [activeConnectorIdProvider].
///
/// Every connector-driven surface (FSM tile, control panel, command log,
/// flight events, capability gates) watches this: switching connectors
/// re-resolves states/commands/events/capabilities across the UI.
final activeConnectorProvider = Provider<TelemetryConnector>((ref) {
  final replayId = ref.watch(
    replayProvider.select(
      (state) => state.isActive && !state.isLoading && state.errorMsg == null
          ? state.connectorId
          : null,
    ),
  );
  if (replayId != null) return connectorById(replayId) ?? mockConnector;
  final flightId = ref.watch(
    serialStatusProvider.select(
      (status) =>
          status.value?.launch != null ? status.value?.connectorId : null,
    ),
  );
  final id =
      flightId ??
      ref.watch(activeConnectorIdProvider).value ??
      defaultVisibleConnectorId;
  return connectorById(id) ?? mockConnector;
});

class ConnectorIdStore extends PersistedStore<String> {
  @override
  String get prefsKey => PrefsKeys.connectorId;

  @override
  String get defaults => defaultVisibleConnectorId;

  @override
  String encode(String state) => state;

  @override
  String decode(String raw) {
    if (!isKnownConnectorId(raw)) throw const FormatException('unknown id');
    // The MOCK and Brno connectors are dev-only: a release build that
    // inherits a persisted dev choice falls back to the visible default.
    if (!kDebugMode && isDevOnlyConnectorId(raw)) {
      return defaultVisibleConnectorId;
    }
    return raw;
  }

  @override
  Future<String> build() => loadPersisted();

  Future<void> set(String id) async {
    if (!isKnownConnectorId(id) || (!kDebugMode && isDevOnlyConnectorId(id))) {
      return;
    }
    await future;
    if (ref.mounted) await save(id);
  }
}
