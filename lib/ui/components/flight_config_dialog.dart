import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';

import '../../state/connector_provider.dart';
import '../../state/launch_site_store.dart';
import '../../state/telemetry_provider.dart';
import '../screens/router.dart';
import '../../theme/app_colors.dart';

Future<void> showFlightConfigDialog(BuildContext context) => showDialog<void>(
  context: context,
  builder: (_) => const _FlightConfigDialog(),
);

class _FlightConfigDialog extends ConsumerStatefulWidget {
  const _FlightConfigDialog();

  @override
  ConsumerState<_FlightConfigDialog> createState() =>
      _FlightConfigDialogState();
}

class _FlightConfigDialogState extends ConsumerState<_FlightConfigDialog> {
  String? _connectorId;
  LaunchSite? _site;
  bool _saving = false;

  Future<void> _apply(String connector, LaunchSite site) async {
    setState(() => _saving = true);
    try {
      final status = ref.read(serialStatusProvider).value;
      if (status?.isConnected == true || status?.isRecording == true) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Change flight config?'),
            content: const Text(
              'This stops any recording, disconnects the serial link, and clears live flight buffers.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Change config'),
              ),
            ],
          ),
        );
        if (!mounted || confirmed != true) return;
      }

      final serial = ref.read(serialConfigProvider.notifier);
      if (status?.launch != null ||
          status?.isConnected == true ||
          status?.isRecording == true) {
        if (!await serial.clearFlightSetup() || !mounted) return;
      }
      final enabled = await serial.enableFlight(
        launchSite: site,
        connector: connector,
      );
      if (mounted && enabled) Navigator.pop(context);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeConnector = ref.watch(activeConnectorProvider).id;
    final activeSite = ref.watch(currentLaunchSiteProvider);
    final presets =
        ref.watch(launchSiteProvider).value?.presets ?? const <LaunchSite>[];
    final sitesByName = <String, LaunchSite>{
      for (final preset in presets) preset.name: preset,
    };
    if (activeSite != null) {
      sitesByName.putIfAbsent(activeSite.name, () => activeSite);
    }
    final sites = sitesByName.values;
    final connector = _connectorId ?? activeConnector;
    final siteName = _site?.name ?? activeSite?.name;
    final site = sitesByName[siteName];

    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        title: Row(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Padding(
                padding: const EdgeInsets.all(9),
                child: Icon(Icons.tune, color: AppColors.primary, size: 19),
              ),
            ),
            const SizedBox(width: 12),
            const Expanded(child: Text('Flight config')),
          ],
        ),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ConfigChoices(
                label: 'Connector',
                selected: connector,
                options: {
                  for (final item in visibleConnectors)
                    item.id: item.displayName,
                },
                onChanged: _saving
                    ? null
                    : (value) => setState(() => _connectorId = value),
              ),
              const SizedBox(height: 16),
              _ConfigChoices(
                label: 'Launch site',
                selected: site?.name,
                options: {for (final item in sites) item.name: item.name},
                onChanged: _saving
                    ? null
                    : (value) => setState(() => _site = sitesByName[value]),
              ),
            ],
          ),
        ),
        actions: [
          if (sites.isEmpty)
            TextButton(
              onPressed: () {
                final router = ref.read(appRouterProvider.notifier);
                Navigator.pop(context);
                router.go(AppScreen.settings);
              },
              child: const Text('Manage launch sites'),
            ),
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed:
                _saving ||
                    site == null ||
                    !visibleConnectors.any((item) => item.id == connector)
                ? null
                : () => _apply(connector, site),
            child: const Text('Save config'),
          ),
        ],
      ),
    );
  }
}

class _ConfigChoices extends StatelessWidget {
  final String label;
  final String? selected;
  final Map<String, String> options;
  final ValueChanged<String?>? onChanged;

  const _ConfigChoices({
    required this.label,
    required this.selected,
    required this.options,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return RadioGroup<String>(
      groupValue: selected,
      onChanged: (value) => onChanged?.call(value),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: AppText.microLabel),
          const SizedBox(height: 6),
          if (options.isEmpty)
            Text(
              'No saved launch sites',
              style: TextStyle(color: AppColors.mutedForeground),
            ),
          for (final option in options.entries)
            RadioListTile<String>(
              value: option.key,
              enabled: onChanged != null,
              selected: selected == option.key,
              selectedTileColor: AppColors.primary.withValues(alpha: 0.08),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
              ),
              dense: true,
              visualDensity: VisualDensity.compact,
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              title: Text(
                option.value,
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
