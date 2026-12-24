// SPDX-License-Identifier: GPL-3.0-or-later

/// A YouTube title split into the fields metadata matching needs.
class CleanTitle {
  const CleanTitle({
    required this.title,
    this.artist,
    this.featured = const [],
    this.albumHint,
  });

  final String title;
  final String? artist;
  final List<String> featured;
  final String? albumHint;

  @override
  String toString() =>
      'CleanTitle(title: $title, artist: $artist, featured: $featured)';
}

/// Removes the noise YouTube uploaders put around a track name and splits
/// `Artist - Title` when it is present.
class TitleCleaner {
  const TitleCleaner();

  static final _bracketed = RegExp(r'[\(\[\{]([^\)\]\}]*)[\)\]\}]');
  static final _noise = RegExp(
    r'\b(official\s*(music\s*)?(video|audio|lyric[s]?|visuali[sz]er)|'
    r'lyric[s]?\s*video|music\s*video|audio\s*only|m/?v|hd|hq|4k|8k|'
    r'explicit|clean|color\s*coded|remaster(ed)?(\s*\d{4})?|'
    r'full\s*album|free\s*download|out\s*now|premiere|lyrics?)\b',
    caseSensitive: false,
  );
  static final _feat = RegExp(
    r'(?:feat\.?|ft\.?|featuring)\s+([^\)\]\}\|]+)',
    caseSensitive: false,
  );
  static final _trackNumber = RegExp(r'^\s*\d{1,3}\s*[-\.\)]\s+');
  static final _separator = RegExp(r'\s+[-\u2013\u2014]\s+');
  static final _trailingPipe = RegExp(r'\s*\|\s*.*$');
  static final _junk = RegExp(r'[\s\-–—,;:/]+$');

  CleanTitle clean(String rawTitle, {String? uploader}) {
    var title = rawTitle.replaceAll(RegExp(r'\s+'), ' ').trim();
    final channel = uploader?.trim() ?? '';
    final topic = channel.toLowerCase().endsWith(' - topic');
    final topicArtist = topic
        ? channel.substring(0, channel.length - ' - topic'.length).trim()
        : null;

    final featured = <String>[];
    for (final match in _feat.allMatches(title)) {
      final value = match.group(1)!.trim();
      if (value.isNotEmpty) featured.add(value);
    }

    // Drop bracketed segments that are pure noise, keeping bracketed text that
    // carries a featured artist (normalized) or meaningful words.
    title = title.replaceAllMapped(_bracketed, (match) {
      final inner = match.group(1)!.trim();
      if (_feat.hasMatch(inner)) {
        return ' feat. ${_feat.firstMatch(inner)!.group(1)!.trim()} ';
      }
      if (_noise.hasMatch(inner) && !_hasMeaningfulWords(inner)) return ' ';
      if (_noise.hasMatch(inner)) return ' ';
      return ' $inner ';
    });

    // A trailing "| Official Video" style suffix.
    final pipe = _trailingPipe.firstMatch(title);
    if (pipe != null && _noise.hasMatch(pipe.group(0)!)) {
      title = title.substring(0, pipe.start);
    }

    title = title.replaceAll(_trackNumber, '').trim();
    title = title.replaceAll(RegExp(r'\s+'), ' ').trim();

    String? artist = topicArtist;
    var track = title;
    final separator = _separator.firstMatch(title);
    if (separator != null) {
      final left = title.substring(0, separator.start).trim();
      final right = title.substring(separator.end).trim();
      if (left.isNotEmpty && right.isNotEmpty && !_looksLikeAlbumOnly(left)) {
        artist ??= left;
        track = right;
      }
    }
    track = track.replaceAll(_junk, '').trim();
    if (track.isEmpty) track = rawTitle.trim();

    return CleanTitle(
      title: track,
      artist: artist,
      featured: featured,
      albumHint: null,
    );
  }

  static bool _hasMeaningfulWords(String value) {
    final stripped = value.replaceAll(_noise, '').replaceAll(RegExp(r'[\s\-–—,;:/]+'), '');
    return stripped.isNotEmpty;
  }

  static bool _looksLikeAlbumOnly(String value) {
    // "Album - 01 Track" is still a split; nothing to reject yet.
    return value.length > 120;
  }
}
