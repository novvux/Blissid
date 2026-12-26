// SPDX-License-Identifier: GPL-3.0-or-later
import '../yandex/yandex_music_client.dart';
import '../yandex/yandex_music_url.dart';
import 'subscription_source.dart';

/// Yandex Music artist subscriptions backed by `/artists/{id}/tracks`.
/// The subscription ref is `https://music.yandex.ru/artist/<id>`; a bare
/// numeric id is also accepted on add. New track detection uses the Yandex
/// track id as `item_key`.
class YandexSubscriptionSource implements SubscriptionSource {
  YandexSubscriptionSource({
    this.client,
    required this.tokenProvider,
  });

  /// Null only for URL-only CLI commands (add/list/remove) that never fetch.
  final YandexMusicClient? client;
  final Future<String?> Function() tokenProvider;

  @override
  String get kind => 'yandex';

  @override
  ResolvedSubscriptionRef? resolveRef(String input) {
    final canonical = parseYandexArtistInput(input);
    if (canonical == null) return null;
    final artistId = parseYandexMusicUrl(canonical)?.artistId;
    if (artistId == null) return null;
    return ResolvedSubscriptionRef(
      ref: canonical,
      suggestedName: 'Yandex artist $artistId',
    );
  }

  @override
  Future<SourceFetch> fetchTracks({
    required String ref,
    required int limit,
    String? cookiesFile,
    String? proxy,
    bool fullDiscography = false,
  }) async {
    final trimmed = ref.trim();
    final artistId =
        parseYandexMusicUrl(trimmed)?.artistId ??
        (RegExp(r'^\d+$').hasMatch(trimmed) ? trimmed : null);
    if (artistId == null) {
      throw const FormatException('Not a Yandex Music artist reference');
    }
    final client = this.client;
    if (client == null) {
      throw const YandexMusicException('Yandex Music client is unavailable');
    }
    final token = await tokenProvider();
    List<YandexTrack> tracks;
    if (fullDiscography) {
      tracks = await _fetchAllAlbums(client, artistId, token);
      if (tracks.isEmpty) {
        tracks = await client.artistTracks(
          artistId,
          page: 0,
          pageSize: limit < 1 ? 1 : limit,
          token: token,
        );
      }
    } else {
      tracks = await client.artistTracks(
        artistId,
        page: 0,
        pageSize: limit < 1 ? 1 : limit,
        token: token,
      );
    }
    String? name;
    try {
      name = await client.artistName(artistId, token: token);
    } on Object {
      name = null;
    }
    if ((name == null || name.trim().isEmpty) && tracks.isNotEmpty) {
      name = tracks.first.artistLine;
    }
    return SourceFetch(
      channelName: name,
      tracks: [
        for (final track in tracks)
          SourceTrack(
            itemKey: track.id,
            title: track.title,
            artist: track.artistLine,
            durationSec: track.durationSec,
            url: track.webpageUrl,
            availability: track.available ? 'available' : 'unavailable',
          ),
      ],
    );
  }

  /// Enumerates the artist's direct albums and their tracks, newest first.
  /// Unavailable albums are skipped so one bad release does not abort the
  /// whole discography pass.
  Future<List<YandexTrack>> _fetchAllAlbums(
    YandexMusicClient client,
    String artistId,
    String? token,
  ) async {
    const pageSize = 100;
    final albums = <YandexAlbum>[];
    final seenAlbumIds = <String>{};
    for (var page = 0; page < 20; page++) {
      final batch = await client.artistAlbums(
        artistId,
        page: page,
        pageSize: pageSize,
        token: token,
      );
      for (final album in batch) {
        if (seenAlbumIds.add(album.id)) albums.add(album);
      }
      if (batch.length < pageSize) break;
    }
    final tracks = <YandexTrack>[];
    final seenTrackIds = <String>{};
    for (final album in albums) {
      try {
        final full = await client.albumWithTracks(album.id, token: token);
        for (final track in full.tracks) {
          if (seenTrackIds.add(track.id)) tracks.add(track);
        }
      } on Object {
        continue;
      }
    }
    return tracks;
  }
}
