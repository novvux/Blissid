// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';

import '../db/app_database.dart';
import 'track_metadata.dart';

TrackMetadata trackMetadataFromRow(Track track) => TrackMetadata(
  videoId: track.videoId,
  title: track.title,
  artists: track.artist
      .split(RegExp(r'\s*;\s*'))
      .where((part) => part.isNotEmpty)
      .toList(),
  album: track.album,
  albumArtist: track.albumArtist,
  trackNo: track.trackNo,
  discNo: track.discNo,
  year: track.year,
  genre: track.genre,
  isrc: track.isrc,
  mbid: track.mbid,
  durationMs: track.durationMs,
  artworkPath: track.artworkPath,
  sourceUrl: track.sourceUrl,
  metadataSource: sourceMapFromJson(track.metadataSourceJson),
);

Map<String, String> sourceMapFromJson(String json) {
  try {
    final decoded = jsonDecode(json);
    if (decoded is Map) {
      return decoded.map((key, value) => MapEntry('$key', '$value'));
    }
  } on FormatException {
    // Ignore malformed provenance.
  }
  return const {};
}

Set<String> manualFieldsFromJson(String json) => {
  for (final entry in sourceMapFromJson(json).entries)
    if (entry.value == 'manual') entry.key,
};

String provenanceJson(Map<String, String> source) => jsonEncode(source);
