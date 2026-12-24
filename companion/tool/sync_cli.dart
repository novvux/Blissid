// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:io';

import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'package:async/async.dart';

import 'package:blissid_companion/core/library/sanitizer.dart';
import 'package:blissid_companion/core/sync/adb_bridge.dart';
import 'package:blissid_companion/core/sync/sync_protocol.dart';

const _usage = '''
Usage:
  sync_cli.dart --host <phone-ip> [--port 47821] push <file-or-dir>...
  sync_cli.dart --host <phone-ip> [--port 47821] list

  sync_cli.dart --adb [--device <serial>] [--dest /sdcard/Music] push <file-or-dir>...
  sync_cli.dart --adb [--device <serial>] ls [<phone-folder>]

--adb pushes straight through USB with adb push; the phone app does not have
to be running. --dest picks any folder on the phone (default /sdcard/Music).
''';

/// Desktop CLI for pushing local files to a phone.
///
/// Direct USB (no app needed on the phone, destination chosen on the PC):
///   fvm dart run tool/sync_cli.dart --adb ls /sdcard
///   fvm dart run tool/sync_cli.dart --adb --dest /sdcard/Music push FILE_OR_DIR ...
///
/// Through the phone's Sync tab (Wi-Fi or adb forward):
///   fvm dart run tool/sync_cli.dart --host 192.168.1.42 push FILE_OR_DIR ...
///   fvm dart run tool/sync_cli.dart --host 192.168.1.42 list
Future<void> main(List<String> args) async {
  String? host;
  int port = SyncProtocol.defaultPort;
  var adbMode = false;
  String? device;
  String? dest;
  final positional = <String>[];
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--host':
        if (i + 1 >= args.length) {
          stderr.writeln('Missing value for --host\n$_usage');
          exitCode = 2;
          return;
        }
        host = args[++i];
      case '--port':
        if (i + 1 >= args.length) {
          stderr.writeln('Missing value for --port\n$_usage');
          exitCode = 2;
          return;
        }
        port = int.parse(args[++i]);
      case '--adb':
        adbMode = true;
      case '--device':
        if (i + 1 >= args.length) {
          stderr.writeln('Missing value for --device\n$_usage');
          exitCode = 2;
          return;
        }
        device = args[++i];
      case '--dest':
        if (i + 1 >= args.length) {
          stderr.writeln('Missing value for --dest\n$_usage');
          exitCode = 2;
          return;
        }
        dest = args[++i];
      case '--help' || '-h':
        stdout.write(_usage);
        return;
      default:
        positional.add(args[i]);
    }
  }

  if (adbMode) {
    await _runAdb(positional, device: device, dest: dest);
    return;
  }
  if (host == null || positional.isEmpty) {
    stderr.write(_usage);
    exitCode = 2;
    return;
  }
  await _runHost(host, port, positional);
}

Future<void> _runAdb(
  List<String> positional, {
  String? device,
  String? dest,
}) async {
  if (positional.isEmpty) {
    stderr.write(_usage);
    exitCode = 2;
    return;
  }
  final bridge = AdbBridge();
  final command = positional.first;
  try {
    if (command == 'ls') {
      final path = positional.length > 1 ? positional[1] : '/sdcard';
      final listing = await bridge.listRemote(path, serial: device);
      for (final dir in listing.directories) {
        stdout.writeln('${AdbBridge.joinRemote(listing.path, dir)}/');
      }
      for (final file in listing.files) {
        stdout.writeln(AdbBridge.joinRemote(listing.path, file));
      }
      return;
    }
    if (command == 'push') {
      final localPaths = positional.skip(1).toList();
      if (localPaths.isEmpty) {
        stderr.writeln('No files to send\n$_usage');
        exitCode = 2;
        return;
      }
      final target = dest ?? '/sdcard/Music';
      stdout.writeln('Pushing to $target ...');
      var lastIndex = 0;
      final summary = await bridge.pushPaths(
        localPaths: localPaths,
        remoteDir: target,
        serial: device,
        onProgress: (update) {
          if (update.fileIndex != lastIndex) {
            lastIndex = update.fileIndex;
            stdout.writeln(
              '[${update.fileIndex}/${update.fileCount}] '
              '${update.name} (${update.fileTotal} bytes)',
            );
          }
        },
      );
      stdout.writeln(
        'Done: ${summary.files.length} files '
        '(${summary.totalBytes} bytes) -> ${summary.remoteDir}',
      );
      return;
    }
    stderr.writeln('Unknown adb command: $command\n$_usage');
    exitCode = 2;
  } on Object catch (error) {
    stderr.writeln('ADB push failed: $error');
    exitCode = 1;
  }
}

Future<void> _runHost(String host, int port, List<String> positional) async {
  final command = positional.first;
  final socket = await Socket.connect(
    host,
    port,
    timeout: const Duration(seconds: 5),
  );
  final queue = StreamQueue<Uint8List>(socket);
  try {
    await SyncProtocol.writeFrame(socket, {
      'type': 'hello',
      'version': SyncProtocol.version,
    });
    final hello = await SyncProtocol.readFrame(queue);
    if (hello?['type'] != 'hello') {
      throw const SyncException('Not a Blissid sync server');
    }
    if (command == 'list') {
      await SyncProtocol.writeFrame(socket, {'type': 'list'});
      final reply = await SyncProtocol.readFrame(queue);
      final files = (reply?['files'] as List?) ?? const [];
      for (final file in files) {
        stdout.writeln(file);
      }
      return;
    }
    if (command == 'push') {
      final targets = <({File file, String name})>[];
      for (final arg in positional.skip(1)) {
        final entity = FileSystemEntity.typeSync(arg);
        if (entity == FileSystemEntityType.directory) {
          final root = Directory(arg);
          final baseName = root.uri.pathSegments
              .where((segment) => segment.isNotEmpty)
              .last;
          await for (final entry in root.list(recursive: true)) {
            if (entry is File) {
              final relative = p.relative(entry.path, from: root.path);
              targets.add((
                file: entry,
                name: sanitizeRelativePath('$baseName/$relative'),
              ));
            }
          }
        } else if (entity == FileSystemEntityType.file) {
          final file = File(arg);
          targets.add((
            file: file,
            name: sanitizeComponent(file.uri.pathSegments.last),
          ));
        }
      }
      if (targets.isEmpty) {
        stderr.writeln('No files to send');
        exitCode = 2;
        return;
      }
      for (final target in targets) {
        await syncSendFile(
          host: host,
          path: target.file.path,
          name: target.name.replaceAll(p.separator, '/'),
          port: port,
        );
        stdout.writeln(
          'Sent ${target.name} (${target.file.statSync().size} bytes)',
        );
      }
      stdout.writeln('Done: ${targets.length} files');
      return;
    }
    stderr.writeln('Unknown command: $command');
    exitCode = 2;
  } on Object catch (error) {
    stderr.writeln('Sync failed: $error');
    exitCode = 1;
  } finally {
    socket.destroy();
  }
}
