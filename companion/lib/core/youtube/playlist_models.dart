// SPDX-License-Identifier: GPL-3.0-or-later
import '../../src/rust/api.dart' as ffi;

class PlaylistEntryPreview {
  const PlaylistEntryPreview({
    required this.videoId,
    required this.title,
    this.uploader,
    this.durationSec,
    required this.url,
    this.thumbnail,
    this.availability = 'available',
  });

  final String videoId;
  final String title;
  final String? uploader;
  final int? durationSec;
  final String url;
  final String? thumbnail;
  final String availability;

  bool get isAvailable => availability == 'available';

  static PlaylistEntryPreview fromDto(ffi.PlaylistEntryDto dto) {
    return PlaylistEntryPreview(
      videoId: dto.videoId,
      title: dto.title,
      uploader: dto.uploader,
      durationSec: dto.durationMs == null ? null : dto.durationMs! ~/ 1000,
      url: dto.url,
      thumbnail: dto.thumbnail,
      availability: dto.availability,
    );
  }
}

class PlaylistPreview {
  const PlaylistPreview({
    required this.id,
    required this.title,
    this.uploader,
    this.thumbnail,
    this.webpageUrl,
    required this.entries,
    this.reportedCount,
    this.truncated = false,
  });

  final String id;
  final String title;
  final String? uploader;
  final String? thumbnail;
  final String? webpageUrl;
  final List<PlaylistEntryPreview> entries;
  final int? reportedCount;
  final bool truncated;

  int get unavailableCount => entries.where((e) => !e.isAvailable).length;
  int get availableCount => entries.length - unavailableCount;

  static PlaylistPreview fromDto(ffi.PlaylistInfoDto dto) {
    return PlaylistPreview(
      id: dto.id,
      title: dto.title,
      uploader: dto.uploader,
      thumbnail: dto.thumbnail,
      webpageUrl: dto.webpageUrl,
      entries: dto.entries.map(PlaylistEntryPreview.fromDto).toList(),
      reportedCount: dto.reportedCount,
      truncated: dto.truncated,
    );
  }
}

class DownloadedEntry {
  const DownloadedEntry({
    required this.outputPath,
    this.infoJsonPath,
    this.thumbnailPath,
    this.title,
    this.durationMs,
  });

  final String outputPath;
  final String? infoJsonPath;
  final String? thumbnailPath;
  final String? title;
  final int? durationMs;
}
