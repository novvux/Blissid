// SPDX-License-Identifier: GPL-3.0-or-later
import 'normalization.dart';

/// A MusicBrainz recording reduced to the fields the companion uses.
class RecordingCandidate {
  const RecordingCandidate({
    required this.mbid,
    required this.title,
    required this.artist,
    this.durationMs,
    this.album,
    this.albumArtist,
    this.releaseMbid,
    this.year,
    this.isrc,
  });

  final String mbid;
  final String title;
  final String artist;
  final int? durationMs;
  final String? album;
  final String? albumArtist;
  final String? releaseMbid;
  final int? year;
  final String? isrc;
}

class MatchDecision {
  const MatchDecision({
    required this.accepted,
    required this.confidence,
    this.candidate,
  });

  final bool accepted;
  final double confidence;
  final RecordingCandidate? candidate;
}

/// Scores MusicBrainz candidates against the cleaned YouTube values. A match
/// is accepted only above [threshold]; otherwise the YouTube values are kept
/// and the track is marked for review.
class MetadataMatcher {
  const MetadataMatcher({this.threshold = 0.72, this.durationToleranceMs = 5000});

  final double threshold;
  final int durationToleranceMs;

  double score({
    required String artist,
    required String title,
    int? sourceDurationMs,
    required RecordingCandidate candidate,
  }) {
    final titleScore = stringSimilarity(title, candidate.title);
    final artistScore = stringSimilarity(artist, candidate.artist);
    final double durationScore;
    if (sourceDurationMs == null ||
        sourceDurationMs <= 0 ||
        candidate.durationMs == null ||
        candidate.durationMs! <= 0) {
      durationScore = 0.5;
    } else {
      final diff = (sourceDurationMs - candidate.durationMs!).abs();
      durationScore = diff <= durationToleranceMs
          ? 1.0
          : diff <= durationToleranceMs * 2
          ? 0.5
          : 0.0;
    }
    return (titleScore * 0.5 + artistScore * 0.35 + durationScore * 0.15)
        .clamp(0.0, 1.0);
  }

  MatchDecision decide({
    required String artist,
    required String title,
    int? sourceDurationMs,
    required List<RecordingCandidate> candidates,
  }) {
    RecordingCandidate? best;
    var bestScore = 0.0;
    for (final candidate in candidates) {
      final score = this.score(
        artist: artist,
        title: title,
        sourceDurationMs: sourceDurationMs,
        candidate: candidate,
      );
      if (score > bestScore) {
        bestScore = score;
        best = candidate;
      }
    }
    return MatchDecision(
      accepted: best != null && bestScore >= threshold,
      confidence: bestScore,
      candidate: bestScore >= threshold ? best : null,
    );
  }
}
