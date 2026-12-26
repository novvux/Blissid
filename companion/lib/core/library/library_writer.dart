// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:path/path.dart' as p;

import 'library_file_system.dart';
import 'path_template.dart';
import 'sanitizer.dart';
import 'track_metadata.dart';

class LibraryPublishResult {
  const LibraryPublishResult({
    required this.relativePath,
    this.coverPath,
    this.lyricsPath,
    this.infoJsonPath,
  });

  final String relativePath;
  final String? coverPath;
  final String? lyricsPath;
  final String? infoJsonPath;
}

class M3uEntry {
  const M3uEntry({
    required this.relativePath,
    required this.durationSec,
    required this.artist,
    required this.title,
  });

  final String relativePath;
  final int durationSec;
  final String artist;
  final String title;
}

/// Plans and writes the final library tree: template, sanitize, collision
/// resolution, atomic import, lyrics sidecar and M3U.
class LibraryWriter {
  LibraryWriter({required this.fs, this.template = const PathTemplate(PathTemplate.defaultTemplate)});

  final LibraryFileSystem fs;
  PathTemplate template;

  TemplateFields _fields(TrackMetadata track) => TemplateFields({
    'albumArtist': track.albumArtist,
    'artist': track.artistLine,
    'album': track.album,
    'title': track.title,
    'track': track.trackNo?.toString() ?? '0',
    'disc': track.discNo?.toString() ?? '0',
    'year': track.year?.toString() ?? 'Unknown Year',
    'genre': track.genre ?? 'Unknown Genre',
    'videoId': track.videoId,
  });

  Future<String> planPath(TrackMetadata track, String extension) async {
    final rendered = template.render(_fields(track), extension: extension);
    return _resolveCollision(rendered);
  }

  Future<String> _resolveCollision(String path) async {
    if (!await fs.fileExists(path)) return path;
    final slash = path.lastIndexOf('/');
    final dir = slash >= 0 ? path.substring(0, slash + 1) : '';
    final name = slash >= 0 ? path.substring(slash + 1) : path;
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final extension = dot > 0 ? name.substring(dot) : '';
    for (var index = 2; index < 1000; index++) {
      final candidate = '$dir$stem ($index)$extension';
      if (!await fs.fileExists(candidate)) return candidate;
    }
    return path;
  }

  Future<LibraryPublishResult> publish({
    required TrackMetadata track,
    required String localAudioPath,
    required String extension,
    String? coverPath,
    String? lrcText,
    String? infoJsonText,
  }) async {
    final relativePath = await planPath(track, extension);
    final slash = relativePath.lastIndexOf('/');
    final dir = slash >= 0 ? relativePath.substring(0, slash) : '';
    await fs.ensureDirectory(dir);
    await fs.importFile(localAudioPath, relativePath);

    final stem = _withoutExtension(relativePath);
    // Write a per-track cover sidecar next to the audio. The Android player
    // prefers embedded artwork and falls back to `<track name>.jpg`, so this
    // also covers formats/containers where embedded pictures are not read.
    String? publishedCover;
    if (coverPath != null && await File(coverPath).exists()) {
      final coverExt = p.extension(coverPath).replaceFirst('.', '').toLowerCase();
      publishedCover = '$stem.${coverExt.isEmpty ? 'jpg' : coverExt}';
      await fs.importFile(coverPath, publishedCover);
    }
    String? lyricsPath;
    if (lrcText != null && lrcText.trim().isNotEmpty) {
      lyricsPath = '$stem.lrc';
      await fs.writeText(lyricsPath, lrcText);
    }
    String? infoJsonPath;
    if (infoJsonText != null && infoJsonText.trim().isNotEmpty) {
      infoJsonPath = '$stem.info.json';
      await fs.writeText(infoJsonPath, infoJsonText);
    }
    return LibraryPublishResult(
      relativePath: relativePath,
      coverPath: publishedCover,
      lyricsPath: lyricsPath,
      infoJsonPath: infoJsonPath,
    );
  }

  Future<String> writeM3u(String name, List<M3uEntry> entries) async {
    final fileName = '${sanitizeComponent(name)}.m3u8';
    final buffer = StringBuffer('#EXTM3U\n');
    for (final entry in entries) {
      buffer.writeln(
        '#EXTINF:${entry.durationSec},${entry.artist} - ${entry.title}',
      );
      buffer.writeln(entry.relativePath);
    }
    await fs.writeText(fileName, buffer.toString());
    return fileName;
  }

  static String _withoutExtension(String path) {
    final dot = path.lastIndexOf('.');
    final slash = path.lastIndexOf('/');
    return dot > slash ? path.substring(0, dot) : path;
  }
}
