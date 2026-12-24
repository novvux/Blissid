// SPDX-License-Identifier: GPL-3.0-or-later
import '../lyrics/lrclib_client.dart';
import '../lyrics/lyrics_matcher.dart';
import '../lyrics/lrclib_result.dart';
import '../util/http_client.dart';

class LyricsLookup {
  const LyricsLookup({this.match, this.error});

  final LyricsMatch? match;
  final String? error;

  bool get found => match != null;
}

/// LRCLIB lookup with a direct `/get` request followed by `/search`, and a
/// strict confidence threshold. Lyrics are optional, so network failures are
/// reported but never abort an import.
class LyricsService {
  LyricsService({
    required this.client,
    this.matcher = const LyricsMatcher(),
  });

  final LrclibClient client;
  final LyricsMatcher matcher;

  Future<LyricsLookup> fetch({
    required String artist,
    required String title,
    String? album,
    int? durationSec,
  }) async {
    try {
      final direct = await client.get(
        artist: artist,
        track: title,
        album: album,
        durationSec: durationSec,
      );
      if (direct != null && direct.hasLyrics) {
        final best = matcher.best(
          artist: artist,
          title: title,
          durationSec: durationSec,
          candidates: [direct],
        );
        if (best != null) return LyricsLookup(match: best);
      }
      final candidates = await client.search(
        artist: artist,
        track: title,
        album: album,
      );
      final best = matcher.best(
        artist: artist,
        title: title,
        durationSec: durationSec,
        candidates: candidates,
      );
      return LyricsLookup(match: best);
    } on NetworkException catch (error) {
      return LyricsLookup(error: error.message);
    }
  }

  Future<LyricsLookup> pick(
    LrclibResult result, {
    required String artist,
    required String title,
    int? durationSec,
  }) async {
    final best = matcher.best(
      artist: artist,
      title: title,
      durationSec: durationSec,
      candidates: [result],
    );
    return LyricsLookup(match: best);
  }
}
