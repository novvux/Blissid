// SPDX-License-Identifier: GPL-3.0-or-later
import '../metadata/normalization.dart';
import 'lrclib_result.dart';

class LyricsMatch {
  const LyricsMatch({
    required this.result,
    required this.score,
    required this.synced,
  });

  final LrclibResult result;
  final double score;
  final bool synced;

  String? get text => synced ? result.syncedLyrics : result.plainLyrics;
}

/// Scores LRCLIB candidates. A candidate whose duration differs by more than
/// five seconds from the audio is rejected outright; everything else is scored
/// on title/artist similarity and accepted only above the threshold.
class LyricsMatcher {
  const LyricsMatcher({this.threshold = 0.7, this.durationToleranceSec = 5});

  final double threshold;
  final int durationToleranceSec;

  double score({
    required String artist,
    required String title,
    int? durationSec,
    required LrclibResult candidate,
  }) {
    if (durationSec != null &&
        durationSec > 0 &&
        candidate.durationSec != null &&
        candidate.durationSec! > 0 &&
        (durationSec - candidate.durationSec!).abs() > durationToleranceSec) {
      return 0;
    }
    final titleScore = stringSimilarity(title, candidate.trackName);
    final artistScore = stringSimilarity(artist, candidate.artistName);
    final double durationScore;
    if (durationSec == null ||
        durationSec <= 0 ||
        candidate.durationSec == null) {
      durationScore = 0.5;
    } else {
      final diff = (durationSec - candidate.durationSec!).abs();
      durationScore = diff <= durationToleranceSec
          ? 1.0
          : diff <= durationToleranceSec * 2
          ? 0.5
          : 0.0;
    }
    return (titleScore * 0.5 + artistScore * 0.35 + durationScore * 0.15)
        .clamp(0.0, 1.0);
  }

  LyricsMatch? best({
    required String artist,
    required String title,
    int? durationSec,
    required List<LrclibResult> candidates,
  }) {
    LrclibResult? best;
    var bestScore = 0.0;
    for (final candidate in candidates) {
      if (!candidate.hasLyrics) continue;
      final value = score(
        artist: artist,
        title: title,
        durationSec: durationSec,
        candidate: candidate,
      );
      if (value > bestScore) {
        bestScore = value;
        best = candidate;
      }
    }
    if (best == null || bestScore < threshold) return null;
    return LyricsMatch(result: best, score: bestScore, synced: best.isSynced);
  }
}
