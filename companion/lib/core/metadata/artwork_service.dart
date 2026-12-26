// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import '../util/http_client.dart';
import 'cover_normalizer.dart';
import 'musicbrainz_client.dart';

/// Downloads cover art: Cover Art Archive for a matched release, otherwise the
/// YouTube thumbnail. Every downloaded image is centre-cropped to a square and
/// size-limited by [CoverNormalizer] before it is written next to the audio, so
/// the stored file, the UI preview and the embedded tag all get the same clean
/// square artwork. Returns the local file path, or null when nothing was
/// available.
class ArtworkService {
  ArtworkService(this.http, {this.normalizer = const CoverNormalizer()});

  final ResilientHttpClient http;
  final CoverNormalizer normalizer;

  Future<String?> fetch({
    required String workDir,
    String? releaseMbid,
    String? youtubeThumbnail,
    String? localThumbnailPath,
  }) async {
    final dir = Directory(workDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);

    // yt-dlp already downloads and converts the YouTube thumbnail into
    // workDir. Reuse it instead of making a second HTTP request that may be
    // rate-limited or blocked from datacenter IPs.
    if (localThumbnailPath != null && localThumbnailPath.isNotEmpty) {
      try {
        final local = File(localThumbnailPath);
        if (await local.exists()) {
          final cover = normalizer.normalize(await local.readAsBytes());
          final file = File('${dir.path}/cover.${cover.extension}');
          await file.writeAsBytes(cover.bytes, flush: true);
          return file.path;
        }
      } on Object {
        // Fall through to the remote sources.
      }
    }

    final sources = <Uri>[
      if (releaseMbid != null) MusicBrainzClient.coverArtUri(releaseMbid),
      if (youtubeThumbnail != null && youtubeThumbnail.isNotEmpty)
        Uri.parse(youtubeThumbnail),
    ];
    for (final uri in sources) {
      try {
        final bytes = await http.getBytes(
          uri,
          headers: const {'User-Agent': 'BlissidCompanion/1.0'},
        );
        if (bytes == null || bytes.isEmpty) continue;
        final cover = normalizer.normalize(bytes);
        final file = File('${dir.path}/cover.${cover.extension}');
        await file.writeAsBytes(cover.bytes, flush: true);
        return file.path;
      } on Object {
        // A failed or undecodable source must not fail the whole import.
        continue;
      }
    }
    return null;
  }
}
