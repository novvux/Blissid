// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:async/async.dart';
import 'package:path/path.dart' as p;

import '../library/sanitizer.dart';
import 'sync_protocol.dart';

class SyncRoot {
  const SyncRoot({required this.id, required this.label});

  final String id;
  final String label;
}

class SyncRoots {
  const SyncRoots({required this.roots, required this.currentDest});

  final List<SyncRoot> roots;
  final String currentDest;
}

class SyncTransferUpdate {
  const SyncTransferUpdate({
    required this.name,
    required this.fileIndex,
    required this.fileCount,
    required this.fileTransferred,
    required this.fileTotal,
    required this.totalTransferred,
    required this.totalBytes,
    required this.speedBytesPerSec,
    required this.etaSeconds,
  });

  final String name;
  final int fileIndex;
  final int fileCount;
  final int fileTransferred;
  final int fileTotal;
  final int totalTransferred;
  final int totalBytes;
  final double speedBytesPerSec;
  final int? etaSeconds;

  double get fraction =>
      totalBytes <= 0 ? 0 : (totalTransferred / totalBytes).clamp(0.0, 1.0);
}

/// Client for pushing local files to a running [SyncServer]. Reuses one TCP
/// connection for a whole batch and reports running speed/ETA.
class SyncClient {
  SyncClient({required this.host, this.port = SyncProtocol.defaultPort});

  final String host;
  final int port;

  Future<SyncRoots> roots() async {
    final (socket, queue) = await _connect();
    try {
      await SyncProtocol.writeFrame(socket, {
        'type': 'hello',
        'version': SyncProtocol.version,
      });
      await _checkHello(queue);
      await SyncProtocol.writeFrame(socket, {'type': 'roots'});
      final reply = await SyncProtocol.readFrame(queue);
      final items = (reply?['roots'] as List?) ?? const [];
      return SyncRoots(
        roots: items
            .whereType<Map>()
            .map(
              (item) => SyncRoot(
                id: '${item['id'] ?? ''}',
                label: '${item['label'] ?? 'Library'}',
              ),
            )
            .toList(),
        currentDest: '${reply?['dest'] ?? ''}',
      );
    } finally {
      await queue.cancel();
      socket.destroy();
    }
  }

  Future<void> setDest(String dest) async {
    final (socket, queue) = await _connect();
    try {
      await SyncProtocol.writeFrame(socket, {
        'type': 'hello',
        'version': SyncProtocol.version,
      });
      await _checkHello(queue);
      await SyncProtocol.writeFrame(socket, {'type': 'setDest', 'dest': dest});
      final reply = await SyncProtocol.readFrame(queue);
      if (reply?['ok'] != true) {
        throw SyncException('${reply?['error'] ?? 'Could not select folder'}');
      }
    } finally {
      await queue.cancel();
      socket.destroy();
    }
  }

  Future<List<String>> list() async {
    final (socket, queue) = await _connect();
    try {
      await SyncProtocol.writeFrame(socket, {
        'type': 'hello',
        'version': SyncProtocol.version,
      });
      await _checkHello(queue);
      await SyncProtocol.writeFrame(socket, {'type': 'list'});
      final reply = await SyncProtocol.readFrame(queue);
      final files = (reply?['files'] as List?) ?? const [];
      return files.map((item) => '$item').toList();
    } finally {
      await queue.cancel();
      socket.destroy();
    }
  }

  /// Sends [paths] (files or directories). Directory contents keep their
  /// relative paths under the directory's name.
  Future<void> push(
    List<String> paths, {
    void Function(SyncTransferUpdate)? onProgress,
  }) async {
    final files = <({File file, String name})>[];
    for (final path in paths) {
      final entity = FileSystemEntity.typeSync(path);
      if (entity == FileSystemEntityType.directory) {
        final root = Directory(path);
        final base = root.uri.pathSegments
            .where((segment) => segment.isNotEmpty)
            .last;
        await for (final entry in root.list(recursive: true)) {
          if (entry is File) {
            final relative = p.relative(entry.path, from: root.path);
            files.add((
              file: entry,
              name: sanitizeRelativePath(
                '$base/${relative.replaceAll(p.separator, '/')}',
              ),
            ));
          }
        }
      } else if (entity == FileSystemEntityType.file) {
        final file = File(path);
        files.add((
          file: file,
          name: sanitizeComponent(file.uri.pathSegments.last),
        ));
      }
    }
    if (files.isEmpty) {
      throw const SyncException('No files selected');
    }

    final totalBytes = files.fold<int>(
      0,
      (sum, item) => sum + item.file.statSync().size,
    );
    var totalSent = 0;
    final started = DateTime.now();
    var lastTime = started;
    var lastBytes = 0;

    final (socket, queue) = await _connect();
    try {
      await SyncProtocol.writeFrame(socket, {
        'type': 'hello',
        'version': SyncProtocol.version,
      });
      await _checkHello(queue);

      for (var index = 0; index < files.length; index++) {
        final item = files[index];
        final size = item.file.statSync().size;
        await SyncProtocol.writeFrame(socket, {
          'type': 'send',
          'version': SyncProtocol.version,
          'name': item.name,
          'size': size,
        });
        final ack = await SyncProtocol.readFrame(queue);
        if (ack?['ok'] != true) {
          throw SyncException('${ack?['error'] ?? 'Transfer rejected'}');
        }
        var sent = 0;
        await for (final chunk in item.file.openRead()) {
          socket.add(chunk);
          sent += chunk.length;
          totalSent += chunk.length;
          final now = DateTime.now();
          final elapsed = now.difference(lastTime).inMilliseconds;
          double speed = 0;
          if (elapsed >= 250) {
            speed = (totalSent - lastBytes) * 1000.0 / elapsed;
            lastTime = now;
            lastBytes = totalSent;
          }
          final eta = speed > 0
              ? ((totalBytes - totalSent) / speed).round()
              : null;
          onProgress?.call(
            SyncTransferUpdate(
              name: item.name,
              fileIndex: index + 1,
              fileCount: files.length,
              fileTransferred: sent,
              fileTotal: size,
              totalTransferred: totalSent,
              totalBytes: totalBytes,
              speedBytesPerSec: speed,
              etaSeconds: eta,
            ),
          );
        }
        await socket.flush();
        final done = await SyncProtocol.readFrame(queue);
        if (done?['ok'] != true) {
          throw SyncException('${done?['error'] ?? 'Transfer failed'}');
        }
      }
    } finally {
      await queue.cancel();
      socket.destroy();
    }
  }

  Future<(Socket, StreamQueue<Uint8List>)> _connect() async {
    final socket = await Socket.connect(
      host,
      port,
      timeout: const Duration(seconds: 5),
    );
    socket.setOption(SocketOption.tcpNoDelay, true);
    return (socket, StreamQueue<Uint8List>(socket));
  }

  Future<void> _checkHello(StreamQueue<Uint8List> queue) async {
    final hello = await SyncProtocol.readFrame(queue);
    if (hello?['type'] != 'hello' ||
        hello!['version'] != SyncProtocol.version) {
      throw const SyncException('Not a compatible Blissid sync server');
    }
  }
}
