// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

const yandexDefaultAlbumTemplate = '{album_artist} - {album_title}';
const yandexDefaultTrackTemplate = '{track_num_pad} - {title}';
const yandexDownloaderBinaryName = 'yandex_music_downloader';

/// Yandex Music acquisition currently relies on an external Linux binary that
/// locates `config.toml` next to `/proc/self/exe`. Gate the Yandex UI and
/// backends on Linux so other platforms never attempt an unsupported download.
bool get yandexMusicSupported => Platform.isLinux;

/// Maps our audio format choice onto the downloader's numeric format.
///
/// The downloader only knows 1=AAC64, 2=AAC192, 3=AAC256/MP3 320 and 4=FLAC.
/// There is no Opus; the closest to our default lossy output is format 3
/// (best lossy quality). FLAC stays lossless; m4a/mp3/opus all request 3.
int yandexFormatForAudioFormat(String audioFormat) {
  switch (audioFormat.trim().toLowerCase()) {
    case 'flac':
      return 4;
    case 'opus':
    case 'm4a':
    case 'mp3':
    default:
      return 3;
  }
}

String _tomlString(String value) => jsonEncode(value);

/// Builds the complete TOML config the downloader expects next to its binary
/// (it reads `config.toml` from its own executable directory). The token only
/// ever lives in the returned string / 0600 file, never in logs.
String buildYandexConfig({
  required String token,
  required int format,
  required String outPath,
  String albumTemplate = yandexDefaultAlbumTemplate,
  String trackTemplate = yandexDefaultTrackTemplate,
  bool writeCovers = true,
  bool writeLyrics = true,
  bool getOriginalCovers = false,
  bool keepCovers = false,
  bool sleep = false,
  bool useFfmpegEnvVar = false,
}) {
  if (token.trim().isEmpty) {
    throw ArgumentError('Yandex token is empty');
  }
  if (format < 1 || format > 4) {
    throw ArgumentError('Yandex format must be between 1 and 4');
  }
  final buffer = StringBuffer()
    ..writeln('token = ${_tomlString(token)}')
    ..writeln('format = $format')
    ..writeln('album_template = ${_tomlString(albumTemplate)}')
    ..writeln('track_template = ${_tomlString(trackTemplate)}')
    ..writeln('write_covers = $writeCovers')
    ..writeln('write_lyrics = $writeLyrics')
    ..writeln('get_original_covers = $getOriginalCovers')
    ..writeln('keep_covers = $keepCovers')
    ..writeln('sleep = $sleep')
    ..writeln('use_ffmpeg_env_var = $useFfmpegEnvVar')
    ..writeln('out_path = ${_tomlString(outPath)}');
  return buffer.toString();
}

/// Removes [secret] from text that may be shown to the user or written to a
/// log (stderr tails from the downloader, error messages, ...).
String maskSecret(String text, String secret) {
  final trimmed = secret.trim();
  if (trimmed.isEmpty) return text;
  final encoded = Uri.encodeComponent(trimmed);
  return text
      .replaceAll(secret, '***')
      .replaceAll(trimmed, '***')
      .replaceAll(encoded, '***');
}

/// Resolves the downloader binary: explicit setting, then `PATH`, then
/// `~/.local/bin/yandex_music_downloader`.
String? resolveYandexDownloaderPath({
  String configured = '',
  Map<String, String>? environment,
  String? pathSeparator,
}) {
  final explicit = configured.trim();
  if (explicit.isNotEmpty) {
    return File(explicit).existsSync() ? File(explicit).absolute.path : null;
  }
  final env = environment ?? Platform.environment;
  final pathEnv = env['PATH'] ?? '';
  final separator = pathSeparator ?? (Platform.isWindows ? ';' : ':');
  for (final dir in pathEnv.split(separator)) {
    final trimmed = dir.trim();
    if (trimmed.isEmpty) continue;
    final candidate = p.join(trimmed, yandexDownloaderBinaryName);
    if (File(candidate).existsSync()) return File(candidate).absolute.path;
  }
  final home = env['HOME']?.trim();
  if (home != null && home.isNotEmpty) {
    final candidate = p.join(
      home,
      '.local',
      'bin',
      yandexDownloaderBinaryName,
    );
    if (File(candidate).existsSync()) return File(candidate).absolute.path;
  }
  return null;
}
