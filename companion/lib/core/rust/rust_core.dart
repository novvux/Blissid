// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:typed_data';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart'
    show ExternalLibrary;

import '../../src/rust/api.dart' as ffi;
import '../../src/rust/frb_generated.dart';

/// Domain-facing wrapper over the generated flutter_rust_bridge API. UI and
/// services depend on this interface so tests can substitute a fake.
abstract class RustCore {
  /// Opens the native bridge. A headless Dart CLI can pass [libraryPath] to
  /// load `libblissid_companion_core.so` from an explicit location instead of
  /// relying on the Flutter desktop loader.
  Future<void> initialize({String? libraryPath});

  bool get isAvailable;

  Future<ffi.PlaylistInfoDto> resolvePlaylist({
    required String url,
    String? cookiesFile,
    String? proxy,
    int? playlistEnd,
  });

  Future<ffi.DownloadOutcomeDto> downloadEntry({
    required String videoUrl,
    required String outputDir,
    required String audioFormat,
    String? audioQuality,
    String? cookiesFile,
    String? cookiesFromBrowser,
    String? proxy,
  });

  Future<bool> requestDownloadCancel(String outputDir);

  Future<Map<String, String>> readInfoJson(String path);

  Future<ffi.TagSnapshotDto> readAudioTags(String path);

  Future<ffi.TagSnapshotDto> writeAudioTags({
    required String path,
    required ffi.TagSetDto tags,
    String? coverPath,
  });

  Future<bool> extractArtwork(String path, String outPath);

  Future<ffi.MediaInfoDto> probeMedia(String path);

  Future<String> sha256File(String path);

  Future<ffi.ToolVersionsDto> toolVersions();

  /// Bliss feature vector (23 floats) produced by the shared blissid-core
  /// engine. `isOpus` selects the Opus decoder path.
  Future<Float32List> analyzeAudioFile({
    required String path,
    required bool isOpus,
  });
}

class FrbRustCore implements RustCore {
  bool _initialized = false;
  bool _available = false;

  @override
  bool get isAvailable => _available;

  @override
  Future<void> initialize({String? libraryPath}) async {
    if (_initialized) return;
    _initialized = true;
    try {
      await RustLib.init(
        externalLibrary: libraryPath == null
            ? null
            : ExternalLibrary.open(libraryPath),
      );
      _available = true;
    } on Object {
      _available = false;
      rethrow;
    }
  }

  void _require() {
    if (!_available) {
      throw StateError('Rust core is not available on this platform');
    }
  }

  @override
  Future<ffi.PlaylistInfoDto> resolvePlaylist({
    required String url,
    String? cookiesFile,
    String? proxy,
    int? playlistEnd,
  }) {
    _require();
    return ffi.resolvePlaylist(
      url: url,
      cookiesFile: cookiesFile,
      proxy: proxy,
      playlistEnd: playlistEnd,
    );
  }

  @override
  Future<ffi.DownloadOutcomeDto> downloadEntry({
    required String videoUrl,
    required String outputDir,
    required String audioFormat,
    String? audioQuality,
    String? cookiesFile,
    String? cookiesFromBrowser,
    String? proxy,
  }) {
    _require();
    return ffi.downloadEntry(
      videoUrl: videoUrl,
      outputDir: outputDir,
      audioFormat: audioFormat,
      audioQuality: audioQuality,
      cookiesFile: cookiesFile,
      cookiesFromBrowser: cookiesFromBrowser,
      proxy: proxy,
    );
  }

  @override
  Future<bool> requestDownloadCancel(String outputDir) {
    _require();
    return ffi.requestDownloadCancel(outputDir: outputDir);
  }

  @override
  Future<Map<String, String>> readInfoJson(String path) async {
    _require();
    final fields = await ffi.readInfoJson(path: path);
    return {for (final field in fields) field.key: field.value};
  }

  @override
  Future<ffi.TagSnapshotDto> readAudioTags(String path) {
    _require();
    return ffi.readAudioTags(path: path);
  }

  @override
  Future<ffi.TagSnapshotDto> writeAudioTags({
    required String path,
    required ffi.TagSetDto tags,
    String? coverPath,
  }) {
    _require();
    return ffi.writeAudioTags(path: path, tags: tags, coverPath: coverPath);
  }

  @override
  Future<bool> extractArtwork(String path, String outPath) {
    _require();
    return ffi.extractAudioArtwork(path: path, outPath: outPath);
  }

  @override
  Future<ffi.MediaInfoDto> probeMedia(String path) {
    _require();
    return ffi.probeMediaFile(path: path);
  }

  @override
  Future<String> sha256File(String path) {
    _require();
    return ffi.sha256OfFile(path: path);
  }

  @override
  Future<ffi.ToolVersionsDto> toolVersions() {
    _require();
    return ffi.externalToolVersions();
  }

  @override
  Future<Float32List> analyzeAudioFile({
    required String path,
    required bool isOpus,
  }) {
    _require();
    return ffi.analyzeAudioFile(path: path, isOpus: isOpus);
  }
}
