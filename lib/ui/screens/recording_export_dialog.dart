import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/recording_export.dart';
import '../../session/feedback.dart';
import '../../state/recording_provider.dart';
import '../../state/toast_store.dart';
import 'recording_info.dart';

class RecordingExportDialog extends ConsumerStatefulWidget {
  final RecordingInfo info;

  const RecordingExportDialog({super.key, required this.info});

  @override
  ConsumerState<RecordingExportDialog> createState() =>
      _RecordingExportDialogState();
}

class _RecordingExportDialogState extends ConsumerState<RecordingExportDialog> {
  RecordingExportFormat _format = RecordingExportFormat.csv;
  bool _saving = false;
  String? _error;

  Future<void> _export() async {
    final info = widget.info;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final directory = info.isBundled
          ? await ref.read(recordingsDirectoryProvider.future)
          : info.directory;
      if (!mounted) return;
      final name = info.name.replaceFirst(
        RegExp(r'\.bin$', caseSensitive: false),
        '',
      );
      final destination = switch (_format) {
        RecordingExportFormat.csv => (await getSaveLocation(
          initialDirectory: directory,
          suggestedName: '$name.csv',
          acceptedTypeGroups: const [
            XTypeGroup(label: 'CSV', extensions: ['csv']),
          ],
        ))?.path,
        RecordingExportFormat.graphs => await getDirectoryPath(
          initialDirectory: directory,
          confirmButtonText: 'Export here',
        ),
      };
      if (!mounted) return;
      if (destination == null) {
        setState(() => _saving = false);
        return;
      }
      final path = await RecordingExport.save(
        recording: info.revision,
        destinationPath: destination,
        name: name,
        format: _format,
      );
      if (!mounted) return;
      final directoryPath = _format == RecordingExportFormat.csv
          ? File(path).parent.path
          : path;
      final toasts = ref.read(toastStoreProvider.notifier);
      ref.successToast(
        'Saved to $path',
        actionLabel: 'Open folder',
        onAction: () async {
          try {
            await RecordingService.openFolder(directoryPath);
          } catch (_) {
            AppFeedback.push(
              toasts,
              'Could not open the export folder.',
              severity: ToastSeverity.error,
            );
          }
        },
      );
      Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error is FormatException
            ? 'The recording contains no decodable packets.'
            : 'Could not write the export. Check the destination folder.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      title: const Text('Export recording'),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<RecordingExportFormat>(
              segments: const [
                ButtonSegment(
                  value: RecordingExportFormat.csv,
                  label: Text('CSV'),
                ),
                ButtonSegment(
                  value: RecordingExportFormat.graphs,
                  label: Text('Graphs'),
                ),
              ],
              selected: {_format},
              onSelectionChanged: _saving
                  ? null
                  : (selection) => setState(() => _format = selection.single),
            ),
            if (_error case final error?) ...[
              const SizedBox(height: 12),
              Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _export,
          child: Text(_saving ? 'Exporting…' : 'Export'),
        ),
      ],
    ),
  );
}
