// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import '../util/http_client.dart';

/// Browser-like UA used for every Yandex Music API request.
const yandexBrowserUserAgent =
    'Mozilla/5.0 (X11; Linux x86_64; rv:160.0) Gecko/20100101 Firefox/160.0';

/// Desktop client id the external `yandex_music_downloader` sends; including
/// it keeps the API behaviour consistent with the tool.
const yandexMusicClientHeader = 'YandexMusicDesktopAppWindows/5.23.2';

const defaultYandexApiBaseUrl = 'https://api.music.yandex.net';

/// Allows pointing the API client at a local fixture server in tests/e2e via
/// `YANDEX_MUSIC_API_BASE`; defaults to the real API.
String yandexApiBaseUrlFromEnvironment({Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  final override = env['YANDEX_MUSIC_API_BASE']?.trim();
  if (override != null && override.isNotEmpty) {
    return override.replaceAll(RegExp(r'/+$'), '');
  }
  return defaultYandexApiBaseUrl;
}

class YandexMusicException implements Exception {
  const YandexMusicException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class YandexTrack {
  const YandexTrack({
    required this.id,
    required this.title,
    required this.artists,
    this.albumId,
    this.albumTitle,
    this.albumArtists = const [],
    this.durationMs,
    this.year,
    this.trackNumber,
    this.genre,
    this.coverUri,
    this.available = true,
  });

  final String id;
  final String title;
  final List<String> artists;
  final String? albumId;
  final String? albumTitle;
  final List<String> albumArtists;
  final int? durationMs;
  final int? year;
  final int? trackNumber;
  final String? genre;
  final String? coverUri;
  final bool available;

  String get artistLine =>
      artists.isEmpty ? 'Unknown Artist' : artists.join(', ');

  String get albumArtistLine =>
      albumArtists.isEmpty ? artistLine : albumArtists.join(', ');

  int? get durationSec =>
      durationMs == null ? null : (durationMs! / 1000).round();

  /// URL the downloader accepts (`/album/<id>/track/<id>` when album is
  /// known, otherwise the internal `/track/<id>` form).
  String get webpageUrl =>
      albumId != null && albumId!.isNotEmpty
          ? 'https://music.yandex.ru/album/$albumId/track/$id'
          : 'https://music.yandex.ru/track/$id';
}

class YandexAlbum {
  const YandexAlbum({
    required this.id,
    required this.title,
    this.artists = const [],
    this.year,
    this.genre,
    this.coverUri,
    this.tracks = const [],
  });

  final String id;
  final String title;
  final List<String> artists;
  final int? year;
  final String? genre;
  final String? coverUri;
  final List<YandexTrack> tracks;

  String get artistLine =>
      artists.isEmpty ? 'Unknown Artist' : artists.join(', ');
}

class YandexPlaylist {
  const YandexPlaylist({
    required this.title,
    this.owner,
    this.kind,
    this.tracks = const [],
  });

  final String title;
  final String? owner;
  final String? kind;
  final List<YandexTrack> tracks;
}

/// Minimal Yandex Music API client (artists, albums, tracks, playlists).
/// Token is optional: listing may work anonymously depending on the endpoint
/// and network; the downloader itself always requires a token.
class YandexMusicClient {
  YandexMusicClient(
    this.http, {
    String? baseUrl,
    this.userAgent = yandexBrowserUserAgent,
  }) : baseUrl = (baseUrl ?? defaultYandexApiBaseUrl).replaceAll(
         RegExp(r'/+$'),
         '',
       );

  final ResilientHttpClient http;
  final String baseUrl;
  final String userAgent;

  Map<String, String> _headers(String? token) => {
    'User-Agent': userAgent,
    'Accept': 'application/json',
    'X-Yandex-Music-Client': yandexMusicClientHeader,
    if (token != null && token.trim().isNotEmpty)
      'Authorization': 'OAuth ${token.trim()}',
  };

  Uri _uri(String path, [Map<String, String>? query]) {
    final base = Uri.parse('$baseUrl$path');
    if (query == null || query.isEmpty) return base;
    return base.replace(queryParameters: query);
  }

  Future<Map<String, dynamic>> _getJson(Uri uri, String? token) async {
    try {
      return await http.getJson(uri, headers: _headers(token));
    } on NetworkException catch (error) {
      final status = error.statusCode;
      if (status == 401) {
        throw YandexMusicException(
          'Yandex Music rejected the token (HTTP 401). Set a valid token in '
          'Settings → Yandex Music.',
          statusCode: status,
        );
      }
      if (status == 451) {
        throw YandexMusicException(
          'Yandex Music API returned HTTP 451 (content unavailable for legal '
          'reasons from this network). A token/proxy may be required.',
          statusCode: status,
        );
      }
      throw YandexMusicException(
        'Yandex Music API request failed'
        '${status == null ? '' : ' (HTTP $status)'}: ${error.message}',
        statusCode: status,
      );
    }
  }

  Future<YandexAlbum> albumWithTracks(String albumId, {String? token}) async {
    final response = await _getJson(
      _uri('/albums/$albumId/with-tracks'),
      token,
    );
    final result = response['result'];
    if (result is! Map) {
      throw const YandexMusicException('Yandex Music returned an empty album');
    }
    return _parseAlbum(Map<String, dynamic>.from(result), idFallback: albumId);
  }

  Future<YandexTrack?> track(String trackId, {String? token}) async {
    final response = await _getJson(_uri('/tracks/$trackId'), token);
    final result = response['result'];
    Map? raw;
    if (result is List && result.isNotEmpty && result.first is Map) {
      raw = result.first as Map;
    } else if (result is Map) {
      if (result['track'] is Map) {
        raw = result['track'] as Map;
      } else {
        raw = result;
      }
    }
    if (raw == null) return null;
    return _parseTrack(Map<String, dynamic>.from(raw), idFallback: trackId);
  }

  Future<List<YandexTrack>> artistTracks(
    String artistId, {
    int page = 0,
    int pageSize = 30,
    String? token,
  }) async {
    final response = await _getJson(
      _uri('/artists/$artistId/tracks', {
        'page': '$page',
        'page-size': '$pageSize',
      }),
      token,
    );
    final result = response['result'];
    final rawTracks = result is Map
        ? result['tracks']
        : (result is List ? result : null);
    if (rawTracks is! List) return const [];
    return _parseTrackList(rawTracks);
  }

  Future<List<YandexAlbum>> artistAlbums(
    String artistId, {
    int page = 0,
    int pageSize = 30,
    String? token,
  }) async {
    final response = await _getJson(
      _uri('/artists/$artistId/direct-albums', {
        'page': '$page',
        'page-size': '$pageSize',
      }),
      token,
    );
    final result = response['result'];
    final rawAlbums = result is Map
        ? (result['albums'] ?? result['direct-albums'])
        : (result is List ? result : null);
    if (rawAlbums is! List) return const [];
    final albums = <YandexAlbum>[];
    for (final raw in rawAlbums) {
      if (raw is Map) {
        albums.add(_parseAlbum(Map<String, dynamic>.from(raw)));
      }
    }
    return albums;
  }

  Future<YandexPlaylist> playlist(
    String user,
    String kind, {
    String? token,
  }) async {
    final response = await _getJson(
      _uri('/users/$user/playlists/$kind'),
      token,
    );
    final result = response['result'];
    if (result is! Map) {
      throw const YandexMusicException(
        'Yandex Music returned an empty playlist',
      );
    }
    final map = Map<String, dynamic>.from(result);
    final ownerRaw = map['owner'];
    final owner = ownerRaw is Map ? _text(ownerRaw['login']) : null;
    return YandexPlaylist(
      title: _text(map['title']) ?? 'Yandex playlist',
      owner: owner,
      kind: kind,
      tracks: _parseTrackList(
        map['tracks'] is List ? map['tracks'] as List : const [],
      ),
    );
  }

  /// Artist display name from `brief-info`; null when the payload has none.
  Future<String?> artistName(String artistId, {String? token}) async {
    final response = await _getJson(
      _uri('/artists/$artistId/brief-info'),
      token,
    );
    final result = response['result'];
    if (result is Map) {
      final artist = result['artist'];
      if (artist is Map) {
        final name = _text(artist['name']);
        if (name != null) return name;
      }
      final name = _text(result['name']);
      if (name != null) return name;
    }
    return null;
  }

  // --- parsing --------------------------------------------------------------

  static String? _text(Object? value) {
    if (value == null) return null;
    final text = '$value'.trim();
    if (text.isEmpty || text == 'null' || text == 'NA') return null;
    return text;
  }

  static int? _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.round();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  static List<String> _names(Object? value) {
    if (value is! List) return const [];
    final names = <String>[];
    for (final item in value) {
      final name = item is Map
          ? _text(item['name'])
          : _text(item);
      if (name != null) names.add(name);
    }
    return names;
  }

  static int? _yearFrom(Map raw) {
    final direct = _int(raw['original_release_year']) ?? _int(raw['year']);
    if (direct != null) return direct;
    final date = _text(raw['release_date']) ?? _text(raw['date']);
    if (date != null && date.length >= 4) return int.tryParse(date.substring(0, 4));
    return null;
  }

  static YandexTrack? _parseTrack(
    Map<String, dynamic> raw, {
    String? idFallback,
    YandexAlbum? albumContext,
    Map? albumOverride,
  }) {
    // Playlist entries wrap the full track in a TrackShort `track` field.
    final wrapped = raw['track'];
    if (wrapped is Map) {
      final inner = Map<String, dynamic>.from(wrapped);
      if (inner['id'] == null && raw['id'] != null) {
        inner['id'] = raw['id'];
      }
      // TrackShort can carry the album reference separately.
      if (inner['albums'] == null && raw['albums'] != null) {
        inner['albums'] = raw['albums'];
      }
      return _parseTrack(
        inner,
        idFallback: idFallback,
        albumContext: albumContext,
        albumOverride: albumOverride,
      );
    }
    final id = _text(raw['id']) ?? _text(raw['real_id']) ?? idFallback;
    if (id == null) return null;

    Map? albumRaw;
    if (raw['albums'] is List && (raw['albums'] as List).isNotEmpty) {
      final first = (raw['albums'] as List).first;
      if (first is Map) albumRaw = first;
    }
    albumRaw ??= albumOverride;

    final artists = _names(raw['artists']);
    final albumId =
        albumContext?.id ?? _text(albumRaw?['id']) ?? _text(raw['album_id']);
    final albumTitle =
        albumContext?.title ??
        _text(albumRaw?['title']) ??
        _text(raw['album_title']);
    var albumArtists = albumContext?.artists ?? _names(albumRaw?['artists']);
    if (albumArtists.isEmpty && raw['album_artists'] != null) {
      albumArtists = _names(raw['album_artists']);
    }
    final year =
        albumContext?.year ??
        (albumRaw == null ? null : _yearFrom(albumRaw)) ??
        _yearFrom(raw);
    final genre = albumContext?.genre ?? _text(albumRaw?['genre']);
    final coverUri =
        _text(raw['cover_uri']) ??
        _text(albumRaw?['cover_uri']) ??
        albumContext?.coverUri;
    final position = raw['track_position'] is Map
        ? raw['track_position'] as Map
        : (albumRaw?['track_position'] is Map
              ? albumRaw!['track_position'] as Map
              : null);
    final trackNumber =
        _int(position?['index']) ?? _int(raw['track_number']);
    return YandexTrack(
      id: id,
      title: _text(raw['title']) ?? 'Untitled',
      artists: artists,
      albumId: albumId,
      albumTitle: albumTitle,
      albumArtists: albumArtists,
      durationMs: _int(raw['duration_ms']),
      year: year,
      trackNumber: trackNumber,
      genre: genre,
      coverUri: coverUri,
      available: raw['available'] != false && raw['error'] == null,
    );
  }

  static List<YandexTrack> _parseTrackList(
    List rawTracks, {
    YandexAlbum? albumContext,
  }) {
    final tracks = <YandexTrack>[];
    for (final raw in rawTracks) {
      if (raw is! Map) continue;
      final track = _parseTrack(
        Map<String, dynamic>.from(raw),
        albumContext: albumContext,
      );
      if (track != null) tracks.add(track);
    }
    return tracks;
  }

  static YandexAlbum _parseAlbum(
    Map<String, dynamic> raw, {
    String? idFallback,
  }) {
    final id = _text(raw['id']) ?? idFallback ?? '';
    final title = _text(raw['title']) ?? 'Unknown Album';
    final artists = _names(raw['artists']);
    final year = _yearFrom(raw);
    final genre = _text(raw['genre']);
    final coverUri = _text(raw['cover_uri']);
    final provisional = YandexAlbum(
      id: id,
      title: title,
      artists: artists,
      year: year,
      genre: genre,
      coverUri: coverUri,
    );
    final rawTracks = <Map>[];
    final volumes = raw['volumes'];
    if (volumes is List) {
      for (final volume in volumes) {
        if (volume is List) {
          for (final track in volume) {
            if (track is Map) rawTracks.add(track);
          }
        } else if (volume is Map) {
          // Some responses wrap the volume track list.
          final tracks = volume['tracks'];
          if (tracks is List) {
            for (final track in tracks) {
              if (track is Map) rawTracks.add(track);
            }
          }
        }
      }
    }
    if (rawTracks.isEmpty && raw['tracks'] is List) {
      for (final track in raw['tracks'] as List) {
        if (track is Map) rawTracks.add(track);
      }
    }
    final tracks = <YandexTrack>[];
    for (final trackRaw in rawTracks) {
      final track = _parseTrack(
        Map<String, dynamic>.from(trackRaw),
        albumContext: provisional,
      );
      if (track != null) tracks.add(track);
    }
    return YandexAlbum(
      id: id,
      title: title,
      artists: artists,
      year: year,
      genre: genre,
      coverUri: coverUri,
      tracks: tracks,
    );
  }
}
