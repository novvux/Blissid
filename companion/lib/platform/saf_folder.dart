// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:flutter/services.dart';

/// Android Storage Access Framework tree access, implemented in the
/// companion's MainActivity. The tree URI is persisted by the Android side.
class SafFolderChannel {
  static const channel = MethodChannel('com.novvux.blissid.companion/saf');

  Future<String?> pickDirectory() =>
      channel.invokeMethod<String>('pickDirectory');

  Future<String?> pickFile({List<String> mimeTypes = const ['*/*']}) =>
      channel.invokeMethod<String>('pickFile', {'mimeTypes': mimeTypes});

  Future<Uint8List?> readUri(String uri) =>
      channel.invokeMethod<Uint8List>('readUri', {'uri': uri});

  Future<void> makeDirectory(String treeUri, String path) =>
      channel.invokeMethod<void>('mkdirPath', {
        'treeUri': treeUri,
        'path': path,
      });

  Future<bool> exists(String treeUri, String path) async {
    final stat = await channel.invokeMapMethod<String, Object?>('statPath', {
      'treeUri': treeUri,
      'path': path,
    });
    return stat != null;
  }

  Future<void> write(
    String treeUri,
    String path,
    Uint8List bytes, {
    int offset = 0,
  }) async {
    final sessionId = await channel.invokeMethod<int>('openWriteSession', {
      'treeUri': treeUri,
      'path': path,
      'offset': offset,
    });
    if (sessionId == null) {
      throw StateError('Cannot open SAF write session for $path');
    }
    try {
      await channel.invokeMethod<void>('writeChunk', {
        'sessionId': sessionId,
        'bytes': bytes,
      });
      await channel.invokeMethod<void>('closeWriteSession', {
        'sessionId': sessionId,
      });
    } on Object {
      await channel.invokeMethod<void>('abortWriteSession', {
        'sessionId': sessionId,
      });
      rethrow;
    }
  }

  Future<void> delete(String treeUri, String path) =>
      channel.invokeMethod<void>('deletePath', {
        'treeUri': treeUri,
        'path': path,
      });

  /// Streams a library file out of a SAF tree for local analysis. The Android
  /// side implements `openReadSession`/`readChunk`/`closeReadSession`.
  Future<int?> openReadSession(String treeUri, String path, {int start = 0}) =>
      channel.invokeMethod<int>('openReadSession', {
        'treeUri': treeUri,
        'path': path,
        'start': start,
      });

  Future<Uint8List?> readChunk(int sessionId, {int maxBytes = 4 * 1024 * 1024}) =>
      channel.invokeMethod<Uint8List>('readChunk', {
        'sessionId': sessionId,
        'maxBytes': maxBytes,
      });

  Future<void> closeReadSession(int sessionId) =>
      channel.invokeMethod<void>('closeReadSession', {
        'sessionId': sessionId,
      });

  /// APK size, extracted engine cache size and app-folder library size.
  Future<Map<String, int>?> storageInfo() async {
    final raw = await channel.invokeMapMethod<String, Object>('storageInfo');
    if (raw == null) return null;
    return {
      for (final entry in raw.entries)
        entry.key: (entry.value as num?)?.toInt() ?? 0,
    };
  }

  Future<String?> appMusicPath() async {
    final raw = await channel.invokeMapMethod<String, Object>('storageInfo');
    return raw?['appMusicPath'] as String?;
  }
}
