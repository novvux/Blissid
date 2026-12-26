// SPDX-License-Identifier: GPL-3.0-or-later
import '../library/track_metadata.dart';
import '../util/http_client.dart';
import 'artwork_service.dart';
import 'metadata_matcher.dart';
import 'musicbrainz_client.dart';
import 'title_cleaner.dart';

/// The fields we can get from yt-dlp's info JSON before any matching.
class RawTrackInfo {
  const RawTrackInfo({
    required this.videoId,
    required this.title,
    this.uploader,
    this.artist,
    this.album,
    this.albumArtist,
    this.genre,
    this.thumbnail,
    this.durationMs,
    this.year,
    this.trackNo,
    this.description,
    this.position = 0,
  });

  final String videoId;
  final String title;
  final String? uploader;
  final String? artist;
  final String? album;
  final String? albumArtist;
  final String? genre;
  final String? thumbnail;
  final int? durationMs;
  final int? year;
  final int? trackNo;
  final String? description;

  /// Position in the source listing; informational only and never used as a
  /// track number.
  final int position;

  static RawTrackInfo fromInfoJson(
    Map<String, String> json, {
    required String videoId,
    required String fallbackTitle,
    int? fallbackDurationMs,
    int position = 0,
  }) {
    String? text(String key) {
      final value = json[key]?.trim();
      if (value == null || value.isEmpty || value == 'NA') return null;
      return value;
    }

    final seconds = double.tryParse(json['duration'] ?? '');
    final uploadDate = text('upload_date');
    return RawTrackInfo(
      videoId: videoId,
      title: text('track') ?? text('title') ?? fallbackTitle,
      uploader: text('uploader') ?? text('channel'),
      artist: text('artist') ?? text('creator'),
      album: text('album'),
      albumArtist: text('album_artist'),
      genre: text('genre'),
      thumbnail: text('thumbnail'),
      durationMs: seconds == null
          ? fallbackDurationMs
          : (seconds * 1000).round(),
      year: int.tryParse(json['release_year'] ?? '') ??
          (uploadDate != null && uploadDate.length >= 4
              ? int.tryParse(uploadDate.substring(0, 4))
              : null),
      trackNo: int.tryParse(json['track_number'] ?? ''),
      description: text('description'),
      position: position,
    );
  }
}

class EnrichmentResult {
  const EnrichmentResult({
    required this.metadata,
    required this.confidence,
    required this.needsReview,
  });

  final TrackMetadata metadata;
  final double confidence;
  final bool needsReview;
}

/// Turns raw YouTube values into full metadata: cleaned title, MusicBrainz
/// match with a confidence threshold, artwork and per-field provenance.
class MetadataService {
  MetadataService({
    required this.musicBrainz,
    required this.artwork,
    this.matcher = const MetadataMatcher(),
    this.cleaner = const TitleCleaner(),
  });

  final MusicBrainzClient musicBrainz;
  final ArtworkService artwork;
  final MetadataMatcher matcher;
  final TitleCleaner cleaner;

  Future<EnrichmentResult> enrich({
    required RawTrackInfo info,
    required String workDir,
    required bool treatAsAlbum,
    String? playlistTitle,
    String? localThumbnailPath,
    String? playlistUploader,
    TrackMetadata? existing,
    Set<String> manualFields = const {},
  }) async {
    final cleaned = cleaner.clean(info.title, uploader: info.uploader);
    var artist = _firstNonEmpty([
      if (existing != null && manualFields.contains('artist')) existing.artistLine,
      info.artist,
      cleaned.artist,
      info.uploader,
    ]) ?? 'Unknown Artist';
    var title = cleaned.title.trim().isEmpty ? info.title : cleaned.title;

    if (title.toLowerCase() == artist.toLowerCase()) {
      title = info.title;
    }

    RecordingCandidate? match;
    var confidence = 0.0;
    var needsReview = false;
    try {
      final candidates = await musicBrainz.searchRecording(
        artist: artist,
        title: title,
        durationMs: info.durationMs,
      );
      final decision = matcher.decide(
        artist: artist,
        title: title,
        sourceDurationMs: info.durationMs,
        candidates: candidates,
      );
      confidence = decision.confidence;
      match = decision.candidate;
      needsReview = !decision.accepted;
    } on NetworkException {
      // Matching is best-effort: keep YouTube values and flag for review.
      needsReview = true;
    }

    final provenance = <String, String>{
      'title': 'youtube',
      'artist': 'youtube',
      'album': 'youtube',
      'albumArtist': 'youtube',
    };

    if (match != null) {
      title = match.title;
      artist = match.artist.isEmpty ? artist : match.artist;
      provenance['title'] = 'musicbrainz';
      provenance['artist'] = 'musicbrainz';
    }

    final album = treatAsAlbum && playlistTitle != null
        ? playlistTitle
        : match?.album ?? info.album ?? 'Unknown Album';
    final albumArtist = treatAsAlbum
        ? (_firstNonEmpty([playlistUploader, artist]) ?? artist)
        : match?.albumArtist ?? artist;
    if (match != null) {
      provenance['album'] = 'musicbrainz';
      provenance['albumArtist'] = 'musicbrainz';
    }
    final year = info.year ?? match?.year;
    if (match?.year != null) provenance['year'] = 'musicbrainz';
    if (info.year != null) provenance['year'] = 'youtube';

    final artworkPath = await artwork.fetch(
      workDir: workDir,
      releaseMbid: match?.releaseMbid,
      youtubeThumbnail: info.thumbnail,
      localThumbnailPath: localThumbnailPath,
    );
    if (artworkPath != null) {
      provenance['artwork'] = match?.releaseMbid != null
          ? 'musicbrainz'
          : 'youtube';
    }

    var metadata = TrackMetadata(
      videoId: info.videoId,
      title: title,
      artists: _splitArtists(artist),
      album: album,
      albumArtist: albumArtist,
      // Never infer a track number from the playlist position: YouTube
      // channels and full-discography checks list uploads chronologically,
      // not in album order. Only use an explicit number from the source.
      trackNo: info.trackNo,
      discNo: 1,
      year: year,
      isrc: match?.isrc,
      mbid: match?.mbid,
      durationMs: info.durationMs ?? 0,
      artworkPath: artworkPath,
      metadataSource: provenance,
    );
    if (existing != null && manualFields.isNotEmpty) {
      metadata = TrackMetadata(
        videoId: metadata.videoId,
        title: manualFields.contains('title') ? existing.title : metadata.title,
        artists: manualFields.contains('artist')
            ? existing.artists
            : metadata.artists,
        album: manualFields.contains('album') ? existing.album : metadata.album,
        albumArtist: manualFields.contains('albumArtist')
            ? existing.albumArtist
            : metadata.albumArtist,
        trackNo: manualFields.contains('trackNo')
            ? existing.trackNo
            : metadata.trackNo,
        discNo: manualFields.contains('discNo')
            ? existing.discNo
            : metadata.discNo,
        year: manualFields.contains('year') ? existing.year : metadata.year,
        genre: manualFields.contains('genre')
            ? existing.genre
            : metadata.genre,
        isrc: manualFields.contains('isrc') ? existing.isrc : metadata.isrc,
        mbid: manualFields.contains('mbid') ? existing.mbid : metadata.mbid,
        durationMs: metadata.durationMs,
        artworkPath: manualFields.contains('artwork')
            ? existing.artworkPath
            : metadata.artworkPath,
        lyricsSynced: existing.lyricsSynced,
        lyricsPlain: existing.lyricsPlain,
        sourceUrl: existing.sourceUrl,
        metadataSource: {
          ...metadata.metadataSource,
          for (final field in manualFields) field: 'manual',
        },
      );
    }
    return EnrichmentResult(
      metadata: metadata,
      confidence: confidence,
      needsReview: needsReview,
    );
  }

  static String? _firstNonEmpty(List<String?> values) {
    for (final value in values) {
      if (value != null && value.trim().isNotEmpty) return value.trim();
    }
    return null;
  }

  static List<String> _splitArtists(String artist) {
    final parts = artist
        .split(RegExp(r'\s*(?:;|,|&|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b)\s*'))
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList();
    return parts.isEmpty ? [artist] : parts;
  }
}
