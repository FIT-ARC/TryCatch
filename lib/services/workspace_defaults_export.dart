import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kDebugMode;

/// Invokes validated developer tooling from an explicitly opened checkout.
Future<String?> exportWorkspaceDefaults(Map<String, dynamic> json) async {
  if (!kDebugMode) return 'Workspace export is available only in debug builds.';
  final root = Directory.current;
  final script = File('${root.path}/tool/workspace_codegen.dart');
  final target = File('${root.path}/lib/state/default_layouts.dart');
  if (!await script.exists() || !await target.exists()) {
    return 'Start the debug app from the repository root and retry.';
  }
  final temporary = await Directory.systemTemp.createTemp('trycatch_defaults_');
  try {
    final input = File('${temporary.path}/workspace.json');
    await input.writeAsString(jsonEncode(json));
    final dart = await _workspaceDart(root);
    if (dart == null) {
      return 'Dart SDK not found. Add Flutter to PATH and retry.';
    }
    final result = await Process.run(dart, [
      script.path,
      input.path,
      target.path,
    ]);
    if (result.exitCode != 0) {
      return 'Generation failed: ${result.stdout}${result.stderr}';
    }
    return null;
  } catch (error) {
    return 'Could not run the workspace generator: $error';
  } finally {
    await temporary.delete(recursive: true);
  }
}

Future<String?> _workspaceDart(Directory root) async {
  if (!Platform.isWindows) return 'dart';
  final config = File(
    '${root.path}/windows/flutter/ephemeral/generated_config.cmake',
  );
  final generated = await config.exists() ? await config.readAsString() : '';
  final configured = RegExp(r'file\(TO_CMAKE_PATH "([^"]+)" FLUTTER_ROOT\)')
      .firstMatch(generated)
      ?.group(1);
  final flutterRoot = configured?.replaceAll(r'\', r'');
  for (final directory in [
    if (flutterRoot != null) '$flutterRoot/bin/cache/dart-sdk/bin',
    if (Platform.environment['FLUTTER_ROOT'] case final sdk?)
      '$sdk/bin/cache/dart-sdk/bin',
    ...?Platform.environment['PATH']?.split(';'),
  ]) {
    final path = directory.trim().replaceAll('"', '');
    if (path.isEmpty) continue;
    for (final candidate in [
      '$path/dart.exe',
      '$path/cache/dart-sdk/bin/dart.exe',
    ]) {
      final executable = File(candidate);
      if (await executable.exists()) return executable.absolute.path;
    }
  }
  return null;
}
