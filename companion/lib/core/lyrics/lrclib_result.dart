// SPDX-License-Identifier: GPL-3.0-or-later

/// One LRCLIB search result.
class LrclibResult {
  const LrclibResult({
    required this.id,
    required this.trackName,
    required this.artistName,
    this.albumName,
    this.durationSec,
    this.instrumental = false,
    this.plainLyrics,
    this.syncedLyrics,
  });

  final int id;
  final String trackName;
  final String artistName;
  final String? albumName;
  final int? durationSec;
  final bool instrumental;
  final String? plainLyrics;
  final String? syncedLyrics;

  bool get hasLyrics =>
      (syncedLyrics != null && syncedLyrics!.trim().isNotEmpty) ||
      (plainLyrics != null && plainLyrics!.trim().isNotEmpty);

  String? get preferred =>
      (syncedLyrics != null && syncedLyrics!.trim().isNotEmpty)
      ? syncedLyrics
      : (plainLyrics != null && plainLyrics!.trim().isNotEmpty)
      ? plainLyrics
      : null;

  bool get isSynced =>
      syncedLyrics != null && syncedLyrics!.trim().isNotEmpty;

  static LrclibResult? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final trackName = json['trackName'];
    final artistName = json['artistName'];
    if (id is! num || trackName is! String || artistName is! String) {
      return null;
    }
    return LrclibResult(
      id: id.toInt(),
      trackName: trackName,
      artistName: artistName,
      albumName: json['albumName'] as String?,
      durationSec: (json['duration'] as num?)?.toInt(),
      instrumental: json['instrumental'] == true,
      plainLyrics: json['plainLyrics'] as String?,
      syncedLyrics: json['syncedLyrics'] as String?,
    );
  }
}
