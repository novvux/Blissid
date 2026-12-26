// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/metadata/artwork_service.dart';
import 'package:blissid_companion/core/metadata/metadata_service.dart';
import 'package:blissid_companion/core/metadata/musicbrainz_client.dart';
import 'package:blissid_companion/core/util/http_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('does not assign a track number from the playlist position', () async {
    final client = ResilientHttpClient(
      MockClient((request) async => http.Response('{}', 200)),
      maxAttempts: 1,
    );
    final workDir = Directory.systemTemp.createTempSync('blissid_meta');
    addTearDown(() {
      client.close();
      workDir.deleteSync(recursive: true);
    });
    final service = MetadataService(
      musicBrainz: MusicBrainzClient(
        client,
        userAgent: 'test',
        minInterval: Duration.zero,
        sleep: (_) async {},
      ),
      artwork: ArtworkService(client),
    );

    final fromPosition = await service.enrich(
      info: RawTrackInfo.fromInfoJson(
        const {'title': 'Six Shooter', 'uploader': 'Coyote Kisses'},
        videoId: 'vid1',
        fallbackTitle: 'Six Shooter',
        position: 94,
      ),
      workDir: workDir.path,
      treatAsAlbum: false,
    );
    expect(fromPosition.metadata.trackNo, isNull);

    final explicit = await service.enrich(
      info: RawTrackInfo.fromInfoJson(
        const {'title': 'Six Shooter', 'track_number': '7'},
        videoId: 'vid2',
        fallbackTitle: 'Six Shooter',
        position: 94,
      ),
      workDir: workDir.path,
      treatAsAlbum: false,
    );
    expect(explicit.metadata.trackNo, 7);
  });
}
