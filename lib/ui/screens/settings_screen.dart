import '../../state/theme_mode_provider.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/app_colors.dart';
import '../../session/feedback.dart';
import '../../session/flight_reset.dart';
import '../components/copy_button.dart';
import '../components/live_output_card.dart';
import '../components/launch_site_dialog.dart';
import '../tiles/shared/map_tiles.dart';
import '../../core/format.dart';
import '../../state/launch_site_store.dart';
import '../../state/connector_provider.dart';
import '../../state/replay_controller.dart';
import '../../state/telemetry_provider.dart';
import '../../state/telemetry_store.dart';
import '../components/flight_config_dialog.dart';

final _mapCoverageProvider =
    NotifierProvider<_MapCoverage, List<SiteCacheCoverage>>(_MapCoverage.new);

class _MapCoverage extends Notifier<List<SiteCacheCoverage>> {
  @override
  List<SiteCacheCoverage> build() => const [];

  void update(List<SiteCacheCoverage> coverage) => state = coverage;
}

/// Settings groups share a flat layout with section dividers.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _loadingCoverage = false;
  bool _downloading = false;
  int _done = 0;
  int _total = 0;
  String? _notice;
  Timer? _noticeTimer;

  /// Clears the flight buffers via FlightReset: telemetry, commands,
  /// channel history. Disabled with no data or mid-replay by the caller.
  Future<void> _confirmClearFlight(BuildContext context) {
    return showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Clear packet buffer?'),
        content: const Text(
          'Clears the in-memory buffer of packets, maxima, trends. Does not affect recordings.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.destructive,
            ),
            onPressed: () {
              // Drop focus first: yanking a focused subtree out from under
              // the engine while every tile flips to "waiting" at once.
              FocusManager.instance.primaryFocus?.unfocus();
              FlightReset.clearFlight(ref);
              Navigator.of(dialogContext).pop();
            },
            child: const Text('Clear'),
          ),
        ],
      ),
    );
  }

  /// Deletes a preset, offering undo on the toast.
  Future<void> _deleteSite(LaunchSite preset) async {
    final store = ref.read(launchSiteProvider.notifier);
    final wasSelected =
        ref.read(currentLaunchSiteProvider)?.name == preset.name;
    await store.deletePreset(preset.name);
    ref.successToast(
      'Deleted "${preset.name}".',
      actionLabel: 'Undo',
      onAction: () {
        store.savePreset(preset);
        if (wasSelected) store.select(preset);
      },
    );
  }

  @override
  void dispose() {
    _noticeTimer?.cancel();
    super.dispose();
  }

  Future<void> _refreshCoverage(List<LaunchSite> presets) async {
    if (_loadingCoverage || _downloading) return;
    if (!mounted) return;
    setState(() {
      _loadingCoverage = true;
      _done = 0;
      _total = 0;
    });
    try {
      final coverage = await tileCacheCoverage(
        presets,
        onProgress: (done, total) {
          if (!mounted || (_done == done && _total == total)) return;
          setState(() {
            _done = done;
            _total = total;
          });
        },
      );
      if (!mounted) return;
      ref.read(_mapCoverageProvider.notifier).update(coverage);
    } catch (_) {
      if (!mounted) return;
      _flashNotice('Could not check downloads.');
    } finally {
      if (mounted) setState(() => _loadingCoverage = false);
    }
  }

  void _flashNotice(String message) {
    _noticeTimer?.cancel();
    setState(() => _notice = message);
    _noticeTimer = Timer(const Duration(seconds: 8), () {
      if (!mounted) return;
      setState(() => _notice = null);
    });
  }

  Future<void> _downloadAll(
    List<LaunchSite> presets, {
    required bool refreshStale,
  }) async {
    if (_downloading) return;
    _noticeTimer?.cancel();
    setState(() {
      _downloading = true;
      _done = 0;
      _total = 0;
      _notice = null;
    });
    try {
      final (:fetched, :total) = await precacheLaunchSites(
        presets,
        refreshStale: refreshStale,
        onProgress: (done, total) {
          if (!mounted) return;
          setState(() {
            _done = done;
            _total = total;
          });
        },
      );
      if (!mounted) return;
      // Success needs no extra message — the status below flips to Ready.
      // Only surface failures, inline in the status line.
      if (fetched == 0 && total == 0) {
        _flashNotice('Nothing to download.');
      }
    } catch (_) {
      if (!mounted) return;
      _flashNotice('Download stopped — check connection.');
    } finally {
      if (mounted) setState(() => _downloading = false);
      // Re-read the cache so the always-visible state reflects the download.
      if (mounted) await _refreshCoverage(presets);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(launchSiteProvider);
    final siteState = state.value ?? const LaunchSiteState();

    final replaying = ref.watch(replayProvider.select((s) => s.isActive));
    // Clearing mid-replay would corrupt the replay state.
    final hasData = ref.watch(
      telemetryStoreProvider.select((s) => s.packetCount > 0),
    );
    final retainedSeconds = ref.watch(
      telemetryStoreProvider.select((state) {
        final history = state.history;
        return history.isEmpty
            ? null
            : (history.newest(0).receivedAtMs -
                      history.oldest(0).receivedAtMs) ~/
                  1000;
      }),
    );
    final canClear = hasData && !replaying;

    // The scrollbar sits at the screen edge; the column + side padding
    // live inside it.
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: AppDimens.pagePadding),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppDimens.pagePadding,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 24,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.card,
                    borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '{TryCatch}',
                        style: TextStyle(
                          fontSize: 32,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Ground station for model rocket telemetry',
                        style: _Type.secondary,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                _Section(
                  title: 'PACKET BUFFERS',
                  action: TextButton.icon(
                    onPressed: canClear
                        ? () => _confirmClearFlight(context)
                        : null,
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.destructive,
                    ),
                    icon: const Icon(Icons.delete_outline, size: 16),
                    label: const Text('Clear'),
                  ),
                  child: Text(
                    retainedSeconds == null
                        ? 'No packets buffered'
                        : retainedSeconds < 1
                        ? 'Currently holds less than 1 second'
                        : 'Currently holds the last $retainedSeconds ${retainedSeconds == 1 ? 'second' : 'seconds'}',
                    style: _Type.secondary,
                  ),
                ),
                const _SectionDivider(),
                _flightSetupSection(),
                const _SectionDivider(),
                _launchSiteSection(siteState),
                const _SectionDivider(),
                _offlineMapsSection(siteState),
                const _SectionDivider(),
                _liveSharingSection(),
                const _SectionDivider(),
                _displaySection(),
                // Bottom breathing room so the last section clears the
                // window edge.
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _flightSetupSection() {
    final replaying = ref.watch(
      replayProvider.select((state) => state.isActive),
    );
    final pending = ref.watch(
      serialConfigProvider.select(
        (state) => state.connectingPort != null || state.recordingPending,
      ),
    );
    return _Section(
      title: 'FLIGHT CONFIG',
      action: TextButton.icon(
        onPressed: replaying || pending
            ? null
            : () => showFlightConfigDialog(context),
        icon: const Icon(Icons.edit_outlined, size: 16),
        label: const Text('Edit flight config'),
      ),
      child: Text(
        '${ref.watch(activeConnectorProvider).displayName} · ${ref.watch(currentLaunchSiteProvider)?.name ?? 'No launch site selected'}',
        style: _Type.secondary,
      ),
    );
  }

  Widget _launchSiteSection(LaunchSiteState siteState) {
    return _Section(
      title: 'LAUNCH SITES',
      action: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextButton.icon(
            onPressed: () => showAddSiteDialog(context),
            icon: const Icon(Icons.add, size: 16),
            label: const Text('Add'),
          ),
          const SizedBox(width: 6),
          TextButton.icon(
            onPressed: () => showImportSiteDialog(context),
            icon: const Icon(Icons.download_outlined, size: 16),
            label: const Text('Import'),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final preset in siteState.presets) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(preset.name, style: _Type.itemTitle),
              subtitle: Text(
                '${formatLatLon(preset.latitude, preset.longitude)} · ${preset.altitudeMsl.toStringAsFixed(0)} m MSL',
                style: _Type.secondary,
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CopyButton(text: preset.toShareString(), iconOnly: true),
                  if (!isMockLaunchSite(preset)) ...[
                    _RowAction(
                      tooltip: 'Edit site',
                      icon: Icons.edit_outlined,
                      onTap: () => showEditSiteDialog(context, preset),
                    ),
                    _RowAction(
                      tooltip: 'Remove site',
                      icon: Icons.delete_outline,
                      onTap: () => _deleteSite(preset),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 6),
          ],
          if (siteState.presets.isEmpty) const Text('No saved launch sites.'),
        ],
      ),
    );
  }

  Widget _offlineMapsSection(LaunchSiteState siteState) {
    final presets = siteState.presets;
    final coverageBySite = {
      for (final entry in ref.watch(_mapCoverageProvider))
        (entry.site.name, entry.site.latitude, entry.site.longitude): entry,
    };
    final rows = [
      for (final site in presets)
        (
          site: site,
          coverage: coverageBySite[(site.name, site.latitude, site.longitude)],
        ),
    ];
    final hasStale = rows.any((row) => (row.coverage?.stale ?? 0) > 0);
    final busy = _downloading || _loadingCoverage;
    final progress = _total > 0 ? (_done / _total).clamp(0.0, 1.0) : null;
    return _Section(
      title: 'OFFLINE MAPS',
      action: TextButton.icon(
        onPressed: busy || presets.isEmpty
            ? null
            : () => _downloadAll(presets, refreshStale: hasStale),
        icon: const Icon(Icons.download_outlined, size: 16),
        label: Text(
          hasStale ? 'Download updated maps' : 'Download offline maps',
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final row in rows)
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(row.site.name, style: _Type.itemTitle),
              trailing: switch (row.coverage) {
                final coverage? when coverage.unavailable > 0 => Tooltip(
                  message: '${coverage.unavailable} unavailable from provider',
                  child: _coverageLabel(coverage),
                ),
                _ => _coverageLabel(row.coverage),
              },
            ),
          if (presets.isEmpty)
            Text(
              'Add a launch site to download offline maps.',
              style: _Type.secondary,
            ),
          if (_notice != null) Text(_notice!, style: _Type.secondary),
          if (presets.isNotEmpty)
            _CacheMeter(
              coverage: rows.map((row) => row.coverage).nonNulls,
              onCheck: !busy && rows.any((row) => row.coverage == null)
                  ? () => _refreshCoverage(presets)
                  : null,
              activity: _downloading
                  ? 'Downloading'
                  : _loadingCoverage
                  ? 'Checking'
                  : null,
              progress: progress,
            ),
        ],
      ),
    );
  }

  Widget _coverageLabel(SiteCacheCoverage? coverage) {
    if (coverage == null) {
      return Text('Unchecked', style: _Type.secondary);
    }
    final (:cached, :total, :stale, site: _, unavailable: _) = coverage;
    if (total == 0) return Text('Unavailable', style: _Type.secondary);

    final parts = [
      if (cached > stale) (cached - stale, 'up to date', AppColors.success),
      if (stale > 0) (stale, 'expired', AppColors.warning),
      if (total > cached)
        (total - cached, 'missing', AppColors.mutedForeground),
    ];
    return Text.rich(
      TextSpan(
        children: [
          for (final (index, (count, label, color)) in parts.indexed) ...[
            if (index > 0) const TextSpan(text: ' · '),
            TextSpan(text: '$count $label', style: _Type.status(color)),
          ],
        ],
      ),
      style: _Type.secondary,
      textAlign: TextAlign.end,
    );
  }

  Widget _liveSharingSection() {
    return const _Section(title: 'LIVE SHARING', child: LiveSharingControls());
  }

  Widget _displaySection() {
    return _Section(
      title: 'DISPLAY',
      child: ValueListenableBuilder<bool>(
        valueListenable: AppThemeMode.instance,
        builder: (_, isDark, _) => SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Dark mode', style: _Type.itemTitle),
          value: isDark,
          onChanged: (v) => ref.read(themeModeProvider.notifier).setDark(v),
        ),
      ),
    );
  }
}

class _CacheMeter extends StatelessWidget {
  final Iterable<SiteCacheCoverage> coverage;
  final VoidCallback? onCheck;
  final String? activity;
  final double? progress;

  const _CacheMeter({
    required this.coverage,
    required this.onCheck,
    required this.activity,
    required this.progress,
  });

  @override
  Widget build(BuildContext context) {
    var fresh = 0;
    var expired = 0;
    var missing = 0;
    for (final entry in coverage) {
      fresh += entry.cached - entry.stale;
      expired += entry.stale;
      missing += entry.total - entry.cached;
    }
    final activity = this.activity;
    final percent = progress == null ? null : (progress! * 100).round();
    return Column(
      children: [
        SizedBox(
          height: 32,
          child: Stack(
            alignment: Alignment.center,
            children: [
              SizedBox(
                height: 6,
                width: double.infinity,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: activity != null
                      ? LinearProgressIndicator(
                          value: progress,
                          semanticsLabel: activity,
                          semanticsValue: percent == null ? null : '$percent%',
                          backgroundColor: AppColors.muted,
                          color: AppColors.info,
                        )
                      : Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (onCheck == null && fresh > 0)
                              Expanded(
                                flex: fresh,
                                child: ColoredBox(color: AppColors.success),
                              ),
                            if (onCheck == null && expired > 0)
                              Expanded(
                                flex: expired,
                                child: ColoredBox(color: AppColors.warning),
                              ),
                            if (onCheck != null ||
                                missing > 0 ||
                                fresh + expired == 0)
                              Expanded(
                                flex: missing > 0 ? missing : 1,
                                child: ColoredBox(color: AppColors.muted),
                              ),
                          ],
                        ),
                ),
              ),
              if (onCheck case final check?)
                TextButton.icon(
                  onPressed: check,
                  style: TextButton.styleFrom(
                    backgroundColor: AppColors.background,
                  ),
                  icon: const Icon(Icons.fact_check_outlined, size: 16),
                  label: const Text('Check'),
                ),
            ],
          ),
        ),
        if (activity != null)
          Text(
            percent == null
                ? '$activity offline maps…'
                : '$activity offline maps · $percent%',
            style: _Type.secondary,
          )
        else if (onCheck != null)
          const SizedBox(height: 18)
        else
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 16,
            runSpacing: 4,
            children: [
              for (final (label, color) in [
                ('Up to date', AppColors.success),
                ('Expired', AppColors.warning),
                ('Not cached', AppColors.muted),
              ])
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.circle, size: 8, color: color),
                    const SizedBox(width: 6),
                    Text(label, style: _Type.secondary),
                  ],
                ),
            ],
          ),
      ],
    );
  }
}

/// Shared type voices for the settings page: one item title, one
/// secondary line, one mono status readout. Every section uses these so
/// the page reads as one surface instead of a mix of sizes.
abstract final class _Type {
  static const itemTitle = TextStyle(fontSize: 13, fontWeight: FontWeight.w600);

  static TextStyle get secondary =>
      TextStyle(fontSize: 12.5, color: AppColors.mutedForeground);

  static TextStyle status(Color color) => AppText.mono.copyWith(
    fontSize: 11,
    fontWeight: FontWeight.w600,
    color: color,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}

/// Shared section heading, optional action, and content.
class _Section extends StatelessWidget {
  final String title;
  final Widget? child;
  final Widget? action;

  const _Section({required this.title, this.child, this.action});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: AppText.microLabel.copyWith(letterSpacing: 1.1),
                ),
              ),
              if (action case final button?)
                TextButtonTheme(
                  data: TextButtonThemeData(
                    style:
                        (Theme.of(context).textButtonTheme.style ??
                                const ButtonStyle())
                            .copyWith(
                              padding: const WidgetStatePropertyAll(
                                EdgeInsets.symmetric(horizontal: 8),
                              ),
                              minimumSize: const WidgetStatePropertyAll(
                                Size(0, 30),
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                  ),
                  child: button,
                ),
            ],
          ),
          if (child != null) ...[const SizedBox(height: 8), child!],
        ],
      ),
    );
  }
}

/// Hairline splitting one flat section from the next.
class _SectionDivider extends StatelessWidget {
  const _SectionDivider();

  @override
  Widget build(BuildContext context) {
    return Divider(height: 1, thickness: 1, color: AppColors.border);
  }
}

/// Small action for a launch-site row.
class _RowAction extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final VoidCallback? onTap;

  const _RowAction({
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onTap,
      tooltip: tooltip,
      icon: Icon(icon, size: 17),
      color: AppColors.mutedForeground,
      style: IconButton.styleFrom(
        minimumSize: const Size(28, 28),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
    );
  }
}
