// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import '../util/http_client.dart';
import 'musicbrainz_client.dart';

/// Downloads cover art: Cover Art Archive for a matched release, otherwise the
/// YouTube thumbnail. Returns the local file path, or null when nothing was
/// available.
class ArtworkService {
  ArtworkService(this.http);

  final ResilientHttpClient http;

  Future<String?> fetch({
    required String workDir,
    String? releaseMbid,
    String? youtubeThumbnail,
  }) async {
    final sources = <Uri>[
      if (releaseMbid != null) MusicBrainzClient.coverArtUri(releaseMbid),
      if (youtubeThumbnail != null && youtubeThumbnail.isNotEmpty)
        Uri.parse(youtubeThumbnail),
    ];
    final dir = Directory(workDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    for (final uri in sources) {
      try {
        final bytes = await http.getBytes(
          uri,
          headers: const {'User-Agent': 'BlissidCompanion/1.0'},
        );
        if (bytes == null || bytes.isEmpty) continue;
        final extension = _extension(bytes) ?? 'jpg';
        final file = File('${dir.path}/cover.$extension');
        await file.writeAsBytes(bytes, flush: true);
        return file.path;
      } on NetworkException {
        continue;
      }
    }
    return null;
  }

  static String? _extension(List<int> bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'jpg';
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'png';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'webp';
    }
    return null;
  }
}
