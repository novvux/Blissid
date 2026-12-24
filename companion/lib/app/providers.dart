// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../src/rust/api.dart' as ffi;
import '../core/db/app_database.dart';
import '../core/library/library_file_system.dart';
import '../core/library/library_writer.dart';
import '../core/library/path_template.dart';
import '../core/lyrics/lrclib_client.dart';
import '../core/lyrics/lyrics_service.dart';
import '../core/metadata/artwork_service.dart';
import '../core/metadata/metadata_service.dart';
import '../core/metadata/musicbrainz_client.dart';
import '../platform/folder_picker.dart';
import '../platform/saf_folder.dart';
import '../core/rust/rust_core.dart';
import '../core/settings/companion_settings.dart';
import '../core/util/app_log.dart';
import '../core/util/http_client.dart';
import '../core/util/proxy_client.dart';
import '../core/youtube/android_download_backend.dart';
import '../core/youtube/android_tools.dart';
import '../core/youtube/download_backend.dart';
import '../core/youtube/download_orchestrator.dart';

/// Overridden in main() with the opened database, and in tests with an
/// in-memory database.
final databaseProvider = Provider<AppDatabase>(
  (ref) => throw UnimplementedError('databaseProvider must be overridden'),
);

final supportDirectoryProvider = Provider<Directory>(
  (ref) => throw UnimplementedError(
    'supportDirectoryProvider must be overridden',
  ),
);

final rustCoreProvider = Provider<RustCore>((ref) => FrbRustCore());

final androidToolsProvider = Provider<AndroidTools>(
  (ref) => AndroidTools(
    supportDirectory: ref.watch(supportDirectoryProvider),
  ),
);

final downloadBackendProvider = Provider<DownloadBackend>((ref) {
  // TODO: replace the optional yt-dlp engine with NewPipeExtractor so
  // YouTube/SoundCloud etc. work in the minimal Android build without
  // downloading tools. Kept out of this change to keep operations simple.
  if (Platform.isAndroid) {
    return AndroidYtdlpBackend(tools: ref.watch(androidToolsProvider));
  }
  return RustDownloadBackend(ref.watch(rustCoreProvider));
});

final appLogProvider = Provider<AppLog>(
  (ref) => AppLog(
    Directory('${ref.watch(supportDirectoryProvider).path}/logs'),
  ),
);

final httpClientProvider = Provider<ResilientHttpClient>((ref) {
  final settings =
      ref.watch(companionSettingsProvider).asData?.value ??
      const CompanionSettings();
  final client = ResilientHttpClient(createHttpClient(settings.proxy));
  ref.onDispose(client.close);
  return client;
});

final settingsRepositoryProvider = Provider<SettingsRepository>(
  (ref) => SettingsRepository(ref.watch(databaseProvider)),
);

final companionSettingsProvider = FutureProvider<CompanionSettings>(
  (ref) => ref.watch(settingsRepositoryProvider).load(),
);

final musicBrainzClientProvider = Provider<MusicBrainzClient>((ref) {
  final settings =
      ref.watch(companionSettingsProvider).asData?.value ??
      const CompanionSettings();
  return MusicBrainzClient(
    ref.watch(httpClientProvider),
    userAgent: settings.musicBrainzUserAgent,
  );
});

final artworkServiceProvider = Provider<ArtworkService>(
  (ref) => ArtworkService(ref.watch(httpClientProvider)),
);

final metadataServiceProvider = Provider<MetadataService>(
  (ref) => MetadataService(
    musicBrainz: ref.watch(musicBrainzClientProvider),
    artwork: ref.watch(artworkServiceProvider),
  ),
);

final lrclibClientProvider = Provider<LrclibClient>(
  (ref) => LrclibClient(ref.watch(httpClientProvider)),
);

final lyricsServiceProvider = Provider<LyricsService>(
  (ref) => LyricsService(client: ref.watch(lrclibClientProvider)),
);

final libraryFileSystemProvider = Provider<LibraryFileSystem>((ref) {
  final settings =
      ref.watch(companionSettingsProvider).asData?.value ??
      const CompanionSettings();
  if (Platform.isAndroid && settings.libraryRoot.startsWith('content://')) {
    return SafLibraryFileSystem(settings.libraryRoot);
  }
  return LocalLibraryFileSystem(settings.libraryRoot);
});

final libraryWriterProvider = Provider<LibraryWriter>((ref) {
  final settings =
      ref.watch(companionSettingsProvider).asData?.value ??
      const CompanionSettings();
  return LibraryWriter(
    fs: ref.watch(libraryFileSystemProvider),
    template: PathTemplate(settings.pathTemplate),
  );
});

final downloadOrchestratorProvider = Provider<DownloadOrchestrator>((ref) {
  final orchestrator = DownloadOrchestrator(
    db: ref.watch(databaseProvider),
    backend: ref.watch(downloadBackendProvider),
    rust: ref.watch(rustCoreProvider),
    metadata: ref.watch(metadataServiceProvider),
    lyrics: ref.watch(lyricsServiceProvider),
    libraryWriter: ref.watch(libraryWriterProvider),
    settings: ref.watch(settingsRepositoryProvider),
    log: ref.watch(appLogProvider),
    supportDirectory: ref.watch(supportDirectoryProvider),
  );
  ref.onDispose(orchestrator.dispose);
  return orchestrator;
});

final playlistsProvider = StreamProvider<List<Playlist>>((ref) {
  final db = ref.watch(databaseProvider);
  return (db.select(db.playlists)
        ..orderBy([
          (t) => OrderingTerm(expression: t.resolvedAt, mode: OrderingMode.desc),
        ]))
      .watch();
});

final playlistProvider = StreamProvider.family<Playlist?, String>((ref, id) {
  final db = ref.watch(databaseProvider);
  return (db.select(db.playlists)..where((t) => t.id.equals(id)))
      .watchSingleOrNull();
});

final playlistEntriesProvider =
    StreamProvider.family<List<PlaylistEntry>, String>((ref, playlistId) {
      final db = ref.watch(databaseProvider);
      return (db.select(db.playlistEntries)
            ..where((t) => t.playlistId.equals(playlistId))
            ..orderBy([(t) => OrderingTerm(expression: t.position)]))
          .watch();
    });

final tracksProvider = StreamProvider<List<Track>>((ref) {
  final db = ref.watch(databaseProvider);
  return (db.select(db.tracks)
        ..orderBy([
          (t) =>
              OrderingTerm(expression: t.createdAt, mode: OrderingMode.desc),
        ]))
      .watch();
});

final trackProvider = StreamProvider.family<Track?, String>((ref, id) {
  final db = ref.watch(databaseProvider);
  return (db.select(db.tracks)..where((t) => t.id.equals(id)))
      .watchSingleOrNull();
});

final lyricsProvider =
    StreamProvider.family<LyricsTableData?, String>((ref, trackId) {
      final db = ref.watch(databaseProvider);
      return (db.select(db.lyricsTable)
            ..where((t) => t.trackId.equals(trackId)))
          .watchSingleOrNull();
    });

final toolVersionsProvider = FutureProvider<ffi.ToolVersionsDto>(
  (ref) => ref.watch(rustCoreProvider).toolVersions(),
);

final folderPickerProvider = Provider((ref) => const FolderPicker());

final safFolderProvider = Provider((ref) => SafFolderChannel());
