// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../util/proxy_client.dart';

/// Optional Android engines that are downloaded on demand instead of being
/// bundled in the APK.
enum ToolKind {
  python(
    aarUrl:
        'https://repo1.maven.org/maven2/io/github/junkfood02/youtubedl-android/library/0.18.1/library-0.18.1.aar',
    entryName: 'jni/arm64-v8a/libpython.zip.so',
    expectedUncompressedBytes: 14305904,
    downloadLabel: 'yt-dlp engine',
    downloadSizeLabel: '~14 MB download / ~42 MB on disk',
  ),
  ffmpeg(
    aarUrl:
        'https://repo1.maven.org/maven2/io/github/junkfood02/youtubedl-android/ffmpeg/0.18.1/ffmpeg-0.18.1.aar',
    entryName: 'jni/arm64-v8a/libffmpeg.zip.so',
    expectedUncompressedBytes: 35624931,
    downloadLabel: 'FFmpeg',
    downloadSizeLabel: '~36 MB download / ~84 MB on disk',
  );

  const ToolKind({
    required this.aarUrl,
    required this.entryName,
    required this.expectedUncompressedBytes,
    required this.downloadLabel,
    required this.downloadSizeLabel,
  });

  final String aarUrl;
  final String entryName;
  final int expectedUncompressedBytes;
  final String downloadLabel;
  final String downloadSizeLabel;
}

class AndroidToolStatus {
  const AndroidToolStatus({
    required this.pythonInstalled,
    required this.pythonBytes,
    required this.ffmpegInstalled,
    required this.ffmpegBytes,
    this.ytdlpVersion,
  });

  final bool pythonInstalled;
  final int pythonBytes;
  final bool ffmpegInstalled;
  final int ffmpegBytes;
  final String? ytdlpVersion;

  bool get anyInstalled => pythonInstalled || ffmpegInstalled;

  static AndroidToolStatus fromMap(Object? raw) {
    final map = raw is Map ? raw : const {};
    int number(String key) {
      final value = map[key];
      if (value is num) return value.toInt();
      return int.tryParse('$value') ?? 0;
    }

    bool flag(String key) => map[key] == true;
    final version = map['ytdlpVersion']?.toString().trim();
    return AndroidToolStatus(
      pythonInstalled: flag('pythonInstalled'),
      pythonBytes: number('pythonBytes'),
      ffmpegInstalled: flag('ffmpegInstalled'),
      ffmpegBytes: number('ffmpegBytes'),
      ytdlpVersion: version == null || version.isEmpty ? null : version,
    );
  }
}

/// Downloads the optional youtubedl-android payloads from Maven Central and
/// asks the Android plugin to unpack them where youtubedl-android expects.
class AndroidTools {
  AndroidTools({
    required this.supportDirectory,
    MethodChannel? channel,
    http.Client Function(String proxy)? clientFactory,
  }) : _channel = channel ?? const MethodChannel('ytdlp_flutter'),
       _clientFactory = clientFactory ?? createHttpClient;

  final Directory supportDirectory;
  final MethodChannel _channel;
  final http.Client Function(String proxy) _clientFactory;

  Future<AndroidToolStatus> status() async {
    final raw = await _channel.invokeMethod<Object?>('toolsStatus');
    return AndroidToolStatus.fromMap(raw);
  }

  Future<AndroidToolStatus> download(
    ToolKind kind, {
    String proxy = '',
    void Function(double fraction)? onProgress,
  }) async {
    final toolsDir = Directory('${supportDirectory.path}/cache/tools');
    await toolsDir.create(recursive: true);
    final temp = File('${toolsDir.path}/${kind.name}.zip');
    final client = _clientFactory(proxy);
    try {
      final bytes = await fetchRemoteZipEntry(
        client: client,
        archiveUri: Uri.parse(kind.aarUrl),
        entryName: kind.entryName,
        onProgress: (received, total) {
          if (total > 0) {
            onProgress?.call((received / total).clamp(0.0, 0.95));
          }
        },
      );
      if (bytes.length != kind.expectedUncompressedBytes) {
        throw StateError(
          '${kind.downloadLabel} payload has unexpected size '
          '(${bytes.length} bytes)',
        );
      }
      await temp.writeAsBytes(bytes, flush: true);
      onProgress?.call(0.97);
      final raw = await _channel.invokeMethod<Object?>(
        'installToolPayload',
        {'kind': kind.name, 'path': temp.path},
      );
      onProgress?.call(1.0);
      return AndroidToolStatus.fromMap(raw);
    } finally {
      try {
        if (await temp.exists()) await temp.delete();
      } on FileSystemException {
        // Temporary file cleanup is best-effort.
      }
      client.close();
    }
  }

  Future<AndroidToolStatus> remove(ToolKind kind) async {
    final raw = await _channel.invokeMethod<Object?>(
      'removeToolPayload',
      {'kind': kind.name},
    );
    return AndroidToolStatus.fromMap(raw);
  }

  Future<String> transcode({
    required String input,
    required String output,
    required String format,
    int? bitrateKbps,
  }) async {
    final result = await _channel.invokeMethod<String>('transcodeAudio', {
      'input': input,
      'output': output,
      'format': format,
      'bitrateKbps': ?bitrateKbps,
    });
    if (result == null || result.isEmpty) {
      throw StateError('FFmpeg produced no output');
    }
    return result;
  }
}

/// One file entry from a ZIP central directory.
class RemoteZipEntry {
  const RemoteZipEntry({
    required this.name,
    required this.compressionMethod,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localHeaderOffset,
  });

  final String name;
  final int compressionMethod;
  final int compressedSize;
  final int uncompressedSize;
  final int localHeaderOffset;
}

/// Reads [entryName] from a remote ZIP archive using HTTP range requests.
/// Only the requested member and the ZIP directory are transferred.
Future<Uint8List> fetchRemoteZipEntry({
  required http.Client client,
  required Uri archiveUri,
  required String entryName,
  void Function(int received, int total)? onProgress,
  int maxAttempts = 3,
}) async {
  Future<T> retry<T>(Future<T> Function() action) async {
    Object? lastError;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        return await action();
      } on Object catch (error) {
        lastError = error;
        if (attempt + 1 < maxAttempts) {
          await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
        }
      }
    }
    throw StateError('Download failed: $lastError');
  }

  final size = await retry(() => _remoteZipSize(client, archiveUri));
  final tailStart = size > 65536 ? size - 65536 : 0;
  final tail = await retry(
    () => _fetchRange(client, archiveUri, tailStart, size - 1),
  );
  final eocd = findEndOfCentralDirectory(tail);
  if (eocd == null) {
    throw StateError('Remote archive is not a ZIP file');
  }
  final centralOffset = _uint32(tail, eocd + 16);
  final centralSize = _uint32(tail, eocd + 12);
  final central = await retry(
    () => _fetchRange(
      client,
      archiveUri,
      centralOffset,
      centralOffset + centralSize - 1,
    ),
  );
  final entry = findCentralDirectoryEntry(central, entryName);
  if (entry == null) {
    throw StateError('Archive does not contain $entryName');
  }

  final header = await retry(
    () => _fetchRange(
      client,
      archiveUri,
      entry.localHeaderOffset,
      entry.localHeaderOffset + 29,
    ),
  );
  if (header.length < 30 || _uint32(header, 0) != 0x04034b50) {
    throw StateError('Invalid ZIP local header');
  }
  final nameLength = _uint16(header, 26);
  final extraLength = _uint16(header, 28);
  final dataStart = entry.localHeaderOffset + 30 + nameLength + extraLength;
  final compressed = await retry(
    () => _fetchRange(
      client,
      archiveUri,
      dataStart,
      dataStart + entry.compressedSize - 1,
      onProgress: onProgress,
    ),
  );
  final Uint8List bytes;
  if (entry.compressionMethod == 0) {
    bytes = compressed;
  } else if (entry.compressionMethod == 8) {
    final decoder = ZLibDecoder(raw: true);
    bytes = Uint8List.fromList(decoder.convert(compressed));
  } else {
    throw StateError(
      'Unsupported ZIP compression method ${entry.compressionMethod}',
    );
  }
  if (bytes.length != entry.uncompressedSize) {
    throw StateError(
      'ZIP entry size mismatch: expected ${entry.uncompressedSize}, got ${bytes.length}',
    );
  }
  return bytes;
}

Future<int> _remoteZipSize(http.Client client, Uri uri) async {
  final request = http.Request('GET', uri)
    ..headers['Range'] = 'bytes=0-0'
    ..headers['Accept-Encoding'] = 'identity';
  final response = await client.send(request).timeout(
    const Duration(seconds: 30),
  );
  await response.stream.drain<void>();
  final range = response.headers['content-range'];
  if (response.statusCode == 206 && range != null) {
    final match = RegExp(r'/(\d+)$').firstMatch(range);
    if (match != null) return int.parse(match.group(1)!);
  }
  throw StateError('Server does not support range requests (${response.statusCode})');
}

Future<Uint8List> _fetchRange(
  http.Client client,
  Uri uri,
  int start,
  int end, {
  void Function(int received, int total)? onProgress,
}) async {
  final request = http.Request('GET', uri)
    ..headers['Range'] = 'bytes=$start-$end'
    ..headers['Accept-Encoding'] = 'identity';
  final response = await client.send(request).timeout(
    const Duration(seconds: 30),
  );
  if (response.statusCode != 206) {
    await response.stream.drain<void>();
    throw StateError('Range request failed with ${response.statusCode}');
  }
  final expected = end - start + 1;
  final builder = BytesBuilder(copy: false);
  var received = 0;
  await for (final chunk in response.stream) {
    builder.add(chunk);
    received += chunk.length;
    onProgress?.call(received, expected);
  }
  final bytes = builder.takeBytes();
  if (bytes.length != expected) {
    throw StateError('Short range response: expected $expected, got ${bytes.length}');
  }
  return bytes;
}

/// Finds the End Of Central Directory record offset in a ZIP tail slice.
int? findEndOfCentralDirectory(Uint8List tail) {
  for (var i = tail.length - 22; i >= 0; i--) {
    if (_uint32(tail, i) == 0x06054b50) {
      final commentLength = _uint16(tail, i + 20);
      if (i + 22 + commentLength == tail.length) return i;
    }
  }
  return null;
}

/// Parses a central directory and returns the entry named [entryName].
RemoteZipEntry? findCentralDirectoryEntry(
  Uint8List central,
  String entryName,
) {
  var offset = 0;
  while (offset + 46 <= central.length &&
      _uint32(central, offset) == 0x02014b50) {
    final method = _uint16(central, offset + 10);
    final compressedSize = _uint32(central, offset + 20);
    final uncompressedSize = _uint32(central, offset + 24);
    final nameLength = _uint16(central, offset + 28);
    final extraLength = _uint16(central, offset + 30);
    final commentLength = _uint16(central, offset + 32);
    final localOffset = _uint32(central, offset + 42);
    final nameEnd = offset + 46 + nameLength;
    if (nameEnd > central.length) return null;
    final name = utf8.decode(central.sublist(offset + 46, nameEnd));
    if (name == entryName) {
      return RemoteZipEntry(
        name: name,
        compressionMethod: method,
        compressedSize: compressedSize,
        uncompressedSize: uncompressedSize,
        localHeaderOffset: localOffset,
      );
    }
    offset = nameEnd + extraLength + commentLength;
  }
  return null;
}

int _uint16(Uint8List bytes, int offset) =>
    bytes[offset] | (bytes[offset + 1] << 8);

int _uint32(Uint8List bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);
