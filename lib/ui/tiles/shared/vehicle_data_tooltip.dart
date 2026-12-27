import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';

import '../../../core/mission_health.dart';
import '../../../state/mission_store.dart';
import '../../../state/replay_controller.dart';

/// Shows the vehicle and age of a displayed sample. Combined readouts use
/// the oldest available input, so a newer packet cannot mask a stale input.
class VehicleDataTooltip extends ConsumerWidget {
  final Vehicle vehicle;
  final Set<TelemetryField> fields;
  final int? sampleMs;
  final Widget child;

  const VehicleDataTooltip({
    super.key,
    required this.vehicle,
    this.fields = const {},
    this.sampleMs,
    required this.child,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final replaying = ref.watch(
      replayProvider.select((state) => state.isActive),
    );
    if (replaying) {
      return Tooltip(message: vehicle.node.name, child: child);
    }
    return Tooltip(
      richMessage: WidgetSpan(
        child: _FreshnessLabel(
          vehicle: vehicle,
          fields: fields,
          sampleMs: sampleMs,
        ),
      ),
      child: child,
    );
  }
}

class _FreshnessLabel extends ConsumerStatefulWidget {
  final Vehicle vehicle;
  final Set<TelemetryField> fields;
  final int? sampleMs;

  const _FreshnessLabel({
    required this.vehicle,
    required this.fields,
    required this.sampleMs,
  });

  @override
  ConsumerState<_FreshnessLabel> createState() => _FreshnessLabelState();
}

class _FreshnessLabelState extends ConsumerState<_FreshnessLabel> {
  late final Timer _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    int? timestamp = widget.sampleMs;
    if (widget.fields.isNotEmpty) {
      ref.watch(missionStoreProvider);
      final store = ref.read(missionStoreProvider.notifier);
      for (final field in widget.fields) {
        final sample = store.builtIn((
          vehicleId: widget.vehicle.id,
          property: field,
        )).lastOrNull;
        if (sample != null &&
            (timestamp == null || sample.receivedAtMs < timestamp)) {
          timestamp = sample.receivedAtMs;
        }
      }
    }
    final age = timestamp == null ? null : nowMs - timestamp;
    return Text(
      '${widget.vehicle.node.name} · ${dataStalenessLabel(age)}',
      style:
          TooltipTheme.of(context).textStyle ??
          TextStyle(color: Theme.of(context).colorScheme.onInverseSurface),
    );
  }
}
