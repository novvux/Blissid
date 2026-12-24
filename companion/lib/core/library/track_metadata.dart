// SPDX-License-Identifier: GPL-3.0-or-later

/// Everything the library writer needs to place and describe one track.
class TrackMetadata {
  const TrackMetadata({
    required this.videoId,
    required this.title,
    required this.artists,
    required this.album,
    required this.albumArtist,
    this.trackNo,
    this.discNo,
    this.trackTotal,
    this.year,
    this.genre,
    this.isrc,
    this.mbid,
    required this.durationMs,
    this.artworkPath,
    this.lyricsSynced,
    this.lyricsPlain,
    this.sourceUrl,
    this.metadataSource = const {},
  });

  final String videoId;
  final String title;
  final List<String> artists;
  final String album;
  final String albumArtist;
  final int? trackNo;
  final int? discNo;
  final int? trackTotal;
  final int? year;
  final String? genre;
  final String? isrc;
  final String? mbid;
  final int durationMs;
  final String? artworkPath;
  final String? lyricsSynced;
  final String? lyricsPlain;
  final String? sourceUrl;

  /// field name -> `youtube` | `musicbrainz` | `manual`
  final Map<String, String> metadataSource;

  String get artistLine => artists.isEmpty ? 'Unknown Artist' : artists.join('; ');

  TrackMetadata copyWith({
    String? title,
    List<String>? artists,
    String? album,
    String? albumArtist,
    int? trackNo,
    int? discNo,
    int? year,
    String? genre,
    String? isrc,
    String? mbid,
    String? artworkPath,
    String? lyricsSynced,
    String? lyricsPlain,
    Map<String, String>? metadataSource,
  }) {
    return TrackMetadata(
      videoId: videoId,
      title: title ?? this.title,
      artists: artists ?? this.artists,
      album: album ?? this.album,
      albumArtist: albumArtist ?? this.albumArtist,
      trackNo: trackNo ?? this.trackNo,
      discNo: discNo ?? this.discNo,
      trackTotal: trackTotal,
      year: year ?? this.year,
      genre: genre ?? this.genre,
      isrc: isrc ?? this.isrc,
      mbid: mbid ?? this.mbid,
      durationMs: durationMs,
      artworkPath: artworkPath ?? this.artworkPath,
      lyricsSynced: lyricsSynced ?? this.lyricsSynced,
      lyricsPlain: lyricsPlain ?? this.lyricsPlain,
      sourceUrl: sourceUrl,
      metadataSource: metadataSource ?? this.metadataSource,
    );
  }
}
