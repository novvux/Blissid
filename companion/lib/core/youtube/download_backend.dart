// SPDX-License-Identifier: GPL-3.0-or-later
import '../rust/rust_core.dart';
import 'playlist_models.dart';

/// Acquisition boundary. The real implementation goes through the Rust core;
/// widget and orchestrator tests use a fake.
abstract class DownloadBackend {
  Future<PlaylistPreview> resolve(
    String url, {
    int? playlistEnd,
    String? cookiesFile,
    String? proxy,
  });

  Future<DownloadedEntry> download(
    PlaylistEntryPreview entry, {
    required String workDir,
    required String audioFormat,
    required String audioQuality,
    String? cookiesFile,
    String? cookiesFromBrowser,
    String? proxy,
  });

  Future<void> cancel(String workDir);
}

class RustDownloadBackend implements DownloadBackend {
  RustDownloadBackend(this.rust);

  final RustCore rust;

  @override
  Future<PlaylistPreview> resolve(
    String url, {
    int? playlistEnd,
    String? cookiesFile,
    String? proxy,
  }) async {
    final dto = await rust.resolvePlaylist(
      url: url,
      playlistEnd: playlistEnd,
      cookiesFile: cookiesFile,
      proxy: proxy,
    );
    return PlaylistPreview.fromDto(dto);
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
  }) async {
    final outcome = await rust.downloadEntry(
      videoUrl: entry.url,
      outputDir: workDir,
      audioFormat: audioFormat,
      audioQuality: audioQuality,
      cookiesFile: cookiesFile,
      cookiesFromBrowser: cookiesFromBrowser,
      proxy: proxy,
    );
    return DownloadedEntry(
      outputPath: outcome.outputPath,
      infoJsonPath: outcome.infoJsonPath,
      thumbnailPath: outcome.thumbnailPath,
      title: outcome.title,
      durationMs: outcome.durationMs,
    );
  }

  @override
  Future<void> cancel(String workDir) async {
    await rust.requestDownloadCancel(workDir);
  }
}
