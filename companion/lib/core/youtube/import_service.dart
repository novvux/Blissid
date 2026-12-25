// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:drift/drift.dart';

import '../yandex/yandex_config.dart';
import '../yandex/yandex_music_url.dart';

import '../db/app_database.dart';
import '../settings/companion_settings.dart';
import 'download_backend.dart';
import 'download_orchestrator.dart';
import 'playlist_models.dart';
import 'youtube_url.dart';

/// Widget-free import orchestration shared by the GUI and the headless CLI:
/// normalise the URL, resolve the playlist, create/reuse database rows and run
/// the entry pipeline. Nothing here imports Flutter, so `dart run
/// tool/import_cli.dart` executes the exact same path as the app.
class ImportService {
  ImportService({
    required this.backend,
    required this.orchestrator,
    required this.db,
    required this.settingsRepository,
  });

  final DownloadBackend backend;
  final DownloadOrchestrator orchestrator;
  final AppDatabase db;
  final SettingsRepository settingsRepository;

  /// Normalises [input] and resolves it through the download backend.
  /// Throws [FormatException] when the input is not a playlist URL.
  Future<PlaylistPreview> resolve(
    String input, {
    int? playlistEnd,
    String? cookiesFile,
    String? proxy,
  }) async {
    final youtubeUrl = normalizePlaylistUrl(input);
    final yandexRef = parseYandexMusicUrl(input);
    if (yandexRef != null && !yandexMusicSupported) {
      throw const FormatException(
        'Yandex Music import requires the Linux desktop companion and the '
        'external yandex_music_downloader binary.',
      );
    }
    if (youtubeUrl == null && yandexRef == null) {
      throw const FormatException(
        'Paste a YouTube playlist URL (it must contain a list= parameter) or '
        'a Yandex Music album/track/artist/playlist URL.',
      );
    }
    final url = youtubeUrl ?? yandexRef!.canonicalUrl;
    return backend.resolve(
      url,
      playlistEnd: playlistEnd,
      cookiesFile: cookiesFile,
      proxy: proxy,
    );
  }

  /// Persists [preview] and its entries. With [reuseExisting] an existing
  /// playlist row for the same URL is reused, which makes CLI re-runs
  /// idempotent; otherwise a fresh playlist is always created (GUI behaviour).
  Future<String> start({
    required PlaylistPreview preview,
    required ImportPlanOptions plan,
    bool reuseExisting = false,
  }) async {
    if (reuseExisting) {
      final existing = await findExisting(preview);
      if (existing != null) return existing;
    }
    return orchestrator.createPlaylist(preview: preview, plan: plan);
  }

  /// Looks up a previously created playlist for [preview]'s URL.
  Future<String?> findExisting(PlaylistPreview preview) async {
    final urls = <String>{
      if (preview.webpageUrl != null && preview.webpageUrl!.isNotEmpty)
        preview.webpageUrl!,
      if (preview.id.isNotEmpty)
        'https://www.youtube.com/playlist?list=${preview.id}',
    };
    if (urls.isEmpty) return null;
    final rows = await (db.select(db.playlists)
          ..where((t) => t.url.isIn(urls))
          ..orderBy([
            (t) => OrderingTerm(expression: t.resolvedAt, mode: OrderingMode.desc),
          ]))
        .get();
    return rows.isEmpty ? null : rows.first.id;
  }

  /// Appends [preview]'s entries to an existing playlist row.
  Future<void> appendEntries({
    required String playlistId,
    required PlaylistPreview preview,
    required ImportPlanOptions plan,
  }) =>
      orchestrator.appendEntries(
        playlistId: playlistId,
        preview: preview,
        plan: plan,
      );

  Future<void> run(String playlistId) => orchestrator.run(playlistId);

  /// Live download progress for the running orchestrator (entry id → fraction).
  Stream<EntryProgress> get progress => orchestrator.progress;

  /// Emits the playlist's entries whenever any row changes.
  Stream<List<PlaylistEntry>> watchEntries(String playlistId) =>
      (db.select(db.playlistEntries)
            ..where((t) => t.playlistId.equals(playlistId))
            ..orderBy([(t) => OrderingTerm(expression: t.position)]))
          .watch();

  Future<List<PlaylistEntry>> entries(String playlistId) =>
      (db.select(db.playlistEntries)
            ..where((t) => t.playlistId.equals(playlistId))
            ..orderBy([(t) => OrderingTerm(expression: t.position)]))
          .get();
}
