// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/metadata/musicbrainz_client.dart';
import 'package:blissid_companion/core/util/http_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('parses a saved MusicBrainz recording response', () async {
    final body = File(
      'test/fixtures/musicbrainz_recording.json',
    ).readAsStringSync();
    final mock = MockClient((request) async {
      expect(request.url.host, 'musicbrainz.org');
      expect(request.headers['User-Agent'], contains('Blissid'));
      return http.Response(body, 200);
    });
    final client = MusicBrainzClient(
      ResilientHttpClient(mock, maxAttempts: 1),
      userAgent: 'BlissidCompanion/1.0 (test)',
      minInterval: Duration.zero,
      sleep: (_) async {},
    );
    final results = await client.searchRecording(
      artist: 'Daft Punk',
      title: 'One More Time',
      durationMs: 320000,
    );
    expect(results, hasLength(2));
    expect(results.first.title, 'One More Time');
    expect(results.first.album, 'Discovery');
    expect(results.first.releaseMbid, '33333333-3333-3333-3333-333333333333');
    expect(results.first.year, 2001);
    expect(results.first.isrc, 'GBDUW0000059');
    expect(results.first.durationMs, 320000);
  });

  test('a server error is retried then surfaced as a network exception', () async {
    var calls = 0;
    final mock = MockClient((request) async {
      calls++;
      return http.Response('nope', 500);
    });
    final client = MusicBrainzClient(
      ResilientHttpClient(
        mock,
        maxAttempts: 3,
        delay: (_) async {},
        random: null,
      ),
      userAgent: 'test',
      minInterval: Duration.zero,
      sleep: (_) async {},
    );
    await expectLater(
      client.searchRecording(artist: 'A', title: 'B'),
      throwsA(isA<NetworkException>()),
    );
    expect(calls, 3);
  });

  test('a 404 from the cover art archive is not fatal', () async {
    final mock = MockClient((request) async => http.Response('missing', 404));
    final httpClient = ResilientHttpClient(mock, maxAttempts: 1);
    final bytes = await httpClient.getBytes(
      MusicBrainzClient.coverArtUri('release-id'),
    );
    expect(bytes, isNull);
  });
}
