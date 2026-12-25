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
    final tracks = await client.artistTracks(
      artistId,
      page: 0,
      pageSize: limit < 1 ? 1 : limit,
      token: token,
    );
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
}
