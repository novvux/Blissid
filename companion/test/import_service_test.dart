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
import 'package:blissid_companion/core/youtube/import_service.dart';
import 'package:blissid_companion/core/youtube/playlist_models.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fakes.dart';

class _RecordingBackend extends FakeDownloadBackend {
  _RecordingBackend(super.preview);

  String? resolvedUrl;
  int? resolvedEnd;
  String? resolvedCookies;
  String? resolvedProxy;

  @override
  Future<PlaylistPreview> resolve(
    String url, {
    int? playlistEnd,
    String? cookiesFile,
    String? proxy,
  }) async {
    resolvedUrl = url;
    resolvedEnd = playlistEnd;
    resolvedCookies = cookiesFile;
    resolvedProxy = proxy;
    return preview;
  }
}

void main() {
  late AppDatabase db;
  late Directory support;
  late _RecordingBackend backend;
  late DownloadOrchestrator orchestrator;
  late ImportService service;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    support = Directory.systemTemp.createTempSync('blissid_import');
    backend = _RecordingBackend(fixturePreview);
    final repository = SettingsRepository(db);
    final httpClient = ResilientHttpClient(
      MockClient((request) async => http.Response('not found', 404)),
      maxAttempts: 1,
    );
    orchestrator = DownloadOrchestrator(
      db: db,
      backend: backend,
      rust: FakeRustCore(),
      metadata: MetadataService(
        musicBrainz: MusicBrainzClient(
          httpClient,
          userAgent: 'test',
          minInterval: Duration.zero,
          sleep: (_) async {},
        ),
        artwork: ArtworkService(httpClient),
      ),
      lyrics: LyricsService(client: LrclibClient(httpClient)),
      libraryWriter: LibraryWriter(fs: MemoryLibraryFileSystem()),
      settings: repository,
      log: SilentAppLog(support),
      supportDirectory: support,
    );
    service = ImportService(
      backend: backend,
      orchestrator: orchestrator,
      db: db,
      settingsRepository: repository,
    );
  });

  tearDown(() async {
    await orchestrator.dispose();
    await db.close();
    support.deleteSync(recursive: true);
  });

  test('resolve normalises a watch URL carrying list=', () async {
    final preview = await service.resolve(
      'https://www.youtube.com/watch?v=one&list=PLFIXTURE&index=2',
      playlistEnd: 2,
      cookiesFile: '/tmp/cookies.txt',
      proxy: 'http://127.0.0.1:8080',
    );
    expect(preview.id, 'PLFIXTURE');
    expect(backend.resolvedUrl, 'https://www.youtube.com/playlist?list=PLFIXTURE');
    expect(backend.resolvedEnd, 2);
    expect(backend.resolvedCookies, '/tmp/cookies.txt');
    expect(backend.resolvedProxy, 'http://127.0.0.1:8080');
  });

  test('resolve rejects a non-playlist URL', () async {
    await expectLater(
      service.resolve('https://www.youtube.com/watch?v=one'),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('list='),
        ),
      ),
    );
    expect(backend.resolvedUrl, isNull);
  });

  test('start with reuseExisting returns the same playlist for the URL', () async {
    const preview = PlaylistPreview(
      id: 'PLREUSE',
      title: 'Reuse Playlist',
      webpageUrl: 'https://www.youtube.com/playlist?list=PLREUSE',
      entries: [
        PlaylistEntryPreview(
          videoId: 'v1',
          title: 'One',
          url: 'https://www.youtube.com/watch?v=v1',
        ),
      ],
    );
    const plan = ImportPlanOptions(
      settings: CompanionSettings(lyricsEnabled: false),
    );

    final first = await service.start(preview: preview, plan: plan);
    final second = await service.start(
      preview: preview,
      plan: plan,
      reuseExisting: true,
    );
    final fresh = await service.start(preview: preview, plan: plan);

    expect(second, first);
    expect(fresh, isNot(first));
    final rows = await db.select(db.playlists).get();
    expect(rows, hasLength(2));
    expect(await service.findExisting(preview), isNotNull);
    expect(await service.entries(first), hasLength(1));
  });
}
