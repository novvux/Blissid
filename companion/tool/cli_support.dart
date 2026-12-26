// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/db/app_database.dart';
import 'package:blissid_companion/core/db/database_location.dart';
import 'package:blissid_companion/core/library/library_file_system.dart';
import 'package:blissid_companion/core/library/library_writer.dart';
import 'package:blissid_companion/core/library/path_template.dart';
import 'package:blissid_companion/core/lyrics/lrclib_client.dart';
import 'package:blissid_companion/core/lyrics/lyrics_service.dart';
import 'package:blissid_companion/core/metadata/artwork_service.dart';
import 'package:blissid_companion/core/metadata/metadata_service.dart';
import 'package:blissid_companion/core/metadata/musicbrainz_client.dart';
import 'package:blissid_companion/core/rust/rust_core.dart';
import 'package:blissid_companion/core/settings/companion_settings.dart';
import 'package:blissid_companion/core/util/app_log.dart';
import 'package:blissid_companion/core/util/http_client.dart';
import 'package:blissid_companion/core/util/proxy_client.dart';
import 'package:blissid_companion/core/vectors/track_feature_service.dart';
import 'package:blissid_companion/core/yandex/routing_download_backend.dart';
import 'package:blissid_companion/core/yandex/yandex_download_backend.dart';
import 'package:blissid_companion/core/yandex/yandex_music_client.dart';
import 'package:blissid_companion/core/youtube/download_backend.dart';
import 'package:blissid_companion/core/youtube/download_orchestrator.dart';
import 'package:blissid_companion/core/youtube/import_service.dart';
import 'package:blissid_companion/core/youtube/queue_recovery.dart';
import 'package:blissid_companion/src/rust/frb_generated.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;

/// A user-facing CLI error that should exit with status 2.
class CliUsageException implements Exception {
  const CliUsageException(this.message);

  final String message;

  @override
  String toString() => message;
}

Directory resolveSupportDirectory(String? override) {
  final trimmed = override?.trim() ?? '';
  if (trimmed.isNotEmpty) return Directory(trimmed);
  return defaultSharedDataDirectory();
}

File databaseFileIn(Directory supportDir) =>
    File(p.join(supportDir.path, 'blissid_companion.sqlite'));

Future<AppDatabase> openCliDatabase(Directory supportDir) async {
  await supportDir.create(recursive: true);
  final db = AppDatabase(NativeDatabase(databaseFileIn(supportDir)));
  await QueueRecovery.recover(db);
  return db;
}

String? _scriptProjectRoot() {
  Directory? dir;
  try {
    final script = File.fromUri(Platform.script);
    dir = script.parent;
  } on Object {
    return null;
  }
  while (dir != null) {
    if (File(p.join(dir.path, 'pubspec.yaml')).existsSync()) return dir.path;
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return null;
}

/// Finds `libblissid_companion_core.so` next to a built desktop bundle or in
/// `rust/target`, unless an explicit path was supplied.
String? findCoreLibrary(String? explicit) {
  if (explicit != null && explicit.isNotEmpty) {
    return File(explicit).existsSync() ? File(explicit).absolute.path : null;
  }
  final roots = <String>{Directory.current.path};
  final fromScript = _scriptProjectRoot();
  if (fromScript != null) roots.add(fromScript);
  final candidates = <File>[];
  for (final root in roots) {
    for (final relative in [
      'build/linux/x64/debug/bundle/lib/libblissid_companion_core.so',
      'build/linux/x64/profile/bundle/lib/libblissid_companion_core.so',
      'build/linux/x64/release/bundle/lib/libblissid_companion_core.so',
      'rust/target/x86_64-unknown-linux-gnu/debug/libblissid_companion_core.so',
      'rust/target/x86_64-unknown-linux-gnu/release/libblissid_companion_core.so',
      'rust/target/debug/libblissid_companion_core.so',
      'rust/target/release/libblissid_companion_core.so',
    ]) {
      final candidate = File(p.join(root, relative));
      if (candidate.existsSync()) candidates.add(candidate.absolute);
    }
  }
  // Prefer the newest build so a stale bundled .so from an older revision does
  // not fail the flutter_rust_bridge content-hash check at startup.
  if (candidates.isEmpty) return null;
  candidates.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
  return candidates.first.path;
}

/// Fully wired headless import environment: database, Rust core, HTTP clients,
/// orchestrator and [ImportService]. Shared by `tool/import_cli.dart` and the
/// subscription check in `tool/watch_cli.dart`.
class CliImportSetup {
  CliImportSetup._({
    required this.db,
    required this.supportDir,
    required this.settings,
    required this.settingsRepository,
    required this.rust,
    required this.httpClient,
    required this.backend,
    required this.yandexClient,
    required this.orchestrator,
    required this.importService,
    required this.featureService,
    required this.coreLibraryPath,
  });

  final AppDatabase db;
  final Directory supportDir;
  final CompanionSettings settings;
  final SettingsRepository settingsRepository;
  final FrbRustCore rust;
  final ResilientHttpClient httpClient;
  final DownloadBackend backend;
  final YandexMusicClient yandexClient;
  final DownloadOrchestrator orchestrator;
  final ImportService importService;
  final TrackFeatureService featureService;
  final String coreLibraryPath;

  static Future<CliImportSetup> create({
    required AppDatabase db,
    required Directory supportDir,
    String? coreLib,
    CompanionSettings Function(CompanionSettings settings)? prepareSettings,
    CompanionSettings Function(CompanionSettings settings)? effectiveSettings,
    bool saveSettings = false,
  }) async {
    final repository = SettingsRepository(db);
    var settings = await repository.load();
    if (prepareSettings != null) {
      settings = prepareSettings(settings);
      if (saveSettings) await repository.save(settings);
    }
    // Runtime-only overrides (e.g. --format, --no-lyrics) apply to this CLI
    // run without clobbering the GUI's saved settings in the shared database.
    if (effectiveSettings != null) {
      settings = effectiveSettings(settings);
    }
    if (settings.libraryRoot.trim().isEmpty) {
      throw const CliUsageException(
        '--library-root is required (no library root is saved yet)',
      );
    }
    await Directory(settings.libraryRoot).create(recursive: true);
    final corePath = findCoreLibrary(coreLib);
    if (corePath == null) {
      throw const CliUsageException(
        'Native core library (libblissid_companion_core.so) not found. '
        'Build the desktop app first (fvm flutter build linux --debug) '
        'or pass --core-lib <path>.',
      );
    }
    final rust = FrbRustCore();
    await rust.initialize(libraryPath: corePath);
    final http = ResilientHttpClient(createHttpClient(settings.proxy));
    try {
      final yandexClient = YandexMusicClient(
        http,
        baseUrl: yandexApiBaseUrlFromEnvironment(),
      );
      final backend = RoutingDownloadBackend(
        youtube: RustDownloadBackend(rust),
        yandex: YandexDownloadBackend(
          client: yandexClient,
          settingsLoader: () async => settings,
        ),
      );
      final metadata = MetadataService(
        musicBrainz: MusicBrainzClient(
          http,
          userAgent: settings.musicBrainzUserAgent,
        ),
        artwork: ArtworkService(http),
      );
      final lyrics = LyricsService(client: LrclibClient(http));
      final libraryWriter = LibraryWriter(
        fs: LocalLibraryFileSystem(settings.libraryRoot),
        template: settings.useDirectoryLayout
            ? PathTemplate(settings.pathTemplate)
            : PathTemplate.flatTemplate,
      );
      final log = AppLog(Directory(p.join(supportDir.path, 'logs')));
      final featureService = TrackFeatureService(
        db: db,
        rust: rust,
        settingsRepository: repository,
        log: log,
      );
      final orchestrator = DownloadOrchestrator(
        db: db,
        backend: backend,
        rust: rust,
        metadata: metadata,
        lyrics: lyrics,
        libraryWriter: libraryWriter,
        settings: repository,
        log: log,
        supportDirectory: supportDir,
        featureService: featureService,
      );
      final importService = ImportService(
        backend: backend,
        orchestrator: orchestrator,
        db: db,
        settingsRepository: repository,
      );
      return CliImportSetup._(
        db: db,
        supportDir: supportDir,
        settings: settings,
        settingsRepository: repository,
        rust: rust,
        httpClient: http,
        backend: backend,
        yandexClient: yandexClient,
        orchestrator: orchestrator,
        importService: importService,
        featureService: featureService,
        coreLibraryPath: corePath,
      );
    } on Object {
      http.close();
      RustLib.dispose();
      rethrow;
    }
  }

  Future<void> dispose() async {
    await orchestrator.dispose();
    httpClient.close();
    RustLib.dispose();
    await db.close();
  }
}
