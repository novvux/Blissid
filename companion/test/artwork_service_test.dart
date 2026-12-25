// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/metadata/artwork_service.dart';
import 'package:blissid_companion/core/util/http_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;

void main() {
  test('writes a square JPEG cover from a 16:9 YouTube thumbnail', () async {
    final thumbnail = img.Image(width: 1280, height: 720);
    img.fill(thumbnail, color: img.ColorRgb8(10, 120, 220));
    final bytes = img.encodeJpg(thumbnail, quality: 95);
    final client = ResilientHttpClient(
      MockClient((request) async {
        if (request.url.host.contains('coverartarchive')) {
          return http.Response('not found', 404);
        }
        return http.Response.bytes(bytes, 200);
      }),
      maxAttempts: 1,
    );
    final workDir = Directory.systemTemp.createTempSync('blissid_artwork');
    addTearDown(() {
      client.close();
      workDir.deleteSync(recursive: true);
    });

    final path = await ArtworkService(client).fetch(
      workDir: workDir.path,
      releaseMbid: 'mbid-without-cover',
      youtubeThumbnail: 'https://i.ytimg.com/vi/abc/maxresdefault.jpg',
    );
    expect(path, isNotNull);
    expect(path!.endsWith('/cover.jpg'), isTrue);
    final written = File(path);
    expect(written.existsSync(), isTrue);
    final cover = img.decodeImage(written.readAsBytesSync())!;
    expect(cover.width, cover.height);
    expect(cover.width, 720);
    expect(cover.width, lessThanOrEqualTo(1024));
  });

  test('returns null when every source fails', () async {
    final client = ResilientHttpClient(
      MockClient((request) async => http.Response('nope', 404)),
      maxAttempts: 1,
    );
    final workDir = Directory.systemTemp.createTempSync('blissid_artwork');
    addTearDown(() {
      client.close();
      workDir.deleteSync(recursive: true);
    });
    final path = await ArtworkService(
      client,
    ).fetch(workDir: workDir.path, youtubeThumbnail: 'https://example.com/x.jpg');
    expect(path, isNull);
  });
}
