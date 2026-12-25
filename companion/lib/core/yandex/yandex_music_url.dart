// SPDX-License-Identifier: GPL-3.0-or-later

/// Recognised Yandex Music URL kinds.
enum YandexRefType { album, track, artist, playlist }

/// Parsed Yandex Music reference.
class YandexMusicRef {
  const YandexMusicRef({
    required this.type,
    this.albumId,
    this.trackId,
    this.artistId,
    this.user,
    this.playlistKind,
  });

  final YandexRefType type;
  final String? albumId;
  final String? trackId;
  final String? artistId;
  final String? user;
  final String? playlistKind;

  String get canonicalUrl => switch (type) {
    YandexRefType.album => 'https://music.yandex.ru/album/$albumId',
    YandexRefType.track =>
      albumId != null
          ? 'https://music.yandex.ru/album/$albumId/track/$trackId'
          : 'https://music.yandex.ru/track/$trackId',
    YandexRefType.artist => 'https://music.yandex.ru/artist/$artistId',
    YandexRefType.playlist =>
      'https://music.yandex.ru/users/$user/playlists/$playlistKind',
  };

  /// Stable key used to identify this ref in preview/DB contexts.
  String get itemKey => switch (type) {
    YandexRefType.album => 'album:$albumId',
    YandexRefType.track => 'track:$trackId',
    YandexRefType.artist => 'artist:$artistId',
    YandexRefType.playlist => 'playlist:$user:$playlistKind',
  };
}

final _digits = RegExp(r'^\d+$');

/// Parses `music.yandex.{ru,by,kz}` URLs:
/// `/album/<id>`, `/album/<id>/track/<id>`, `/artist/<id>[/albums]`,
/// `/users/<login>/playlists/<kind>` (plus `/track/<id>` internally).
YandexMusicRef? parseYandexMusicUrl(String input) {
  var trimmed = input.trim();
  if (trimmed.isEmpty) return null;
  if (!trimmed.contains('://')) trimmed = 'https://$trimmed';
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme) return null;
  if (uri.scheme != 'https' && uri.scheme != 'http') return null;
  if (!RegExp(r'^music\.yandex\.(ru|by|kz)$').hasMatch(uri.host.toLowerCase())) {
    return null;
  }
  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segments.isEmpty) return null;

  if (segments[0] == 'album' && segments.length >= 2 && _digits.hasMatch(segments[1])) {
    final albumId = segments[1];
    if (segments.length == 2) {
      return YandexMusicRef(type: YandexRefType.album, albumId: albumId);
    }
    if (segments.length == 4 &&
        segments[2] == 'track' &&
        _digits.hasMatch(segments[3])) {
      return YandexMusicRef(
        type: YandexRefType.track,
        albumId: albumId,
        trackId: segments[3],
      );
    }
    return null;
  }
  if (segments[0] == 'track' && segments.length >= 2 && _digits.hasMatch(segments[1])) {
    return YandexMusicRef(type: YandexRefType.track, trackId: segments[1]);
  }
  if (segments[0] == 'artist' && segments.length >= 2 && _digits.hasMatch(segments[1])) {
    if (segments.length == 2 || (segments.length == 3 && segments[2] == 'albums')) {
      return YandexMusicRef(type: YandexRefType.artist, artistId: segments[1]);
    }
    return null;
  }
  if (segments[0] == 'users' &&
      segments.length == 4 &&
      segments[1].isNotEmpty &&
      segments[2] == 'playlists' &&
      _digits.hasMatch(segments[3])) {
    return YandexMusicRef(
      type: YandexRefType.playlist,
      user: segments[1],
      playlistKind: segments[3],
    );
  }
  return null;
}

bool isYandexMusicUrl(String input) => parseYandexMusicUrl(input) != null;

/// Artist-only subscription input: an artist URL, `/artist/<id>/albums`, or a
/// bare numeric artist id. Returns the canonical artist URL or null.
String? parseYandexArtistInput(String input) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) return null;
  if (_digits.hasMatch(trimmed)) {
    return 'https://music.yandex.ru/artist/$trimmed';
  }
  final ref = parseYandexMusicUrl(trimmed);
  if (ref != null && ref.type == YandexRefType.artist) return ref.canonicalUrl;
  return null;
}
