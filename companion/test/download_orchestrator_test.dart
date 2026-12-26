// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/db/app_database.dart';
import 'package:blissid_companion/core/library/library_writer.dart';
import 'package:blissid_companion/core/lyrics/lrclib_client.dart';
import 'package:blissid_companion/core/lyrics/lyrics_service.dart';
import 'package:blissid_companion/core/metadata/artwork_service.dart';
import 'package:blissid_companion/core/metadata/metadata_service.dart';
import 'package:blissid_companion/core/metadata/musicbrainz_client.dart';
import 'package:blissid_companion/core/settings/companion_settings.dart';
import 'package:blissid_companion/core/util/http_client.dart';
import 'package:blissid_companion/core/youtube/download_orchestrator.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fakes.dart';

void main() {
  late AppDatabase db;
  late Directory support;
  late FakeDownloadBackend backend;
  late DownloadOrchestrator orchestrator;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    support = Directory.systemTemp.createTempSync('blissid_orch');
    backend = FakeDownloadBackend(fixturePreview);
    final rust = FakeRustCore();
    final settingsRepository = SettingsRepository(db);
    await settingsRepository.save(
      const CompanionSettings(lyricsEnabled: false, concurrency: 2),
    );
    final httpClient = ResilientHttpClient(
      MockClient((request) async => http.Response('not found', 404)),
      maxAttempts: 1,
    );
    final metadata = MetadataService(
      musicBrainz: MusicBrainzClient(
        httpClient,
        userAgent: 'test',
        minInterval: Duration.zero,
        sleep: (_) async {},
      ),
      artwork: ArtworkService(httpClient),
    );
    final lyrics = LyricsService(
      client: LrclibClient(httpClient),
    );
    orchestrator = DownloadOrchestrator(
      db: db,
      backend: backend,
      rust: rust,
      metadata: metadata,
      lyrics: lyrics,
      libraryWriter: LibraryWriter(fs: MemoryLibraryFileSystem()),
      settings: settingsRepository,
      log: SilentAppLog(support),
      supportDirectory: support,
    );
  });

  tearDown(() async {
    await orchestrator.dispose();
    await db.close();
    support.deleteSync(recursive: true);
  });

  test('drives every available entry to done and records failures', () async {
    final playlistId = await orchestrator.createPlaylist(
      preview: fixturePreview,
      plan: const ImportPlanOptions(
        settings: CompanionSettings(lyricsEnabled: false),
      ),
    );
    await orchestrator.run(playlistId);

    final entries = await db.select(db.playlistEntries).get();
    expect(entries.where((e) => e.state == 'done'), hasLength(2));
    expect(entries.where((e) => e.state == 'private'), hasLength(1));
    expect(backend.downloads, 2);
    final tracks = await db.select(db.tracks).get();
    expect(tracks, hasLength(2));
    expect(tracks.map((t) => t.videoId), containsAll(['v1', 'v2']));
    expect(tracks.every((t) => t.title.isNotEmpty), isTrue);
  });

  test('re-running never re-downloads finished entries', () async {
    final playlistId = await orchestrator.createPlaylist(
      preview: fixturePreview,
      plan: const ImportPlanOptions(
        settings: CompanionSettings(lyricsEnabled: false),
      ),
    );
    await orchestrator.run(playlistId);
    await orchestrator.run(playlistId);
    expect(backend.downloads, 2);
    expect(backend.downloadedIds.toSet(), {'v1', 'v2'});
  });

  test('re-importing a video in another playlist reuses the existing track',
      () async {
    const plan = ImportPlanOptions(
      settings: CompanionSettings(lyricsEnabled: false),
    );
    final first = await orchestrator.createPlaylist(
      preview: fixturePreview,
      plan: plan,
    );
    await orchestrator.run(first);
    final tracksBefore = await db.select(db.tracks).get();
    expect(tracksBefore, hasLength(2));
    final idsByVideo = {for (final t in tracksBefore) t.videoId: t.id};

    // A second playlist with the same videos (full-discography check or
    // re-import) must not violate tracks.video_id UNIQUE.
    final again = await orchestrator.createPlaylist(
      preview: fixturePreview,
      plan: plan,
    );
    await orchestrator.run(again);

    final tracksAfter = await db.select(db.tracks).get();
    expect(tracksAfter, hasLength(2));
    expect(
      {for (final t in tracksAfter) t.videoId: t.id},
      idsByVideo,
    );
    final entries = await db.select(db.playlistEntries).get();
    expect(entries.where((e) => e.state == 'done'), hasLength(4));
    expect(
      entries.where((e) => e.state == 'done').every((e) => e.trackId != null),
      isTrue,
    );
  });

  test('a failed download is retryable and does not abort the playlist', () async {
    final playlistId = await orchestrator.createPlaylist(
      preview: fixturePreview,
      plan: const ImportPlanOptions(
        settings: CompanionSettings(lyricsEnabled: false),
      ),
    );
    await orchestrator.run(playlistId);
    final privateEntry = (await db.select(db.playlistEntries).get())
        .firstWhere((e) => e.videoId == 'v3');
    expect(privateEntry.state, 'private');
    expect(privateEntry.errorCode, 'private');
  });

  test('range selection limits the entries created', () async {
    await orchestrator.createPlaylist(
      preview: fixturePreview,
      plan: const ImportPlanOptions(
        settings: CompanionSettings(lyricsEnabled: false),
        rangeStart: 2,
        rangeEnd: 2,
      ),
    );
    final entries = await db.select(db.playlistEntries).get();
    expect(entries, hasLength(1));
    expect(entries.single.videoId, 'v2');
  });
}
