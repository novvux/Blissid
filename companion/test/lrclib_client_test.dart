// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/lyrics/lrclib_client.dart';
import 'package:blissid_companion/core/util/http_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final getBody = File('test/fixtures/lrclib_get.json').readAsStringSync();

  test('parses the /get response', () async {
    final mock = MockClient((request) async {
      expect(request.url.path, '/api/get');
      expect(request.url.queryParameters['artist_name'], 'Daft Punk');
      return http.Response(getBody, 200);
    });
    final client = LrclibClient(ResilientHttpClient(mock, maxAttempts: 1));
    final result = await client.get(
      artist: 'Daft Punk',
      track: 'One More Time',
      album: 'Discovery',
      durationSec: 320,
    );
    expect(result, isNotNull);
    expect(result!.id, 987654);
    expect(result.syncedLyrics, contains('[00:12.00]'));
    expect(result.plainLyrics, contains('celebrate'));
    expect(result.isSynced, isTrue);
  });

  test('a 404 becomes a null result', () async {
    final mock = MockClient((request) async => http.Response('{}', 404));
    final client = LrclibClient(ResilientHttpClient(mock, maxAttempts: 1));
    expect(
      await client.get(artist: 'None', track: 'Nothing'),
      isNull,
    );
  });

  test('parses search results and skips malformed entries', () async {
    final mock = MockClient((request) async {
      expect(request.url.path, '/api/search');
      return http.Response('[$getBody, {"id": 1}]', 200);
    });
    final client = LrclibClient(ResilientHttpClient(mock, maxAttempts: 1));
    final results = await client.search(
      artist: 'Daft Punk',
      track: 'One More Time',
    );
    expect(results, hasLength(1));
    expect(results.first.trackName, 'One More Time');
  });

  test('empty search body yields no results', () async {
    final mock = MockClient((request) async => http.Response('', 200));
    final client = LrclibClient(ResilientHttpClient(mock, maxAttempts: 1));
    expect(
      await client.search(artist: 'A', track: 'B'),
      isEmpty,
    );
  });
}
