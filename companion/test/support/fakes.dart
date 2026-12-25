// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:blissid_companion/core/library/library_file_system.dart';
import 'package:blissid_companion/core/rust/rust_core.dart';
import 'package:blissid_companion/core/util/app_log.dart';
import 'package:blissid_companion/core/youtube/download_backend.dart';
import 'package:blissid_companion/core/youtube/playlist_models.dart';
import 'package:blissid_companion/src/rust/api.dart' as ffi;

const fixturePreview = PlaylistPreview(
  id: 'PLFIXTURE',
  title: 'Fixture Playlist',
  uploader: 'Fixture Artist',
  entries: [
    PlaylistEntryPreview(
      videoId: 'v1',
      title: 'First Song',
      uploader: 'Fixture Artist',
      durationSec: 200,
      url: 'https://www.youtube.com/watch?v=v1',
    ),
    PlaylistEntryPreview(
      videoId: 'v2',
      title: 'Second Song',
      uploader: 'Fixture Artist',
      durationSec: 210,
      url: 'https://www.youtube.com/watch?v=v2',
    ),
    PlaylistEntryPreview(
      videoId: 'v3',
      title: 'Private video',
      url: 'https://www.youtube.com/watch?v=v3',
      availability: 'private',
    ),
  ],
);

class FakeDownloadBackend implements DownloadBackend {
  FakeDownloadBackend(this.preview);

  final PlaylistPreview preview;
  int downloads = 0;
  final List<String> downloadedIds = [];
  final Set<String> failVideoIds = {};

  @override
  Future<PlaylistPreview> resolve(
    String url, {
    int? playlistEnd,
    String? cookiesFile,
    String? proxy,
  }) async => preview;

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
    downloads++;
    downloadedIds.add(entry.videoId);
    if (failVideoIds.contains(entry.videoId)) {
      throw StateError('transient download failure for ${entry.videoId}');
    }
    final dir = Directory(workDir)..createSync(recursive: true);
    final audio = File('${dir.path}/${entry.videoId}.opus')
      ..writeAsBytesSync(List<int>.generate(64, (i) => i));
    final info = File('${dir.path}/${entry.videoId}.info.json')
      ..writeAsStringSync(
        jsonEncode({
          'id': entry.videoId,
          'title': entry.title,
          'uploader': entry.uploader,
          'artist': entry.uploader,
          'duration': entry.durationSec ?? 200,
        }),
      );
    return DownloadedEntry(
      outputPath: audio.path,
      infoJsonPath: info.path,
      title: entry.title,
      durationMs: (entry.durationSec ?? 200) * 1000,
    );
  }

  @override
  Future<void> cancel(String workDir) async {}
}

class FakeRustCore implements RustCore {
  FakeRustCore({this.analyzeFeatures, this.analyzeError, this.analyzeFails});

  /// When set, returned verbatim for every analysis call.
  final List<double>? analyzeFeatures;
  final Object? analyzeError;

  /// Optional per-path failure hook (e.g. to simulate one undecodable file).
  final bool Function(String path)? analyzeFails;

  int analyzeCalls = 0;
  final List<String> analyzedPaths = [];
  final List<bool> analyzedIsOpus = [];

  @override
  bool get isAvailable => true;

  @override
  Future<void> initialize({String? libraryPath}) async {}

  @override
  Future<Float32List> analyzeAudioFile({
    required String path,
    required bool isOpus,
  }) async {
    analyzeCalls++;
    analyzedPaths.add(path);
    analyzedIsOpus.add(isOpus);
    if (analyzeFails?.call(path) ?? false) {
      throw StateError('fake analysis failure for $path');
    }
    if (analyzeError != null) throw analyzeError!;
    if (analyzeFeatures != null) {
      return Float32List.fromList(analyzeFeatures!);
    }
    final seed = path.codeUnits.fold<int>(0, (sum, unit) => sum + unit) % 997;
    return Float32List.fromList(
      List<double>.generate(
        23,
        (index) => ((seed + index * 7) % 1000) / 1000.0,
      ),
    );
  }

  @override
  Future<Map<String, String>> readInfoJson(String path) async {
    final decoded = jsonDecode(File(path).readAsStringSync());
    if (decoded is! Map) return {};
    return decoded.map((key, value) => MapEntry('$key', '$value'));
  }

  @override
  Future<ffi.MediaInfoDto> probeMedia(String path) async => ffi.MediaInfoDto(
    path: path,
    durationMs: 200000,
    sizeBytes: 64,
    streams: const [],
  );

  @override
  Future<ffi.TagSnapshotDto> writeAudioTags({
    required String path,
    required ffi.TagSetDto tags,
    String? coverPath,
  }) async => ffi.TagSnapshotDto(
    tags: tags,
    durationMs: 200000,
    format: 'opus',
    hasEmbeddedArtwork: false,
  );

  @override
  Future<ffi.TagSnapshotDto> readAudioTags(String path) async =>
      ffi.TagSnapshotDto(
        tags: const ffi.TagSetDto(),
        durationMs: 200000,
        format: 'opus',
        hasEmbeddedArtwork: false,
      );

  @override
  Future<bool> requestDownloadCancel(String outputDir) async => true;

  @override
  Future<ffi.PlaylistInfoDto> resolvePlaylist({
    required String url,
    String? cookiesFile,
    String? proxy,
    int? playlistEnd,
  }) => throw UnimplementedError();

  @override
  Future<ffi.DownloadOutcomeDto> downloadEntry({
    required String videoUrl,
    required String outputDir,
    required String audioFormat,
    String? audioQuality,
    String? cookiesFile,
    String? cookiesFromBrowser,
    String? proxy,
  }) => throw UnimplementedError();

  @override
  Future<bool> extractArtwork(String path, String outPath) async => false;

  @override
  Future<String> sha256File(String path) async => 'test';

  @override
  Future<ffi.ToolVersionsDto> toolVersions() async => const ffi.ToolVersionsDto(
    ffmpeg: 'ffmpeg test',
    ffprobe: 'ffprobe test',
    ytDlp: 'yt-dlp test',
  );
}

class MemoryLibraryFileSystem implements LibraryFileSystem {
  final Map<String, String> files = {};
  final Set<String> directories = {};

  @override
  Future<void> ensureDirectory(String relativeDir) async {
    directories.add(relativeDir);
  }

  @override
  Future<bool> fileExists(String relativePath) async =>
      files.containsKey(relativePath);

  @override
  Future<void> importFile(String localPath, String relativePath) async {
    files[relativePath] = base64Encode(File(localPath).readAsBytesSync());
    File(localPath).deleteSync();
  }

  @override
  Future<void> writeText(String relativePath, String contents) async {
    files[relativePath] = contents;
  }

  @override
  Future<void> delete(String relativePath) async {
    files.remove(relativePath);
  }
}

class SilentAppLog extends AppLog {
  SilentAppLog(super.directory);

  @override
  Future<void> write(String message) async {}
}
