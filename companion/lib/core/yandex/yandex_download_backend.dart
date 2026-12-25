// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../settings/companion_settings.dart';
import '../youtube/download_backend.dart';
import '../youtube/download_control.dart';
import '../youtube/playlist_models.dart';
import 'yandex_config.dart';
import 'yandex_music_client.dart';
import 'yandex_music_url.dart';

/// Yandex Music acquisition (Linux desktop only). Listing/resolution goes
/// through the Yandex API client; downloading runs the user-supplied external
/// `yandex_music_downloader` binary once per track (album/track URL) with a
/// private config.toml next to a hardlink of the binary in the entry's
/// quarantine directory. The binary is not shipped with the companion.
///
/// The binary tags the file itself (tags, embedded cover, synced lyrics), so
/// the orchestrator runs in `preserveTags` mode for Yandex entries.
class YandexDownloadBackend implements DownloadBackend {
  YandexDownloadBackend({required this.client, required this.settingsLoader});

  final YandexMusicClient client;
  final Future<CompanionSettings> Function() settingsLoader;
  final Map<String, YandexAlbum> _albumMetadataCache = {};

  @override
  Future<PlaylistPreview> resolve(
    String url, {
    int? playlistEnd,
    String? cookiesFile,
    String? proxy,
  }) async {
    final ref = parseYandexMusicUrl(url);
    if (ref == null) {
      throw const FormatException('Not a Yandex Music URL');
    }
    final settings = await settingsLoader();
    final token = settings.yandexToken.trim().isEmpty
        ? null
        : settings.yandexToken.trim();
    switch (ref.type) {
      case YandexRefType.album:
        final album = await client.albumWithTracks(ref.albumId!, token: token);
        final all = album.tracks;
        final limited = playlistEnd != null && playlistEnd > 0
            ? all.take(playlistEnd).toList()
            : all;
        return _preview(
          id: 'yandex-album-${album.id}',
          title: album.title,
          uploader: album.artistLine,
          webpageUrl: ref.canonicalUrl,
          tracks: limited,
          reportedCount: all.length,
          truncated: limited.length < all.length,
        );
      case YandexRefType.track:
        final track = await _resolveTrackMetadata(
          ref.trackId!,
          ref.albumId,
          token,
        );
        if (track == null) {
          throw YandexMusicException('Track ${ref.trackId} was not found');
        }
        return _preview(
          id: 'yandex-track-${track.id}',
          title: track.title,
          uploader: track.artistLine,
          webpageUrl: ref.canonicalUrl,
          tracks: [track],
          reportedCount: 1,
        );
      case YandexRefType.artist:
        final pageSize = playlistEnd != null && playlistEnd > 0
            ? playlistEnd
            : 50;
        final tracks = await client.artistTracks(
          ref.artistId!,
          page: 0,
          pageSize: pageSize,
          token: token,
        );
        String? name;
        try {
          name = await client.artistName(ref.artistId!, token: token);
        } on Object {
          name = null;
        }
        final displayName =
            name ??
            (tracks.isNotEmpty ? tracks.first.artistLine : null) ??
            'Yandex artist ${ref.artistId}';
        final limited = playlistEnd != null && playlistEnd > 0
            ? tracks.take(playlistEnd).toList()
            : tracks;
        return _preview(
          id: 'yandex-artist-${ref.artistId}',
          title: displayName,
          uploader: displayName,
          webpageUrl: ref.canonicalUrl,
          tracks: limited,
          reportedCount: tracks.length,
          truncated: limited.length < tracks.length,
        );
      case YandexRefType.playlist:
        final playlist = await client.playlist(
          ref.user!,
          ref.playlistKind!,
          token: token,
        );
        final all = playlist.tracks;
        final limited = playlistEnd != null && playlistEnd > 0
            ? all.take(playlistEnd).toList()
            : all;
        return _preview(
          id: 'yandex-playlist-${ref.user}-${ref.playlistKind}',
          title: playlist.title,
          uploader: playlist.owner,
          webpageUrl: ref.canonicalUrl,
          tracks: limited,
          reportedCount: all.length,
          truncated: limited.length < all.length,
        );
    }
  }

  PlaylistPreview _preview({
    required String id,
    required String title,
    String? uploader,
    required String webpageUrl,
    required List<YandexTrack> tracks,
    int? reportedCount,
    bool truncated = false,
  }) {
    return PlaylistPreview(
      id: id,
      title: title,
      uploader: uploader,
      webpageUrl: webpageUrl,
      reportedCount: reportedCount,
      truncated: truncated,
      entries: [
        for (final track in tracks)
          PlaylistEntryPreview(
            videoId: track.id,
            title: track.title,
            uploader: track.artistLine,
            durationSec: track.durationSec,
            url: track.webpageUrl,
            thumbnail: null,
            availability: track.available ? 'available' : 'unavailable',
          ),
      ],
    );
  }

  Future<YandexTrack?> _resolveTrackMetadata(
    String trackId,
    String? albumId,
    String? token,
  ) async {
    if (albumId != null && albumId.isNotEmpty) {
      final album = _albumMetadataCache[albumId] ??= await client
          .albumWithTracks(albumId, token: token);
      for (final track in album.tracks) {
        if (track.id == trackId) return track;
      }
    }
    return client.track(trackId, token: token);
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
    final ref = parseYandexMusicUrl(entry.url);
    final trackId = ref?.trackId ?? entry.videoId;
    if (trackId.isEmpty) {
      throw const YandexMusicException('Yandex entry has no track id');
    }
    final settings = await settingsLoader();
    final token = settings.yandexToken.trim();
    if (token.isEmpty) {
      throw const YandexMusicException(
        'Yandex Music token is not set. Add it in Settings → Yandex Music or '
        'pass --token.',
      );
    }
    final binaryPath = resolveYandexDownloaderPath(
      configured: settings.yandexDownloaderPath,
    );
    if (binaryPath == null) {
      throw const YandexMusicException(
        'yandex_music_downloader was not found. Put it in ~/.local/bin or set '
        'its path in Settings → Yandex Music.',
      );
    }

    String? albumId = ref?.albumId;
    YandexTrack? metadata;
    try {
      metadata = await _resolveTrackMetadata(trackId, albumId, token);
      albumId ??= metadata?.albumId;
    } on YandexMusicException {
      if (albumId == null) rethrow;
      metadata = null;
    }
    if (albumId == null || albumId.isEmpty) {
      throw YandexMusicException(
        'Could not resolve the Yandex album id for track $trackId',
      );
    }
    final downloadUrl =
        'https://music.yandex.ru/album/$albumId/track/$trackId';

    final dir = Directory(workDir);
    await dir.create(recursive: true);
    final toolDir = Directory(p.join(dir.path, '.yandex-tool'));
    if (await toolDir.exists()) await toolDir.delete(recursive: true);
    await toolDir.create(recursive: true);
    final exePath = p.join(toolDir.path, 'yandex_music_downloader');
    // The binary resolves config.toml next to /proc/self/exe, and a symlink
    // would resolve back to the original directory. Use a hardlink (ln) so it
    // sees this private directory; fall back to a copy on other filesystems.
    var linked = false;
    if (!Platform.isWindows) {
      try {
        final result = await Process.run(
          'ln',
          [File(binaryPath).absolute.path, exePath],
        );
        linked = result.exitCode == 0;
      } on Object {
        linked = false;
      }
    }
    if (!linked) {
      await File(binaryPath).copy(exePath);
    }
    await _chmod(exePath, '700');
    final configPath = p.join(toolDir.path, 'config.toml');
    final config = buildYandexConfig(
      token: token,
      format: yandexFormatForAudioFormat(audioFormat),
      outPath: dir.absolute.path,
    );
    await File(configPath).writeAsString(config, flush: true);
    await _chmod(configPath, '600');

    Process? process;
    var exitCode = 1;
    var stdoutText = '';
    var stderrText = '';
    var cancelled = false;
    await DownloadControl.clearCancel(workDir);
    try {
      process = await Process.start(
        exePath,
        ['-u', downloadUrl],
        workingDirectory: dir.absolute.path,
      );
      DownloadControl.writeProgress(workDir, fraction: 0.05);
      final outFuture = process.stdout.transform(utf8.decoder).join();
      final errFuture = process.stderr.transform(utf8.decoder).join();
      final exitFuture = process.exitCode;
      final cancelTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (!cancelled &&
            File(DownloadControl.cancelPath(workDir)).existsSync()) {
          cancelled = true;
          process?.kill(ProcessSignal.sigterm);
        }
      });
      try {
        final results = await Future.wait<Object>([
          outFuture,
          errFuture,
          exitFuture,
        ]);
        stdoutText = results[0] as String;
        stderrText = results[1] as String;
        exitCode = results[2] as int;
      } finally {
        cancelTimer.cancel();
      }
    } on ProcessException catch (error) {
      throw YandexMusicException(
        'Cannot run yandex_music_downloader: '
        '${maskSecret(error.message, token)}',
      );
    } finally {
      await _removePrivateToolDir(toolDir);
      await DownloadControl.clearCancel(workDir);
    }

    if (cancelled) {
      throw const YandexMusicException('download cancelled');
    }
    if (exitCode != 0) {
      throw YandexMusicException(
        _describeFailure(exitCode, stdoutText, stderrText, token),
      );
    }

    final audioFiles = _findAudioFiles(dir);
    if (audioFiles.isEmpty) {
      final tail = _tail(
        maskSecret('$stderrText\n$stdoutText'.trim(), token),
      );
      throw YandexMusicException(
        'yandex_music_downloader produced no audio file'
        '${tail.isEmpty ? '' : ': $tail'}',
      );
    }
    audioFiles.sort((a, b) {
      final byModified = b.statSync().modified.compareTo(
        a.statSync().modified,
      );
      return byModified != 0 ? byModified : a.path.compareTo(b.path);
    });
    final sourceFile = audioFiles.first;
    final extension = p
        .extension(sourceFile.path)
        .replaceFirst('.', '')
        .toLowerCase();
    final destination = File(p.join(dir.path, '$trackId.$extension'));
    if (File(sourceFile.path).absolute.path != destination.absolute.path) {
      if (await destination.exists()) await destination.delete();
      try {
        await sourceFile.rename(destination.path);
      } on FileSystemException {
        await sourceFile.copy(destination.path);
        await sourceFile.delete();
      }
    }

    final title = metadata?.title ?? entry.title;
    final artistLine =
        metadata?.artistLine ?? entry.uploader ?? 'Unknown Artist';
    final albumArtistLine =
        metadata?.albumArtistLine ?? entry.uploader ?? artistLine;
    final durationSec =
        metadata?.durationSec ?? entry.durationSec ?? 0;
    final info = <String, Object?>{
      'id': trackId,
      'title': title,
      'artist': artistLine,
      'uploader': albumArtistLine,
      'album_artist': albumArtistLine,
      'album': metadata?.albumTitle ?? 'Unknown Album',
      if (metadata?.year != null) 'release_year': metadata!.year,
      if (metadata?.trackNumber != null) 'track_number': metadata!.trackNumber,
      if (metadata?.genre != null) 'genre': metadata!.genre,
      'duration': durationSec,
      'webpage_url': downloadUrl,
      'yandex_track_id': trackId,
    };
    final infoPath = p.join(dir.path, '$trackId.info.json');
    await File(
      infoPath,
    ).writeAsString(jsonEncode(info), flush: true);
    DownloadControl.writeProgress(workDir, fraction: 0.95);
    return DownloadedEntry(
      outputPath: destination.path,
      infoJsonPath: infoPath,
      thumbnailPath: null,
      title: title,
      durationMs: durationSec * 1000,
    );
  }

  @override
  Future<void> cancel(String workDir) async {
    await DownloadControl.requestCancel(workDir);
  }

  static String _describeFailure(
    int exitCode,
    String stdoutText,
    String stderrText,
    String token,
  ) {
    final raw = '${stderrText.trim()}\n${stdoutText.trim()}'.trim();
    final safe = maskSecret(raw, token);
    final lower = safe.toLowerCase();
    if (lower.contains('status(401)') || lower.contains('status(403)')) {
      return 'Yandex Music rejected the token (HTTP 401/403). Check the '
          'token in Settings → Yandex Music.';
    }
    if (lower.contains('status(451)')) {
      return 'Yandex Music returned HTTP 451 (content unavailable for legal '
          'reasons).';
    }
    final tail = _tail(safe);
    return 'yandex_music_downloader failed (exit $exitCode)'
        '${tail.isEmpty ? '' : ': $tail'}';
  }

  static String _tail(String message, {int max = 400}) {
    final compact = message.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (compact.length <= max) return compact;
    return '…${compact.substring(compact.length - max)}';
  }

  static Future<void> _chmod(String path, String mode) async {
    if (Platform.isWindows) return;
    try {
      await Process.run('chmod', [mode, path]);
    } on Object {
      // Best effort; the config lives in a per-entry quarantine directory.
    }
  }

  static Future<void> _removePrivateToolDir(Directory toolDir) async {
    try {
      if (await toolDir.exists()) await toolDir.delete(recursive: true);
    } on FileSystemException {
      // The download result matters more than leftover hidden temp files.
    }
  }

  static List<File> _findAudioFiles(Directory root) {
    const extensions = {
      '.mp3',
      '.flac',
      '.m4a',
      '.aac',
      '.opus',
      '.ogg',
      '.wav',
    };
    final out = <File>[];
    if (!root.existsSync()) return out;
    for (final entity in root.listSync(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (name.startsWith('.')) continue;
      if (entity.path.contains('${p.separator}.yandex-tool${p.separator}')) {
        continue;
      }
      if (extensions.contains(p.extension(name).toLowerCase()) &&
          entity.lengthSync() > 0) {
        out.add(entity);
      }
    }
    return out;
  }
}
