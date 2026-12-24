// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';

import 'playlist_models.dart';

/// Parses `yt-dlp --flat-playlist -J` output on platforms where acquisition
/// runs through the bundled Android engine instead of the Rust CLI wrapper.
/// Mirrors the availability rules in `rust/src/youtube.rs`.
class PlaylistJson {
  const PlaylistJson._();

  static PlaylistPreview parse(String json, {int? playlistEnd}) {
    final decoded = jsonDecode(json);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Expected a yt-dlp playlist object');
    }
    final entries = <PlaylistEntryPreview>[];
    final rawEntries = decoded['entries'];
    if (rawEntries is List) {
      for (final raw in rawEntries) {
        if (raw is! Map) continue;
        final entry = _entry(Map<String, dynamic>.from(raw));
        if (entry != null) entries.add(entry);
      }
    }
    final reported = (decoded['playlist_count'] as num?)?.toInt() ??
        (rawEntries is List ? rawEntries.length : null);
    final truncated =
        (playlistEnd != null && reported != null && playlistEnd < reported) ||
        (reported != null &&
            rawEntries is List &&
            reported > rawEntries.length);
    return PlaylistPreview(
      id: '${decoded['id'] ?? 'playlist'}',
      title: '${decoded['title'] ?? 'YouTube playlist'}',
      uploader: _text(decoded['uploader']) ?? _text(decoded['channel']),
      thumbnail: _thumbnail(decoded),
      webpageUrl: _text(decoded['webpage_url']),
      entries: entries,
      reportedCount: reported,
      truncated: truncated,
    );
  }

  static PlaylistEntryPreview? _entry(Map<String, dynamic> raw) {
    final id = _text(raw['id']);
    if (id == null) return null;
    final url = _text(raw['url']);
    return PlaylistEntryPreview(
      videoId: id,
      title: _text(raw['title']) ?? 'Untitled',
      uploader: _text(raw['uploader']),
      durationSec: (raw['duration'] as num?)?.toInt(),
      url: url != null && url.startsWith('http')
          ? url
          : 'https://www.youtube.com/watch?v=$id',
      thumbnail: _thumbnail(raw),
      availability: _availability(raw),
    );
  }

  static String _availability(Map<String, dynamic> entry) {
    final title = (_text(entry['title']) ?? '').toLowerCase();
    if (title.contains('private video')) return 'private';
    if (title.contains('deleted video')) return 'unavailable';
    final live = _text(entry['live_status']);
    if (live == 'is_live' || live == 'is_upcoming') return 'live';
    return switch (_text(entry['availability']) ?? 'public') {
      'private' || 'needs_auth' => 'private',
      'premium' || 'subscriber_only' => 'members_only',
      _ => 'available',
    };
  }

  static String? _thumbnail(Map<String, dynamic> value) {
    final thumbnails = value['thumbnails'];
    if (thumbnails is List && thumbnails.isNotEmpty) {
      final last = thumbnails.last;
      if (last is Map) {
        final url = _text(last['url']);
        if (url != null) return url;
      }
    }
    return _text(value['thumbnail']);
  }

  static String? _text(Object? value) {
    if (value == null) return null;
    final text = '$value'.trim();
    if (text.isEmpty || text == 'NA' || text == 'null') return null;
    return text;
  }
}
