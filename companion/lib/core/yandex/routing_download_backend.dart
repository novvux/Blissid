// SPDX-License-Identifier: GPL-3.0-or-later
import '../youtube/download_backend.dart';
import '../youtube/playlist_models.dart';
import 'yandex_download_backend.dart';
import 'yandex_music_url.dart';

/// Sends Yandex Music URLs/downloads to [YandexDownloadBackend] and everything
/// else to the existing YouTube/yt-dlp backend. Both share the
/// `.blissid-download-cancel` marker convention.
class RoutingDownloadBackend implements DownloadBackend {
  RoutingDownloadBackend({required this.youtube, required this.yandex});

  final DownloadBackend youtube;
  final YandexDownloadBackend yandex;

  @override
  Future<PlaylistPreview> resolve(
    String url, {
    int? playlistEnd,
    String? cookiesFile,
    String? proxy,
  }) {
    if (isYandexMusicUrl(url)) {
      return yandex.resolve(
        url,
        playlistEnd: playlistEnd,
        cookiesFile: cookiesFile,
        proxy: proxy,
      );
    }
    return youtube.resolve(
      url,
      playlistEnd: playlistEnd,
      cookiesFile: cookiesFile,
      proxy: proxy,
    );
  }

  @override
  Future<DownloadedEntry> download(
    PlaylistEntryPreview entry, {
    required String workDir,
    required String audioFormat,
    required String audioQuality,
    String? cookiesFile,
    String? cookiesFromBrowser,
    String? proxy,
  }) {
    if (isYandexMusicUrl(entry.url)) {
      return yandex.download(
        entry,
        workDir: workDir,
        audioFormat: audioFormat,
        audioQuality: audioQuality,
        cookiesFile: cookiesFile,
        cookiesFromBrowser: cookiesFromBrowser,
        proxy: proxy,
      );
    }
    return youtube.download(
      entry,
      workDir: workDir,
      audioFormat: audioFormat,
      audioQuality: audioQuality,
      cookiesFile: cookiesFile,
      cookiesFromBrowser: cookiesFromBrowser,
      proxy: proxy,
    );
  }

  @override
  Future<void> cancel(String workDir) async {
    try {
      await yandex.cancel(workDir);
    } finally {
      await youtube.cancel(workDir);
    }
  }
}
