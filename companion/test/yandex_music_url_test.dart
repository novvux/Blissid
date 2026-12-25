// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:blissid_companion/core/yandex/yandex_music_url.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseYandexMusicUrl', () {
    test('parses album and album/track URLs across yandex zones', () {
      final album = parseYandexMusicUrl('https://music.yandex.ru/album/12345');
      expect(album!.type, YandexRefType.album);
      expect(album.albumId, '12345');
      expect(album.canonicalUrl, 'https://music.yandex.ru/album/12345');

      for (final host in ['ru', 'by', 'kz']) {
        final track = parseYandexMusicUrl(
          'https://music.yandex.$host/album/12345/track/67890?utm_source=x',
        );
        expect(track!.type, YandexRefType.track);
        expect(track.albumId, '12345');
        expect(track.trackId, '67890');
        expect(
          track.canonicalUrl,
          'https://music.yandex.ru/album/12345/track/67890',
        );
      }

      final schemeLess = parseYandexMusicUrl('music.yandex.by/album/777');
      expect(schemeLess!.albumId, '777');
    });

    test('parses track, artist and playlist URLs', () {
      final track = parseYandexMusicUrl('https://music.yandex.ru/track/555');
      expect(track!.type, YandexRefType.track);
      expect(track.trackId, '555');
      expect(track.albumId, isNull);

      for (final input in [
        'https://music.yandex.ru/artist/1001',
        'https://music.yandex.ru/artist/1001/albums',
        'https://music.yandex.kz/artist/1001?from=web',
      ]) {
        final artist = parseYandexMusicUrl(input);
        expect(artist!.type, YandexRefType.artist, reason: input);
        expect(artist.artistId, '1001');
        expect(
          artist.canonicalUrl,
          'https://music.yandex.ru/artist/1001',
        );
      }

      final playlist = parseYandexMusicUrl(
        'https://music.yandex.by/users/fixture/playlists/7',
      );
      expect(playlist!.type, YandexRefType.playlist);
      expect(playlist.user, 'fixture');
      expect(playlist.playlistKind, '7');
      expect(
        playlist.canonicalUrl,
        'https://music.yandex.ru/users/fixture/playlists/7',
      );
    });

    test('rejects foreign and malformed URLs', () {
      for (final input in [
        '',
        'https://www.youtube.com/watch?v=abc',
        'https://music.yandex.com/album/123',
        'https://music.yandex.ru/album/abc',
        'https://music.yandex.ru/album/123/track/xyz',
        'https://music.yandex.ru/artist/notanid',
        'https://music.yandex.ru/artist/1001/tracks',
        'https://music.yandex.ru/users/fixture/playlists/abc',
        'https://music.yandex.ru/users/fixture/albums/7',
        'ftp://music.yandex.ru/album/123',
      ]) {
        expect(parseYandexMusicUrl(input), isNull, reason: input);
      }
    });
  });

  test('parseYandexArtistInput accepts artist URLs and bare ids', () {
    for (final input in [
      '1001',
      'https://music.yandex.ru/artist/1001',
      'https://music.yandex.by/artist/1001/albums',
      'music.yandex.kz/artist/1001',
    ]) {
      expect(
        parseYandexArtistInput(input),
        'https://music.yandex.ru/artist/1001',
        reason: input,
      );
    }
    for (final input in [
      '',
      'not a url',
      'https://music.yandex.ru/album/2001',
      'https://music.yandex.ru/users/fixture/playlists/7',
      'https://www.youtube.com/@fixture',
    ]) {
      expect(parseYandexArtistInput(input), isNull, reason: input);
    }
  });
}
