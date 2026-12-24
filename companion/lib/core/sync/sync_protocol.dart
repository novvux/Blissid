// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:async/async.dart';

/// Small direct-TCP file transfer protocol shared by the companion app and
/// the desktop CLI (`tool/sync_cli.dart`).
///
/// Framing: 4-byte big-endian length + UTF-8 JSON header, then exactly
/// `size` raw bytes. The receiver answers with a JSON status line using the
/// same framing. No TLS; intended for a trusted LAN / USB tether.
class SyncProtocol {
  static const version = 1;
  static const defaultPort = 47821;
  static const maxFrame = 16 * 1024 * 1024;

  static Future<void> writeFrame(Socket socket, Map<String, dynamic> json) async {
    final bytes = utf8.encode(jsonEncode(json));
    if (bytes.length > maxFrame) {
      throw const SyncException('Control frame is too large');
    }
    final header = ByteData(4)..setUint32(0, bytes.length);
    socket.add(header.buffer.asUint8List());
    socket.add(bytes);
    await socket.flush();
  }

  static Future<Map<String, dynamic>?> readFrame(StreamQueue<Uint8List> queue) async {
    Uint8List header = await queue.next;
    while (header.length < 4) {
      final chunk = await queue.next;
      header = _concat(header, chunk);
    }
    final data = ByteData.sublistView(header);
    final length = data.getUint32(0);
    if (length > maxFrame) throw const SyncException('Control frame is too large');
    Uint8List body = header.sublist(4);
    while (body.length < length) {
      final chunk = await queue.next;
      body = _concat(body, chunk);
    }
    if (body.length > length) body = body.sublist(0, length);
    return jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
  }

  static Future<void> copyBytes(
    StreamQueue<Uint8List> queue,
    int length,
    void Function(int bytes) onChunk,
    void Function(Uint8List) sink,
  ) async {
    var remaining = length;
    Uint8List? pending;
    while (remaining > 0) {
      final chunk = pending ?? await queue.next;
      pending = null;
      if (chunk.isEmpty) {
        throw const SyncException('Connection closed during transfer');
      }
      final take = chunk.length <= remaining ? chunk.length : remaining;
      final piece = take == chunk.length ? chunk : chunk.sublist(0, take);
      sink(piece);
      onChunk(take);
      remaining -= take;
      if (take < chunk.length) {
        pending = chunk.sublist(take);
      }
    }
  }

  static Uint8List _concat(Uint8List a, Uint8List b) {
    final out = Uint8List(a.length + b.length);
    out.setRange(0, a.length, a);
    out.setRange(a.length, out.length, b);
    return out;
  }
}

class SyncException implements Exception {
  const SyncException(this.message);
  final String message;

  @override
  String toString() => message;
}

class SyncTransferProgress {
  const SyncTransferProgress({
    required this.name,
    required this.transferred,
    required this.total,
    required this.direction,
  });

  final String name;
  final int transferred;
  final int total;
  final String direction; // 'send' | 'receive'

  double get fraction => total <= 0 ? 0 : (transferred / total).clamp(0.0, 1.0);
}

/// Minimal sink implemented by [LibraryFileSystem], kept here so the sync
/// protocol stays pure Dart and can be used from the desktop CLI.
abstract class SyncFileSink {
  Future<bool> fileExists(String relativePath);
  Future<void> importFile(String localPath, String relativePath);
}

/// Optional capability for sinks that can enumerate stored files.
abstract class SyncFileLister {
  Future<List<String>> listFiles();
}

/// Receives files from a PC and writes them into the configured library root
/// through the same filesystem used by the import pipeline.
class SyncServer {
  SyncServer({
    required this.fs,
    required this.onProgress,
    this.onLog,
    this.rootLabel = 'Library',
    String initialDest = '',
    this.onDestChanged,
  }) : _destPrefix = initialDest;

  final SyncFileSink fs;
  final void Function(SyncTransferProgress)? onProgress;
  final void Function(String)? onLog;
  final String rootLabel;
  final void Function(String)? onDestChanged;

  ServerSocket? _socket;
  final Set<Socket> _clients = {};
  final Map<String, int> _filesReceived = {};
  String _destPrefix;

  /// Subfolder inside the configured library root where incoming syncs land.
  String get destPrefix => _destPrefix;

  void setDestination(String dest) {
    _destPrefix = dest;
  }

  List<String> get recentFiles => _filesReceived.keys.toList()..sort();

  Future<List<String>> _allReceivedFiles() async {
    final sink = fs;
    final fromDisk = sink is SyncFileLister
        ? await (sink as SyncFileLister).listFiles()
        : const <String>[];
    final combined = <String>{...fromDisk, ..._filesReceived.keys};
    final out = combined.toList()..sort();
    return out;
  }

  int get filesReceivedCount => _filesReceived.length;
  bool get isRunning => _socket != null;

  Future<void> start({int port = SyncProtocol.defaultPort}) async {
    if (_socket != null) return;
    _socket = await ServerSocket.bind(InternetAddress.anyIPv4, port);

    onLog?.call('Sync listening on port ${_socket!.port}');
    _socket!.listen(_accept);
  }

  int get port => _socket?.port ?? SyncProtocol.defaultPort;

  Future<void> stop() async {
    await _socket?.close();
    _socket = null;
    for (final client in _clients.toList()) {
      client.destroy();
    }
    _clients.clear();
  }

  void _accept(Socket client) {
    client.setOption(SocketOption.tcpNoDelay, true);
    _clients.add(client);
    unawaited(_handle(client));
  }

  Future<void> _handle(Socket socket) async {
    final queue = StreamQueue<Uint8List>(socket);
    try {
      while (true) {
        final header = await SyncProtocol.readFrame(queue);
        if (header == null) break;
        switch (header['type']) {
          case 'hello':
            await SyncProtocol.writeFrame(socket, {
              'type': 'hello',
              'version': SyncProtocol.version,
              'device': Platform.isAndroid ? 'android' : 'desktop',
            });
          case 'list':
            final files = await _allReceivedFiles();
            await SyncProtocol.writeFrame(socket, {
              'type': 'list',
              'files': files,
              'root': rootLabel,
              'dest': _destPrefix,
            });
          case 'roots':
            final files = await _allReceivedFiles();
            final dirs = <String>{
              for (final file in files)
                if (file.contains('/')) file.substring(0, file.indexOf('/')),
            }..remove('');
            await SyncProtocol.writeFrame(socket, {
              'type': 'roots',
              'roots': [
                {'id': '', 'label': rootLabel},
                for (final dir in dirs)
                  {'id': dir, 'label': '$rootLabel/$dir'},
              ],
              'dest': _destPrefix,
            });
          case 'setDest':
            final requested = '${header['dest'] ?? ''}'.trim();
            String next;
            try {
              next = requested.isEmpty
                  ? ''
                  : _safeRelativePath(requested);
            } on Object catch (error) {
              await SyncProtocol.writeFrame(socket, {
                'type': 'dest',
                'ok': false,
                'error': error.toString(),
              });
              continue;
            }
            _destPrefix = next;
            onDestChanged?.call(next);
            await SyncProtocol.writeFrame(socket, {
              'type': 'dest',
              'ok': true,
              'dest': _destPrefix,
            });
          case 'send':
            await _receive(socket, queue, header);
          case 'ping':
            await SyncProtocol.writeFrame(socket, {'type': 'pong'});
          default:
            await SyncProtocol.writeFrame(socket, {
              'type': 'error',
              'message': 'Unknown command ${header['type']}',
            });
        }
      }
    } on Object catch (error) {
      onLog?.call('Sync connection error: $error');
    } finally {
      try {
        await queue.cancel();
      } on Object {
        // Ignore.
      }
      socket.destroy();
      _clients.remove(socket);
    }
  }

  Future<void> _receive(
    Socket socket,
    StreamQueue<Uint8List> queue,
    Map<String, dynamic> header,
  ) async {
    final name = '${header['name'] ?? 'file'}';
    final version = header['version'];
    final size = (header['size'] as num?)?.toInt() ?? 0;
    final overwrite = header['overwrite'] != false;
    if (version != SyncProtocol.version || size < 0) {
      await SyncProtocol.writeFrame(socket, {
        'type': 'ack',
        'ok': false,
        'error': 'Incompatible transfer header',
      });
      return;
    }
    String relativePath;
    try {
      relativePath = _safeRelativePath(
        _destPrefix.isEmpty ? name : '$_destPrefix/$name',
      );
    } on Object catch (error) {
      await SyncProtocol.writeFrame(socket, {
        'type': 'ack',
        'ok': false,
        'error': error.toString(),
      });
      return;
    }
    if (!overwrite && await fs.fileExists(relativePath)) {
      await SyncProtocol.writeFrame(socket, {
        'type': 'ack',
        'ok': false,
        'error': 'File already exists',
      });
      return;
    }
    await SyncProtocol.writeFrame(socket, {'type': 'ack', 'ok': true});

    final tempDir = await Directory.systemTemp.createTemp('blissid_sync');
    final localTemp = File('${tempDir.path}/part');
    final sink = localTemp.openWrite();
    try {
      var transferred = 0;
      await SyncProtocol.copyBytes(
        queue,
        size,
        (bytes) {
          transferred += bytes;
          onProgress?.call(
            SyncTransferProgress(
              name: name,
              transferred: transferred,
              total: size,
              direction: 'receive',
            ),
          );
        },
        (bytes) => sink.add(bytes),
      );
      await sink.flush();
      await sink.close();
      final actual = await localTemp.length();
      if (actual != size) {
        await SyncProtocol.writeFrame(socket, {
          'type': 'done',
          'ok': false,
          'error': 'Size mismatch: expected $size, got $actual',
        });
        return;
      }
      await fs.importFile(localTemp.path, relativePath);
      _filesReceived[relativePath] = size;
      onLog?.call('Received $relativePath ($size bytes)');
      await SyncProtocol.writeFrame(socket, {'type': 'done', 'ok': true});
    } on Object catch (error) {
      await sink.close();
      await SyncProtocol.writeFrame(socket, {
        'type': 'done',
        'ok': false,
        'error': error.toString(),
      });
      rethrow;
    } finally {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  }

  /// Rejects absolute paths and traversal; keeps subdirectories intact.
  static String _safeRelativePath(String name) {
    if (name.contains('..') || name.startsWith('/') || name.startsWith('\\')) {
      throw const SyncException('Unsafe file name');
    }
    var clean = name.replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');
    final parts = <String>[];
    for (final part in clean.split('/')) {
      if (part.isEmpty || part == '.') continue;
      parts.add(part);
    }
    if (parts.isEmpty) throw const SyncException('Empty file name');
    return parts.join('/');
  }
}

/// Pushes one local file to a running [SyncServer].
Future<void> syncSendFile({
  required String host,
  required String name,
  required String path,
  int port = SyncProtocol.defaultPort,
  void Function(SyncTransferProgress)? onProgress,
}) async {
  final file = File(path);
  if (!file.existsSync()) throw SyncException('File not found: $path');
  final size = file.statSync().size;
  final socket = await Socket.connect(host, port, timeout: const Duration(seconds: 5));
  socket.setOption(SocketOption.tcpNoDelay, true);
  final queue = StreamQueue<Uint8List>(socket);
  try {
    await SyncProtocol.writeFrame(socket, {
      'type': 'hello',
      'version': SyncProtocol.version,
    });
    final hello = await SyncProtocol.readFrame(queue);
    if (hello?['type'] != 'hello' || hello!['version'] != SyncProtocol.version) {
      throw const SyncException('Incompatible sync server');
    }
    await SyncProtocol.writeFrame(socket, {
      'type': 'send',
      'version': SyncProtocol.version,
      'name': name,
      'size': size,
    });
    final ack = await SyncProtocol.readFrame(queue);
    if (ack?['ok'] != true) {
      throw SyncException('${ack?['error'] ?? 'Transfer rejected'}');
    }
    var sent = 0;
    final stream = file.openRead();
    await for (final chunk in stream) {
      socket.add(chunk);
      sent += chunk.length;
      onProgress?.call(
        SyncTransferProgress(
          name: name,
          transferred: sent,
          total: size,
          direction: 'send',
        ),
      );
    }
    await socket.flush();
    final done = await SyncProtocol.readFrame(queue);
    if (done?['ok'] != true) {
      throw SyncException('${done?['error'] ?? 'Transfer failed'}');
    }
  } finally {
    socket.destroy();
  }
}
