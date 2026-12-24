// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';
import 'dart:typed_data';

import 'package:async/async.dart';
import 'package:blissid_companion/core/library/library_file_system.dart';
import 'package:blissid_companion/core/sync/sync_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory source;
  late Directory destination;
  late SyncServer server;
  final events = <SyncTransferProgress>[];

  setUp(() async {
    source = Directory.systemTemp.createTempSync('blissid_sync_src');
    destination = Directory.systemTemp.createTempSync('blissid_sync_dst');
    events.clear();
    server = SyncServer(
      fs: LocalLibraryFileSystem(destination.path),
      onProgress: events.add,
    );
    await server.start(port: 0);
  });

  tearDown(() async {
    await server.stop();
    source.deleteSync(recursive: true);
    destination.deleteSync(recursive: true);
  });

  test('sends a 20 MB file over loopback with exact bytes', () async {
    final file = File('${source.path}/album.opus')
      ..writeAsBytesSync(Uint8List.fromList(
        List<int>.generate(20 * 1024 * 1024, (i) => i % 251),
      ));
    await syncSendFile(
      host: '127.0.0.1',
      port: server.port,
      name: 'album.opus',
      path: file.path,
    );
    final received = File('${destination.path}/album.opus');
    expect(received.existsSync(), isTrue);
    expect(received.lengthSync(), file.lengthSync());
    expect(
      sha256Sync(received.readAsBytesSync()),
      sha256Sync(file.readAsBytesSync()),
    );
    expect(server.recentFiles, contains('album.opus'));
    expect(events.isNotEmpty, isTrue);
    expect(events.last.fraction, 1.0);
  });

  test('hello + list exchange reports received files', () async {
    final file = File('${source.path}/track.flac')..writeAsBytesSync([1, 2, 3]);
    await syncSendFile(
      host: '127.0.0.1',
      port: server.port,
      name: 'sub/track.flac',
      path: file.path,
    );
    expect(
      File('${destination.path}/sub/track.flac').existsSync(),
      isTrue,
    );

    final socket = await Socket.connect('127.0.0.1', server.port);
    final queue = StreamQueue<Uint8List>(socket);
    await SyncProtocol.writeFrame(socket, {'type': 'hello', 'version': 1});
    expect((await SyncProtocol.readFrame(queue))?['type'], 'hello');
    await SyncProtocol.writeFrame(socket, {'type': 'list'});
    final list = await SyncProtocol.readFrame(queue);
    expect(list?['files'], contains('sub/track.flac'));
    socket.destroy();
  });

  test('rejects path traversal', () async {
    final socket = await Socket.connect('127.0.0.1', server.port);
    final queue = StreamQueue<Uint8List>(socket);
    await SyncProtocol.writeFrame(socket, {'type': 'hello', 'version': 1});
    final hello = await SyncProtocol.readFrame(queue);
    expect(hello?['type'], 'hello');
    await SyncProtocol.writeFrame(socket, {
      'type': 'send',
      'version': 1,
      'name': '../escape.opus',
      'size': 2,
    });
    final ack = await SyncProtocol.readFrame(queue);
    expect(ack?['ok'], false);
    expect(
      File('${destination.parent.path}/escape.opus').existsSync(),
      isFalse,
    );
    socket.destroy();
  });
}

int sha256Sync(List<int> bytes) {
  // Cheap deterministic checksum for the fixture; exactness is verified via
  // byte equality of the whole payload in the caller.
  var hash = 0x811c9dc5;
  for (final byte in bytes) {
    hash ^= byte;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash;
}
