// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';

import '../util/http_client.dart';
import 'metadata_matcher.dart';

class ReleaseDetails {
  const ReleaseDetails({
    required this.mbid,
    required this.title,
    this.artist,
    this.year,
    this.trackCount,
  });

  final String mbid;
  final String title;
  final String? artist;
  final int? year;
  final int? trackCount;
}

/// MusicBrainz web service client. The API is free but requires a descriptive
/// User-Agent and at most one request per second.
class MusicBrainzClient {
  MusicBrainzClient(
    this.http, {
    required this.userAgent,
    this.minInterval = const Duration(seconds: 1),
    DateTime Function()? clock,
    Future<void> Function(Duration)? sleep,
  }) : _clock = clock ?? DateTime.now,
       _sleep = sleep ?? Future<void>.delayed;

  static const _base = 'https://musicbrainz.org/ws/2';

  final ResilientHttpClient http;
  final String userAgent;
  final Duration minInterval;
  final DateTime Function() _clock;
  final Future<void> Function(Duration) _sleep;
  DateTime? _lastRequest;

  Future<void> _throttle() async {
    final last = _lastRequest;
    if (last != null) {
      final elapsed = _clock().difference(last);
      if (elapsed < minInterval) {
        await _sleep(minInterval - elapsed);
      }
    }
    _lastRequest = _clock();
  }

  Map<String, String> get _headers => {
    'User-Agent': userAgent,
    'Accept': 'application/json',
  };

  Future<List<RecordingCandidate>> searchRecording({
    required String artist,
    required String title,
    int? durationMs,
  }) async {
    if (title.trim().isEmpty) return const [];
    final query = [
      if (artist.trim().isNotEmpty)
        'artist:"${_escape(artist)}"',
      'recording:"${_escape(title)}"',
    ].join(' AND ');
    final uri = Uri.parse('$_base/recording').replace(
      queryParameters: {'query': query, 'fmt': 'json', 'limit': '5'},
    );
    await _throttle();
    final json = await http.getJson(uri, headers: _headers);
    final recordings = json['recordings'];
    if (recordings is! List) return const [];
    final out = <RecordingCandidate>[];
    for (final raw in recordings) {
      if (raw is! Map) continue;
      final candidate = _parseRecording(raw, durationMs);
      if (candidate != null) out.add(candidate);
    }
    return out;
  }

  Future<ReleaseDetails?> getRelease(String mbid) async {
    final uri = Uri.parse('$_base/release/$mbid').replace(
      queryParameters: {'fmt': 'json', 'inc': 'artist-credits'},
    );
    await _throttle();
    try {
      final json = await http.getJson(uri, headers: _headers);
      return ReleaseDetails(
        mbid: mbid,
        title: json['title'] as String? ?? 'Unknown Album',
        artist: _artistCredit(json['artist-credit']),
        year: _year(json['date'] as String?),
        trackCount: (json['track-count'] as num?)?.toInt(),
      );
    } on NetworkException {
      return null;
    }
  }

  static String _escape(String value) =>
      value.replaceAll(RegExp(r'["\\]'), ' ').trim();

  static String? _artistCredit(Object? credit) {
    if (credit is! List) return null;
    final names = <String>[];
    for (final part in credit) {
      if (part is Map && part['name'] is String) {
        names.add(part['name'] as String);
      }
    }
    return names.isEmpty ? null : names.join(', ');
  }

  static int? _year(String? date) {
    if (date == null || date.length < 4) return null;
    return int.tryParse(date.substring(0, 4));
  }

  RecordingCandidate? _parseRecording(Map raw, int? durationMs) {
    final mbid = raw['id'];
    final title = raw['title'];
    if (mbid is! String || title is! String) return null;
    final artist = _artistCredit(raw['artist-credit']) ?? '';
    final releases = raw['releases'];
    Map? release;
    if (releases is List && releases.isNotEmpty && releases.first is Map) {
      release = releases.first as Map;
    }
    final isrcs = raw['isrcs'];
    final length = (raw['length'] as num?)?.toInt();
    return RecordingCandidate(
      mbid: mbid,
      title: title,
      artist: artist,
      durationMs: length ?? durationMs,
      album: release?['title'] as String?,
      albumArtist: release == null ? null : _artistCredit(release['artist-credit']),
      releaseMbid: release?['id'] as String?,
      year: release == null ? null : _year(release['date'] as String?),
      isrc: isrcs is List && isrcs.isNotEmpty ? '${isrcs.first}' : null,
    );
  }

  /// Cover Art Archive front image URL for a release.
  static Uri coverArtUri(String releaseMbid) =>
      Uri.parse('https://coverartarchive.org/release/$releaseMbid/front-500');

  /// Encodes a JSON body for diagnostics/tests.
  static String describe(RecordingCandidate candidate) => jsonEncode({
    'mbid': candidate.mbid,
    'title': candidate.title,
    'artist': candidate.artist,
    'durationMs': candidate.durationMs,
  });
}
