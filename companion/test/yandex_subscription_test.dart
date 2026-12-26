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
import 'package:blissid_companion/core/subscriptions/subscription_service.dart';
import 'package:blissid_companion/core/subscriptions/yandex_subscription_source.dart';
import 'package:blissid_companion/core/util/http_client.dart';
import 'package:blissid_companion/core/yandex/yandex_music_client.dart';
import 'package:blissid_companion/core/youtube/download_orchestrator.dart';
import 'package:blissid_companion/core/youtube/import_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fakes.dart';

String _fixture(String name) =>
    File('test/fixtures/yandex/$name').readAsStringSync();

void main() {
  late List<Uri> requests;
  late ResilientHttpClient httpClient;
  late ResilientHttpClient importHttp;

  setUp(() {
    requests = [];
    httpClient = ResilientHttpClient(
      MockClient((request) async {
        requests.add(request.url);
        if (request.url.path == '/artists/1001/tracks') {
          return http.Response(_fixture('artist_tracks.json'), 200);
        }
        if (request.url.path == '/artists/1001/brief-info') {
          return http.Response(_fixture('artist_brief_info.json'), 200);
        }
        return http.Response('not found', 404);
      }),
      maxAttempts: 1,
      timeout: const Duration(seconds: 5),
    );
    importHttp = ResilientHttpClient(
      MockClient((request) async => http.Response('no', 404)),
      maxAttempts: 1,
    );
  });

  tearDown(() {
    httpClient.close();
    importHttp.close();
  });

  test('resolveRef accepts artist URL forms and bare ids', () {
    final source = YandexSubscriptionSource(
      client: YandexMusicClient(httpClient, baseUrl: 'https://api.music.yandex.net'),
      tokenProvider: () async => null,
    );
    for (final input in [
      'https://music.yandex.ru/artist/1001',
      'https://music.yandex.by/artist/1001/albums',
      'https://music.yandex.kz/artist/1001?from=web',
      '1001',
    ]) {
      final resolved = source.resolveRef(input);
      expect(resolved, isNotNull, reason: input);
      expect(resolved!.ref, 'https://music.yandex.ru/artist/1001');
      expect(resolved.suggestedName, 'Yandex artist 1001');
    }
    for (final input in [
      'https://music.yandex.ru/album/2001',
      'https://music.yandex.ru/users/fixture/playlists/7',
      'https://www.youtube.com/@fixture',
      'not-an-id',
      '',
    ]) {
      expect(source.resolveRef(input), isNull, reason: input);
    }
  });

  test('fetchTracks lists artist tracks through the API', () async {
    final source = YandexSubscriptionSource(
      client: YandexMusicClient(httpClient, baseUrl: 'https://api.music.yandex.net'),
      tokenProvider: () async => 'sub-token',
    );
    final fetch = await source.fetchTracks(
      ref: 'https://music.yandex.ru/artist/1001',
      limit: 5,
    );
    expect(fetch.channelName, 'Fixture Artist');
    expect(fetch.tracks, hasLength(2));
    expect(fetch.tracks.first.itemKey, '3001');
    expect(fetch.tracks.first.title, 'Fixture Song One');
    expect(fetch.tracks.first.artist, 'Fixture Artist');
    expect(fetch.tracks.first.durationSec, 180);
    expect(
      fetch.tracks.first.url,
      'https://music.yandex.ru/album/2001/track/3001',
    );
    expect(fetch.tracks.first.availability, 'available');
    final tracksRequest = requests.firstWhere(
      (uri) => uri.path == '/artists/1001/tracks',
    );
    expect(tracksRequest.queryParameters['page-size'], '5');
  });

  test('fullDiscography enumerates direct albums and their tracks', () async {
    final discoHttp = ResilientHttpClient(
      MockClient((request) async {
        if (request.url.path == '/artists/1001/direct-albums') {
          return http.Response(
            '{"result":{"albums":[{"id":2001,"title":"Album One"}]}}',
            200,
          );
        }
        if (request.url.path == '/albums/2001/with-tracks') {
          return http.Response(_fixture('album_with_tracks.json'), 200);
        }
        if (request.url.path == '/artists/1001/brief-info') {
          return http.Response(_fixture('artist_brief_info.json'), 200);
        }
        return http.Response('not found', 404);
      }),
      maxAttempts: 1,
    );
    addTearDown(discoHttp.close);
    final source = YandexSubscriptionSource(
      client: YandexMusicClient(
        discoHttp,
        baseUrl: 'https://api.music.yandex.net',
      ),
      tokenProvider: () async => 'sub-token',
    );

    final fetch = await source.fetchTracks(
      ref: 'https://music.yandex.ru/artist/1001',
      limit: 1,
      fullDiscography: true,
    );
    expect(fetch.channelName, 'Fixture Artist');
    expect(fetch.tracks.map((t) => t.itemKey), ['3001', '3002']);
    expect(
      fetch.tracks.every((t) => t.url.contains('/album/2001/')),
      isTrue,
    );
  });

  test('Yandex subscription queues new tracks once with maxNew', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final support = Directory.systemTemp.createTempSync('blissid_yandex_sub');
    final backend = FakeDownloadBackend(fixturePreview);
    final repository = SettingsRepository(db);
    await repository.save(
      CompanionSettings(
        libraryRoot: '${support.path}/library',
        lyricsEnabled: false,
        concurrency: 1,
        yandexToken: 'sub-token',
      ),
    );
    final orchestrator = DownloadOrchestrator(
      db: db,
      backend: backend,
      rust: FakeRustCore(),
      metadata: MetadataService(
        musicBrainz: MusicBrainzClient(
          importHttp,
          userAgent: 'test',
          minInterval: Duration.zero,
          sleep: (_) async {},
        ),
        artwork: ArtworkService(importHttp),
      ),
      lyrics: LyricsService(client: LrclibClient(importHttp)),
      libraryWriter: LibraryWriter(fs: MemoryLibraryFileSystem()),
      settings: repository,
      log: SilentAppLog(support),
      supportDirectory: support,
    );
    final importer = ImportService(
      backend: backend,
      orchestrator: orchestrator,
      db: db,
      settingsRepository: repository,
    );
    final source = YandexSubscriptionSource(
      client: YandexMusicClient(
        httpClient,
        baseUrl: 'https://api.music.yandex.net',
      ),
      tokenProvider: () async => 'sub-token',
    );
    final service = SubscriptionService(
      db: db,
      importService: importer,
      settingsRepository: repository,
      sources: {'yandex': source},
      log: SilentAppLog(support),
    );
    addTearDown(() async {
      await orchestrator.dispose();
      await db.close();
      support.deleteSync(recursive: true);
    });

    final sub = await service.add(
      'https://music.yandex.ru/artist/1001',
      name: 'Fixture Artist',
    );
    expect(sub.source, 'yandex');
    expect(sub.ref, 'https://music.yandex.ru/artist/1001');

    final first = await service.check(sub, maxNew: 1);
    expect(first.fetched, 2);
    expect(first.enqueued, 1);
    expect(first.done, 1);
    expect(backend.downloads, 1);
    expect(
      (await service.items(sub.id)).map((i) => i.itemKey),
      ['3001'],
    );

    final second = await service.check(sub, maxNew: 1);
    expect(second.known, 1);
    expect(second.enqueued, 1);
    expect(second.done, 1);
    expect(backend.downloads, 2);

    final third = await service.check(sub, maxNew: 1);
    expect(third.known, 2);
    expect(third.enqueued, 0);
    expect(backend.downloads, 2);
    final items = await service.items(sub.id);
    expect(items.map((i) => i.itemKey), ['3001', '3002']);
    expect(items.every((i) => i.state == 'done'), isTrue);
    final tracks = await db.select(db.tracks).get();
    expect(tracks, hasLength(2));
    expect(tracks.map((t) => t.videoId), containsAll(['3001', '3002']));
    expect(tracks.first.metadataSourceJson, contains('yandex'));
  });
}
