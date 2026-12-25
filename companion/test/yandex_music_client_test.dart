// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/util/http_client.dart';
import 'package:blissid_companion/core/yandex/yandex_music_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

String _fixture(String name) =>
    File('test/fixtures/yandex/$name').readAsStringSync();

void main() {
  late List<({Uri uri, Map<String, String> headers})> requests;
  late ResilientHttpClient httpClient;

  setUp(() {
    requests = [];
    httpClient = ResilientHttpClient(
      MockClient((request) async {
        requests.add((
          uri: request.url,
          headers: Map<String, String>.from(request.headers),
        ));
        final path = request.url.path;
        if (path == '/albums/2001/with-tracks') {
          return http.Response(_fixture('album_with_tracks.json'), 200);
        }
        if (path == '/tracks/3001') {
          return http.Response(_fixture('track_3001.json'), 200);
        }
        if (path == '/tracks/3002') {
          return http.Response(_fixture('track_3002.json'), 200);
        }
        if (path == '/artists/1001/tracks') {
          return http.Response(_fixture('artist_tracks.json'), 200);
        }
        if (path == '/artists/1001/direct-albums') {
          return http.Response(
            '{"result":{"albums":[{"id":2001,"title":"Fixture Album",'
            '"artists":[{"id":1001,"name":"Fixture Artist"}],'
            '"original_release_year":2024}]}}',
            200,
          );
        }
        if (path == '/artists/1001/brief-info') {
          return http.Response(_fixture('artist_brief_info.json'), 200);
        }
        if (path == '/users/fixture/playlists/7') {
          return http.Response(_fixture('playlist.json'), 200);
        }
        if (path == '/albums/401/with-tracks') {
          return http.Response('{"error":{"name":"unauthorized"}}', 401);
        }
        if (path == '/albums/451/with-tracks') {
          return http.Response(_fixture('error_451.json'), 451);
        }
        return http.Response('not found', 404);
      }),
      maxAttempts: 1,
      timeout: const Duration(seconds: 5),
    );
  });

  tearDown(() => httpClient.close());

  YandexMusicClient client({String? token}) => YandexMusicClient(
    httpClient,
    baseUrl: 'https://api.music.yandex.net',
  );

  test('album with tracks parses tracks and album context', () async {
    final album = await client().albumWithTracks('2001', token: 'secret');
    expect(album.id, '2001');
    expect(album.title, 'Fixture Album');
    expect(album.artistLine, 'Fixture Artist');
    expect(album.year, 2024);
    expect(album.genre, 'Pop');
    expect(album.tracks, hasLength(2));
    expect(album.tracks.map((t) => t.id), ['3001', '3002']);
    expect(album.tracks.first.title, 'Fixture Song One');
    expect(album.tracks.first.artists, ['Fixture Artist']);
    expect(album.tracks.first.albumId, '2001');
    expect(album.tracks.first.albumTitle, 'Fixture Album');
    expect(album.tracks.first.albumArtistLine, 'Fixture Artist');
    expect(album.tracks.first.durationMs, 180000);
    expect(album.tracks.first.durationSec, 180);
    expect(album.tracks.first.trackNumber, 1);
    expect(album.tracks.last.trackNumber, 2);
    expect(
      album.tracks.first.webpageUrl,
      'https://music.yandex.ru/album/2001/track/3001',
    );

    final request = requests.single;
    expect(request.uri.path, '/albums/2001/with-tracks');
    expect(request.headers['Authorization'], 'OAuth secret');
    expect(request.headers['User-Agent'], yandexBrowserUserAgent);
    expect(request.headers['X-Yandex-Music-Client'], yandexMusicClientHeader);
  });

  test('single track lookup parses metadata', () async {
    final track = await client().track('3001', token: 'secret');
    expect(track!.id, '3001');
    expect(track.title, 'Fixture Song One');
    expect(track.albumId, '2001');
    expect(track.albumTitle, 'Fixture Album');
    expect(track.year, 2024);
    expect(track.trackNumber, 1);
    expect(track.artistLine, 'Fixture Artist');
    expect(requests.single.uri.path, '/tracks/3001');
  });

  test('artist tracks, albums and name use the expected endpoints', () async {
    final tracks = await client().artistTracks(
      '1001',
      page: 2,
      pageSize: 12,
      token: 'secret',
    );
    expect(tracks.map((t) => t.id), ['3001', '3002']);
    final tracksReq = requests.single;
    expect(tracksReq.uri.path, '/artists/1001/tracks');
    expect(tracksReq.uri.queryParameters['page'], '2');
    expect(tracksReq.uri.queryParameters['page-size'], '12');

    requests.clear();
    final albums = await client().artistAlbums('1001', page: 0, pageSize: 25);
    expect(albums, hasLength(1));
    expect(albums.single.id, '2001');
    expect(albums.single.title, 'Fixture Album');
    expect(albums.single.year, 2024);
    expect(requests.single.uri.path, '/artists/1001/direct-albums');
    expect(requests.single.uri.queryParameters['page'], '0');
    expect(requests.single.uri.queryParameters['page-size'], '25');
    expect(requests.single.headers.containsKey('Authorization'), isFalse);

    requests.clear();
    final name = await client().artistName('1001', token: 'secret');
    expect(name, 'Fixture Artist');
    expect(requests.single.uri.path, '/artists/1001/brief-info');
  });

  test('playlist parses owner and wrapped TrackShort entries', () async {
    final playlist = await client().playlist('fixture', '7', token: 'secret');
    expect(playlist.title, 'Fixture Yandex Playlist');
    expect(playlist.owner, 'fixture');
    expect(playlist.tracks, hasLength(2));
    expect(playlist.tracks.first.id, '3001');
    expect(playlist.tracks.first.albumId, '2001');
    expect(playlist.tracks.first.albumTitle, 'Fixture Album');
    expect(playlist.tracks.last.title, 'Fixture Song Two');
    expect(requests.single.uri.path, '/users/fixture/playlists/7');
  });

  test('anonymous requests omit Authorization', () async {
    await client().albumWithTracks('2001');
    await client().albumWithTracks('2001', token: '   ');
    for (final request in requests) {
      expect(request.headers.containsKey('Authorization'), isFalse);
    }
  });

  test('HTTP errors map to readable exceptions without the token', () async {
    const token = 'super-secret-token-value';
    await expectLater(
      client().albumWithTracks('401', token: token),
      throwsA(
        isA<YandexMusicException>()
            .having((e) => e.statusCode, 'statusCode', 401)
            .having((e) => e.message, 'message', contains('401'))
            .having((e) => e.message, 'message', isNot(contains(token))),
      ),
    );
    await expectLater(
      client().albumWithTracks('451', token: token),
      throwsA(
        isA<YandexMusicException>()
            .having((e) => e.statusCode, 'statusCode', 451)
            .having((e) => e.message, 'message', contains('451'))
            .having((e) => e.message, 'message', isNot(contains(token))),
      ),
    );
    await expectLater(
      client().albumWithTracks('999', token: token),
      throwsA(
        isA<YandexMusicException>()
            .having((e) => e.statusCode, 'statusCode', 404)
            .having((e) => e.message, 'message', isNot(contains(token))),
      ),
    );
  });

  test('yandexApiBaseUrlFromEnvironment honours override', () {
    expect(
      yandexApiBaseUrlFromEnvironment(environment: {}),
      'https://api.music.yandex.net',
    );
    expect(
      yandexApiBaseUrlFromEnvironment(
        environment: {'YANDEX_MUSIC_API_BASE': 'http://127.0.0.1:8766/'},
      ),
      'http://127.0.0.1:8766',
    );
  });
}
