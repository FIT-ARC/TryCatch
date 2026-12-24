import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/mission_health.dart';
import '../../state/mission_store.dart';
import '../../state/connector_provider.dart';
import '../../state/channel_health_provider.dart';
import '../../state/telemetry_provider.dart';
import '../../core/app_config.dart';
import '../../theme/app_colors.dart';
import '../screens/router.dart';

/// Live telemetry freshness, reception rate and unidentified traffic.
class LinkStatsButton extends ConsumerStatefulWidget {
  static const double width = AppConfig.topBarChipWidth;

  const LinkStatsButton({super.key});

  @override
  ConsumerState<LinkStatsButton> createState() => _LinkStatsButtonState();
}

Color linkStateColor({required int recent, required int total}) {
  if (recent == 0) return AppColors.destructive;
  return recent == total ? AppColors.success : AppColors.warning;
}

class _LinkStatsButtonState extends ConsumerState<LinkStatsButton> {
  Timer? _uiTimer;

  @override
  void initState() {
    super.initState();
    // 10 Hz repaint: the "N s ago" age reads cleanly while stale.
    _uiTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _uiTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(missionStoreProvider);
    final packets = ref.read(missionStoreProvider.notifier).receptions;
    final mission = ref.watch(activeConnectorProvider).mission;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    ref.watch(linkStatsStreamProvider);
    ref.watch(channelHealthProvider);
    final unknown = ref
        .read(channelHealthProvider.notifier)
        .unidentifiedBytesAt(nowMs);
    final health = MissionHealth(packets, mission, nowMs, includeTrace: false);
    final totalProperties = mission.vehicles.fold<int>(
      0,
      (total, vehicle) =>
          total + vehicle.properties.length + vehicle.customProperties.length,
    );
    final recent = health.updatedAt.values
        .where((timestamp) => nowMs - timestamp <= 2000)
        .length;
    final stateColor = linkStateColor(recent: recent, total: totalProperties);
    final lastData = health.lastDataAt;
    final hasData = lastData != null;
    final ratePart = lastData == null
        ? 'no data'
        : nowMs - lastData <= 2000
        ? '${health.dataPacketsPerSecond.toStringAsFixed(1)} pkt/s'
        : '${(nowMs - lastData) ~/ 1000} s ago';
    final channelPart = '$unknown B';
    const tip = 'Open channel health';
    final textColor = Color.lerp(stateColor, AppColors.foreground, 0.2)!;

    return SizedBox(
      width: LinkStatsButton.width,
      height: 32,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Tooltip(
          message: tip,
          mouseCursor: SystemMouseCursors.click,
          child: Material(
            color: AppColors.fixedTransparent,
            borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
            child: InkWell(
              borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
              mouseCursor: SystemMouseCursors.click,
              onTap: () =>
                  ref.read(appRouterProvider.notifier).go(AppScreen.monitor),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: stateColor.withValues(alpha: hasData ? 0.12 : 0.06),
                  borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
                  border: Border.all(
                    color: stateColor.withValues(alpha: hasData ? 0.5 : 0.3),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.max,
                  children: [
                    Expanded(
                      child: Text(
                        ratePart,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: AppText.mono.copyWith(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: textColor,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Container(
                        width: 1,
                        height: 14,
                        color: textColor.withValues(alpha: 0.5),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        channelPart,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.left,
                        style: AppText.mono.copyWith(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: textColor,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
