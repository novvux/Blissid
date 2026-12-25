// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/db/app_database.dart';
import 'package:blissid_companion/core/rust/rust_core.dart';
import 'package:blissid_companion/core/settings/companion_settings.dart';
import 'package:blissid_companion/core/sync/adb_bridge.dart';
import 'package:blissid_companion/core/util/app_log.dart';
import 'package:blissid_companion/core/vectors/portable_recommendations.dart';
import 'package:blissid_companion/core/vectors/track_feature_service.dart';
import 'package:blissid_companion/src/rust/frb_generated.dart';
import 'package:path/path.dart' as p;

import 'cli_support.dart';

const _usage = '''
Usage:
  vectors_cli.dart analyze [--library-root <dir>] [--support-dir <dir>]
                           [--force] [--core-lib <path>]
  vectors_cli.dart export  [--out <file>] [--library-root <dir>]
                           [--support-dir <dir>]
                           [--adb-push <dest>] [--device <serial>]

analyze  Computes the 23-dimension Bliss feature vector with blissid-core for
         every library track missing one (or all with --force) and stores it
         in the shared database (`track_features`).
export   Writes a PortableRecommendations JSON (version 1) that the Android
         player imports from Preferences -> Data -> Import portable
         recommendations. Default output: ~/Download/blissid-recommendations.json

--adb-push <dest> pushes the exported JSON to a connected phone with adb
(default destination example: /sdcard/Download).
''';

class _Options {
  String? command;
  String? libraryRoot;
  String? supportDir;
  String? coreLib;
  String? out;
  String? adbPush;
  String? device;
  bool force = false;
}

Future<void> main(List<String> args) async {
  _Options? options;
  try {
    options = _parseArgs(args);
  } on FormatException catch (error) {
    stderr.writeln('${error.message}\n$_usage');
    exitCode = 2;
    return;
  }
  if (options == null) {
    stdout.write(_usage);
    return;
  }
  if (options.command == null) {
    stderr.writeln('Missing command\n$_usage');
    exitCode = 2;
    return;
  }
  await _run(options);
}

_Options? _parseArgs(List<String> args) {
  final options = _Options();
  final positional = <String>[];
  String value(int index, String flag) {
    if (index + 1 >= args.length) {
      throw FormatException('Missing value for $flag');
    }
    return args[index + 1];
  }

  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--library-root':
        options.libraryRoot = value(i, args[i]);
        i++;
      case '--support-dir':
        options.supportDir = value(i, args[i]);
        i++;
      case '--core-lib':
        options.coreLib = value(i, args[i]);
        i++;
      case '--out':
        options.out = value(i, args[i]);
        i++;
      case '--adb-push':
        options.adbPush = value(i, args[i]);
        i++;
      case '--device':
        options.device = value(i, args[i]);
        i++;
      case '--force':
        options.force = true;
      case '--help' || '-h':
        return null;
      default:
        if (args[i].startsWith('-')) {
          throw FormatException('Unknown option ${args[i]}');
        }
        positional.add(args[i]);
    }
  }
  if (positional.isEmpty) return options;
  options.command = positional.first;
  if (!const {'analyze', 'export'}.contains(options.command)) {
    throw FormatException('Unknown command ${options.command}');
  }
  if (positional.length > 1) {
    throw FormatException('Unexpected argument ${positional[1]}');
  }
  return options;
}

String _oneLine(String? value) =>
    (value ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();

Future<void> _run(_Options options) async {
  final supportDir = resolveSupportDirectory(options.supportDir);
  final db = await openCliDatabase(supportDir);
  var rustStarted = false;
  try {
    if (options.command == 'analyze') {
      await _analyze(db, supportDir, options, () => rustStarted = true);
    } else {
      await _export(db, options);
    }
  } on CliUsageException catch (error) {
    stderr.writeln(error.message);
    exitCode = 2;
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 2;
  } on Object catch (error) {
    stderr.writeln('vectors_cli failed: $error');
    exitCode = 1;
  } finally {
    await db.close();
    if (rustStarted) RustLib.dispose();
  }
}

Future<void> _analyze(
  AppDatabase db,
  Directory supportDir,
  _Options options,
  void Function() markRustStarted,
) async {
  final repository = SettingsRepository(db);
  final settings = await repository.load();
  final libraryRoot = (options.libraryRoot ?? settings.libraryRoot).trim();
  if (libraryRoot.isEmpty) {
    throw const CliUsageException(
      '--library-root is required (no library root is saved yet)',
    );
  }
  final corePath = findCoreLibrary(options.coreLib);
  if (corePath == null) {
    throw const CliUsageException(
      'Native core library (libblissid_companion_core.so) not found. '
      'Build the desktop app first (fvm flutter build linux --debug) '
      'or pass --core-lib <path>.',
    );
  }
  final rust = FrbRustCore();
  await rust.initialize(libraryPath: corePath);
  markRustStarted();
  stdout.writeln(
    'db=${databaseFileIn(supportDir).path} core=$corePath '
    'library=$libraryRoot force=${options.force}',
  );
  final service = TrackFeatureService(
    db: db,
    rust: rust,
    settingsRepository: repository,
    log: AppLog(Directory(p.join(supportDir.path, 'logs'))),
  );
  final report = await service.analyzeLibrary(
    force: options.force,
    libraryRoot: libraryRoot,
    onProgress: (progress) {
      final outcome = progress.lastOutcome;
      if (outcome == null) return;
      final error = progress.lastError == null
          ? ''
          : ' error="${_oneLine(progress.lastError)}"';
      stdout.writeln(
        '${outcome.name} video=${progress.lastVideoId} '
        'title="${_oneLine(progress.lastTitle)}"'
        '${outcome == FeatureAnalysisOutcome.analyzed ? ' features=$blissFeatureDimension' : ''}'
        '$error',
      );
    },
  );
  stdout.writeln(
    'analysis_finished total=${report.total} analyzed=${report.analyzed} '
    'skipped=${report.skipped} failed=${report.failed} '
    'missing=${report.missing} engine=$blissEngineVersion',
  );
  if (report.failed > 0) exitCode = 1;
}

Future<void> _export(AppDatabase db, _Options options) async {
  final document = await buildPortableRecommendations(db);
  if (document.tracks.isEmpty) {
    stderr.writeln(
      'No analysed tracks to export. Run "vectors_cli.dart analyze" first.',
    );
    exitCode = 1;
    return;
  }
  final settings = await SettingsRepository(db).load();
  final libraryRoot = options.libraryRoot ?? settings.libraryRoot;
  final outPath =
      options.out ?? defaultPortableExportPath(libraryRoot: libraryRoot);
  final file = await writePortableRecommendations(document, outPath);
  stdout.writeln(
    'exported version=${document.version} tracks=${document.tracks.length} '
    'bytes=${file.lengthSync()} path=${file.path}',
  );
  if (options.adbPush != null && options.adbPush!.trim().isNotEmpty) {
    final bridge = AdbBridge();
    if (!await bridge.isAvailable) {
      throw const CliUsageException('adb is not available on PATH');
    }
    var lastIndex = 0;
    final summary = await bridge.pushPaths(
      localPaths: [file.path],
      remoteDir: options.adbPush!.trim(),
      serial: options.device,
      onProgress: (update) {
        if (update.fileIndex != lastIndex) {
          lastIndex = update.fileIndex;
          stdout.writeln(
            'pushing [${update.fileIndex}/${update.fileCount}] '
            '${update.name} (${update.fileTotal} bytes)',
          );
        }
      },
    );
    stdout.writeln(
      'adb_pushed files=${summary.files.length} bytes=${summary.totalBytes} '
      '-> ${summary.remoteDir}',
    );
  }
}
