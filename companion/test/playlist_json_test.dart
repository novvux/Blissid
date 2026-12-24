// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/youtube/playlist_json.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  String fixture(String name) => File('test/fixtures/$name').readAsStringSync();

  test('parses a mixed playlist and marks private/live entries', () {
    final preview = PlaylistJson.parse(fixture('ytdlp_playlist_mixed.json'));
    expect(preview.title, 'Friday Night Mix');
    expect(preview.uploader, 'Various Artists');
    expect(preview.entries, hasLength(4));
    expect(preview.availableCount, 2);
    expect(
      preview.entries.map((e) => e.availability),
      ['available', 'available', 'private', 'live'],
    );
    expect(preview.entries.first.durationSec, 320);
    expect(preview.truncated, isFalse);
  });

  test('parses a playlist full of unavailable items', () {
    final preview = PlaylistJson.parse(
      fixture('ytdlp_playlist_unavailable.json'),
    );
    expect(preview.entries, hasLength(2));
    expect(preview.availableCount, 0);
    expect(preview.entries[0].availability, 'unavailable');
    expect(preview.entries[1].availability, 'private');
  });

  test('detects truncation from a playlist limit', () {
    final preview = PlaylistJson.parse(
      fixture('ytdlp_playlist_mixed.json'),
      playlistEnd: 2,
    );
    expect(preview.truncated, isTrue);
  });

  test('rejects a non-object payload', () {
    expect(() => PlaylistJson.parse('[]'), throwsA(isA<FormatException>()));
  });
}
