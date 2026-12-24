// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';
import 'dart:io';

import 'package:blissid_companion/core/metadata/metadata_service.dart';
import 'package:blissid_companion/core/metadata/title_cleaner.dart';
import 'package:blissid_companion/core/youtube/youtube_url.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses a saved yt-dlp info JSON', () {
    final text = File('test/fixtures/info_album_track.json').readAsStringSync();
    final decoded = jsonDecode(text) as Map<String, dynamic>;
    final json = <String, String>{
      for (final entry in decoded.entries) entry.key: '${entry.value}',
    };
    final info = RawTrackInfo.fromInfoJson(
      json,
      videoId: 'dQw4w9WgXcQ',
      fallbackTitle: 'Fallback',
    );
    expect(info.artist, 'Daft Punk');
    expect(info.album, 'Discovery');
    expect(info.year, 2001);
    expect(info.trackNo, 1);
    expect(info.durationMs, 320000);
    expect(info.thumbnail, contains('hqdefault'));
  });

  test('normalizes playlist URLs and rejects other URLs', () {
    expect(
      normalizePlaylistUrl(
        'https://www.youtube.com/watch?v=abc&list=PL123&index=4',
      ),
      'https://www.youtube.com/playlist?list=PL123',
    );
    expect(
      normalizePlaylistUrl('https://music.youtube.com/playlist?list=OLAK5uy_x'),
      'https://www.youtube.com/playlist?list=OLAK5uy_x',
    );
    expect(normalizePlaylistUrl('https://example.com/playlist?list=PL1'), isNull);
    expect(normalizePlaylistUrl('https://www.youtube.com/watch?v=abc'), isNull);
    expect(normalizePlaylistUrl('not a url'), isNull);
  });

  test('cleans an artist-topic title', () {
    final result = const TitleCleaner().clean(
      'One More Time',
      uploader: 'Daft Punk - Topic',
    );
    expect(result.artist, 'Daft Punk');
    expect(result.title, 'One More Time');
  });
}
