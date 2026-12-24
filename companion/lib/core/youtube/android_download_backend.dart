// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:ytdlp_flutter/ytdlp_flutter.dart';

import 'android_tools.dart';
import 'download_backend.dart';
import 'download_control.dart';
import 'playlist_json.dart';
import 'playlist_models.dart';

/// Android acquisition backend. The optional yt-dlp (Python) and FFmpeg
/// engines are installed on demand from Settings through the vendored
/// `ytdlp_flutter` plugin. Everything else in the pipeline (probing fallback,
/// tagging, hashing, SAF library writes) is shared.
class AndroidYtdlpBackend implements DownloadBackend {
  AndroidYtdlpBackend({MethodChannel? channel, this.tools})
    : _channel = channel ?? const MethodChannel('ytdlp_flutter');

  final MethodChannel _channel;
  final AndroidTools? tools;
  Future<void>? _initialization;

  Future<void> _ensureInitialized() {
    final existing = _initialization;
    if (existing != null) return existing;
    final future = Ytdlp.init();
    _initialization = future;
    // Do not cache a failure: the user may install the engine from Settings
    // and retry without restarting the app.
    return future.catchError((Object error, StackTrace stack) {
      if (identical(_initialization, future)) _initialization = null;
      throw error;
    });
  }

  @override
  Future<PlaylistPreview> resolve(
    String url, {
    int? playlistEnd,
    String? cookiesFile,
    String? proxy,
  }) async {
    await _ensureInitialized();
    final taskId = 'resolve-${DateTime.now().microsecondsSinceEpoch}';
    final String? json;
    try {
      json = await _channel
          .invokeMethod<String>('resolvePlaylist', {
            'url': url,
            'taskId': taskId,
            if (playlistEnd != null && playlistEnd > 0)
              'playlistEnd': playlistEnd,
            if (cookiesFile != null && cookiesFile.isNotEmpty)
              'cookiesFile': cookiesFile,
            if (proxy != null && proxy.isNotEmpty) 'proxy': proxy,
          })
          .timeout(const Duration(seconds: 90));
    } on TimeoutException {
      await Ytdlp.cancel(taskId);
      throw TimeoutException(
        'yt-dlp did not answer within 90 seconds. Check the URL or your connection.',
      );
    }
    if (json == null || json.isEmpty) {
      throw StateError('yt-dlp returned no playlist data');
    }
    return PlaylistJson.parse(json, playlistEnd: playlistEnd);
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
    await _ensureInitialized();
    final taskId = p.basename(workDir);
    String? requestedAudioFormat = audioFormat;
    var requestedFormat = 'bestaudio/best';
    final tools = this.tools;
    if (tools != null) {
      final status = await tools.status();
      if (!status.ffmpegInstalled) {
        if (audioFormat.toLowerCase() == 'm4a') {
          // yt-dlp can fetch M4A natively; every other format conversion
          // needs the optional FFmpeg.
          requestedAudioFormat = null;
          requestedFormat = 'bestaudio[ext=m4a]/bestaudio/best';
        } else {
          throw StateError(
            '${audioFormat.toUpperCase()} output needs the optional FFmpeg. '
            'Download it in Settings, or choose M4A.',
          );
        }
      }
    }
    final outputPath = await Ytdlp.downloadAudio(
      url: entry.url,
      outputDir: workDir,
      taskId: taskId,
      format: requestedFormat,
      audioFormat: requestedAudioFormat,
      cookiesFile: cookiesFile,
      proxy: proxy,
      onProgress: (progress) {
        final fraction = progress.fraction;
        if (fraction != null) {
          DownloadControl.writeProgress(
            workDir,
            fraction: fraction,
            etaSeconds: progress.etaSeconds,
          );
        }
      },
    );
    final infoPath = '$workDir/${entry.videoId}.info.json';
    if (!File(infoPath).existsSync()) {
      File(infoPath).writeAsStringSync(
        jsonEncode({
          'id': entry.videoId,
          'title': entry.title,
          if (entry.uploader != null) 'uploader': entry.uploader,
          if (entry.uploader != null) 'artist': entry.uploader,
          if (entry.durationSec != null) 'duration': entry.durationSec,
          if (entry.thumbnail != null) 'thumbnail': entry.thumbnail,
          'webpage_url': entry.url,
        }),
      );
    }
    return DownloadedEntry(
      outputPath: outputPath,
      infoJsonPath: infoPath,
      thumbnailPath: _findThumbnail(workDir, entry.videoId),
      title: entry.title,
      durationMs: entry.durationSec == null ? null : entry.durationSec! * 1000,
    );
  }

  @override
  Future<void> cancel(String workDir) async {
    await Ytdlp.cancel(p.basename(workDir));
  }

  static String? _findThumbnail(String workDir, String id) {
    final directory = Directory(workDir);
    if (!directory.existsSync()) return null;
    for (final entity in directory.listSync()) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (name.startsWith(id) &&
          (name.endsWith('.jpg') ||
              name.endsWith('.jpeg') ||
              name.endsWith('.png') ||
              name.endsWith('.webp'))) {
        return entity.path;
      }
    }
    return null;
  }
}
