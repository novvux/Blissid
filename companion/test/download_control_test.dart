// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:convert';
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
import 'package:blissid_companion/core/youtube/download_backend.dart';
import 'package:blissid_companion/core/youtube/download_orchestrator.dart';
import 'package:blissid_companion/core/youtube/playlist_models.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'support/fakes.dart';

void main() {
  late AppDatabase db;
  late Directory support;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    support = Directory.systemTemp.createTempSync('blissid_control');
  });

  tearDown(() {
    db.close();
    support.deleteSync(recursive: true);
  });

  Future<DownloadOrchestrator> build(ControlledDownloadBackend backend) async {
    final settingsRepository = SettingsRepository(db);
    await settingsRepository.save(
      const CompanionSettings(lyricsEnabled: false, concurrency: 1),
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
    return DownloadOrchestrator(
      db: db,
      backend: backend,
      rust: FakeRustCore(),
      metadata: metadata,
      lyrics: LyricsService(client: LrclibClient(httpClient)),
      libraryWriter: LibraryWriter(fs: MemoryLibraryFileSystem()),
      settings: settingsRepository,
      log: SilentAppLog(support),
      supportDirectory: support,
    );
  }

  Future<String> seed(DownloadOrchestrator orchestrator) =>
      orchestrator.createPlaylist(
        preview: fixturePreview,
        plan: const ImportPlanOptions(
          settings: CompanionSettings(lyricsEnabled: false),
        ),
      );

  test('cancelling a downloading entry stops it and keeps the rest going', () async {
    final backend = ControlledDownloadBackend(fixturePreview)..blockNext = true;
    final orchestrator = await build(backend);
    addTearDown(orchestrator.dispose);
    final playlistId = await seed(orchestrator);
    final run = orchestrator.run(playlistId);
    await backend.startedFor('v1');
    final v1 = (await db.select(db.playlistEntries).get())
        .firstWhere((entry) => entry.videoId == 'v1');
    await orchestrator.cancelEntry(v1.id);
    await run;

    final entries = await db.select(db.playlistEntries).get();
    final cancelled = entries.firstWhere((entry) => entry.videoId == 'v1');
    expect(cancelled.state, 'failed');
    expect(cancelled.errorCode, 'cancelled');
    expect(
      entries.firstWhere((entry) => entry.videoId == 'v2').state,
      'done',
    );
    // v1 was interrupted, v2 still downloaded once.
    expect(backend.downloads, 2);
  });

  test('pause stops new downloads and resume finishes the queue', () async {
    final backend = ControlledDownloadBackend(fixturePreview)..blockNext = true;
    final orchestrator = await build(backend);
    addTearDown(orchestrator.dispose);
    final playlistId = await seed(orchestrator);
    final run = orchestrator.run(playlistId);
    await backend.startedFor('v1');
    await orchestrator.pausePlaylist(playlistId);
    await run;

    var entries = await db.select(db.playlistEntries).get();
    expect(
      entries.firstWhere((entry) => entry.videoId == 'v1').state,
      'queued',
    );
    expect(backend.downloads, 1);
    expect((await db.select(db.playlists).getSingle()).paused, isTrue);

    await orchestrator.resumePlaylist(playlistId);
    entries = await db.select(db.playlistEntries).get();
    expect(
      entries.where((entry) => entry.state == 'done'),
      hasLength(2),
    );
    expect((await db.select(db.playlists).getSingle()).paused, isFalse);
  });

  test('cancel all stops queued and running entries', () async {
    final backend = ControlledDownloadBackend(fixturePreview)..blockNext = true;
    final orchestrator = await build(backend);
    addTearDown(orchestrator.dispose);
    final playlistId = await seed(orchestrator);
    final run = orchestrator.run(playlistId);
    await backend.startedFor('v1');
    await orchestrator.cancelPlaylist(playlistId);
    await run;

    final entries = await db.select(db.playlistEntries).get();
    for (final entry in entries.where((entry) => entry.videoId != 'v3')) {
      expect(entry.state, 'failed');
      expect(entry.errorCode, 'cancelled');
    }
    expect(await db.select(db.tracks).get(), isEmpty);
    expect(backend.downloads, 1);
  });

  test('progress speed and eta are stored on the entry', () async {
    final backend = ControlledDownloadBackend(fixturePreview)
      ..blockNext = true
      ..writeProgress = true;
    final orchestrator = await build(backend);
    addTearDown(orchestrator.dispose);
    final playlistId = await seed(orchestrator);
    final run = orchestrator.run(playlistId);
    await backend.startedFor('v1');
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final v1 = (await db.select(db.playlistEntries).get())
        .firstWhere((entry) => entry.videoId == 'v1');
    expect(v1.speedBytesPerSec, greaterThan(0));
    expect(v1.etaSeconds, isNotNull);
    await orchestrator.cancelEntry(v1.id);
    await run;
  });
}

class ControlledDownloadBackend implements DownloadBackend {
  ControlledDownloadBackend(this.preview);

  final PlaylistPreview preview;
  final Map<String, Completer<void>> _blockers = {};
  final Map<String, Completer<void>> _started = {};
  int downloads = 0;
  bool blockNext = false;
  bool writeProgress = false;

  Future<void> startedFor(String videoId) =>
      _started.putIfAbsent(videoId, () => Completer<void>()).future;

  @override
  Future<PlaylistPreview> resolve(
    String url, {
    int? playlistEnd,
    String? cookiesFile,
    String? proxy,
  }) async => preview;

  @override
  Future<DownloadedEntry> download(
    PlaylistEntryPreview entry, {
    required String workDir,
    required String audioFormat,
    required String audioQuality,
    String? cookiesFile,
    String? cookiesFromBrowser,
    String? proxy,
  }) async {
    downloads++;
    final started = _started.putIfAbsent(entry.videoId, () => Completer());
    if (!started.isCompleted) started.complete();
    if (blockNext) {
      blockNext = false;
      final blocker = _blockers.putIfAbsent(
        p.basename(workDir),
        () => Completer<void>(),
      );
      if (writeProgress) {
        final timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
          DownloadControlProgress.write(workDir);
        });
        try {
          await blocker.future;
        } finally {
          timer.cancel();
        }
      } else {
        await blocker.future;
      }
    }
    final dir = Directory(workDir)..createSync(recursive: true);
    final audio = File('${dir.path}/${entry.videoId}.opus')
      ..writeAsBytesSync(List<int>.generate(64, (i) => i));
    final info = File('${dir.path}/${entry.videoId}.info.json')
      ..writeAsStringSync(
        jsonEncode({
          'id': entry.videoId,
          'title': entry.title,
          'uploader': entry.uploader,
          'artist': entry.uploader,
          'duration': entry.durationSec ?? 200,
        }),
      );
    return DownloadedEntry(
      outputPath: audio.path,
      infoJsonPath: info.path,
      title: entry.title,
      durationMs: (entry.durationSec ?? 200) * 1000,
    );
  }

  @override
  Future<void> cancel(String workDir) async {
    final id = p.basename(workDir);
    final blocker = _blockers.remove(id);
    if (blocker != null && !blocker.isCompleted) {
      blocker.completeError(Exception('cancelled'));
    }
  }
}

class DownloadControlProgress {
  static void write(String workDir) {
    File('$workDir/.blissid-download-progress').writeAsStringSync(
      jsonEncode({
        'fraction': 0.5,
        'speed': 1024.0 * 1024,
        'eta': 42,
      }),
    );
  }
}
