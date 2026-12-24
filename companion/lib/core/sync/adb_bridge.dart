// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../library/sanitizer.dart';
import 'sync_client.dart' show SyncTransferUpdate;

typedef AdbProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  Duration? timeout,
});

/// Desktop USB bridge: discovers an adb-connected phone, browses its folders
/// and pushes local files directly with `adb push`. Nothing has to be opened
/// or started on the phone.
class AdbBridge {
  AdbBridge({AdbProcessRunner? run})
    : _run =
          run ??
          ((executable, arguments, {Duration? timeout}) {
            final future = Process.run(executable, arguments);
            return timeout == null ? future : future.timeout(timeout);
          });

  final AdbProcessRunner _run;

  Future<bool> get isAvailable async {
    try {
      final result = await _run('adb', [
        'version',
      ], timeout: const Duration(seconds: 3));
      return result.exitCode == 0;
    } on Object {
      return false;
    }
  }

  /// Every device adb knows about, including non-ready states such as
  /// `unauthorized` or `offline`.
  Future<List<AdbDeviceInfo>> deviceInfos() async {
    try {
      final result = await _run('adb', [
        'devices',
      ], timeout: const Duration(seconds: 5));
      if (result.exitCode != 0) return const [];
      final infos = <AdbDeviceInfo>[];
      for (final line in '${result.stdout}'.split('\n').skip(1)) {
        final parts = line.trim().split(RegExp(r'\s+'));
        if (parts.length >= 2 && parts[0].isNotEmpty) {
          infos.add(AdbDeviceInfo(serial: parts[0], state: parts[1]));
        }
      }
      return infos;
    } on Object {
      return const [];
    }
  }

  /// Serials of connected devices in the `device` state.
  Future<List<String>> devices() async {
    final infos = await deviceInfos();
    return [
      for (final info in infos)
        if (info.state == 'device') info.serial,
    ];
  }

  /// Checks for a usable phone without requiring anything on the phone.
  Future<AdbDeviceStatus> status() async {
    if (!(await isAvailable)) {
      return const AdbDeviceStatus(
        ok: false,
        message: 'adb is not installed or not on PATH.',
      );
    }
    final infos = await deviceInfos();
    if (infos.isEmpty) {
      return const AdbDeviceStatus(
        ok: false,
        message: 'No phone connected. Plug it in with USB debugging enabled.',
      );
    }
    final ready = infos.where((info) => info.state == 'device').toList();
    if (ready.isEmpty) {
      final states = infos
          .map((info) => '${info.serial} (${info.state})')
          .join(', ');
      return AdbDeviceStatus(
        ok: false,
        message: 'Phone not ready: $states. Allow USB debugging on the phone.',
      );
    }
    final device = ready.first;
    return AdbDeviceStatus(
      ok: true,
      device: device.serial,
      message: 'Connected to ${device.serial} via USB',
    );
  }

  Future<String> _requireDevice(String? serial) async {
    if (!(await isAvailable)) {
      throw const AdbException('adb is not installed or not on PATH.');
    }
    final ready = await devices();
    if (ready.isEmpty) {
      throw const AdbException(
        'No ready phone connected. Plug it in and allow USB debugging.',
      );
    }
    if (serial != null && serial.isNotEmpty) {
      if (!ready.contains(serial)) {
        throw AdbException('Phone $serial is not connected or not ready.');
      }
      return serial;
    }
    return ready.first;
  }

  List<String> _deviceArgs(String serial, List<String> args) => [
    '-s',
    serial,
    ...args,
  ];

  /// Lists folders and files inside [path] on the phone. [path] must be an
  /// absolute device path such as `/sdcard/Music`.
  Future<AdbRemoteListing> listRemote(String path, {String? serial}) async {
    final clean = normalizeRemotePath(path);
    final device = await _requireDevice(serial);
    final command = 'ls -1p -- ${shellQuote(clean)}';
    final result = await _run(
      'adb',
      _deviceArgs(device, ['shell', command]),
      timeout: const Duration(seconds: 10),
    );
    if (result.exitCode != 0) {
      final message = _errorText(result);
      throw AdbException(
        message.isEmpty
            ? 'Could not list $clean'
            : 'Could not list $clean: $message',
      );
    }
    final directories = <String>[];
    final files = <String>[];
    for (final raw in '${result.stdout}'.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty || line == '.' || line == '..') continue;
      if (line.endsWith('/')) {
        directories.add(line.substring(0, line.length - 1));
      } else {
        files.add(line);
      }
    }
    directories.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    files.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return AdbRemoteListing(
      path: clean,
      directories: directories,
      files: files,
    );
  }

  /// Creates [path] (and missing parents) on the phone.
  Future<void> createRemoteDirectory(String path, {String? serial}) async {
    final clean = normalizeRemotePath(path);
    final device = await _requireDevice(serial);
    await _mkdirs(device, [clean]);
  }

  Future<void> _mkdirs(String device, List<String> dirs) async {
    if (dirs.isEmpty) return;
    // Keep each shell command well below the device's argument limit.
    const chunkSize = 50;
    for (var offset = 0; offset < dirs.length; offset += chunkSize) {
      final chunk = dirs.skip(offset).take(chunkSize);
      final command = 'mkdir -p ${chunk.map(shellQuote).join(' ')}';
      final result = await _run(
        'adb',
        _deviceArgs(device, ['shell', command]),
        timeout: const Duration(seconds: 15),
      );
      if (result.exitCode != 0) {
        final message = _errorText(result);
        throw AdbException(
          message.isEmpty
              ? 'Could not create the folder on the phone'
              : 'Could not create the folder on the phone: $message',
        );
      }
    }
  }

  /// Pushes local files and directories straight to [remoteDir] on the phone
  /// with `adb push`. Selected directories keep their folder name; the remote
  /// tree is created as needed. Existing files are overwritten.
  Future<AdbPushSummary> pushPaths({
    required List<String> localPaths,
    required String remoteDir,
    String? serial,
    Set<String> skipRelativePaths = const {},
    void Function(SyncTransferUpdate update)? onProgress,
  }) async {
    final target = normalizeRemotePath(remoteDir);
    final device = await _requireDevice(serial);
    final allFiles = await _collectLocalFiles(localPaths);
    if (allFiles.isEmpty) {
      throw const AdbException('No files selected');
    }
    final files = skipRelativePaths.isEmpty
        ? allFiles
        : [
            for (final item in allFiles)
              if (!skipRelativePaths.contains(item.relative)) item,
          ];
    if (files.isEmpty) {
      return AdbPushSummary(remoteDir: target, files: const [], totalBytes: 0);
    }

    final sizes = [for (final item in files) await item.file.length()];
    final totalBytes = sizes.fold<int>(0, (sum, size) => sum + size);
    final parents = <String>{
      target,
      for (final item in files)
        if (item.relative.contains('/'))
          joinRemote(
            target,
            item.relative.substring(0, item.relative.lastIndexOf('/')),
          ),
    };
    await _mkdirs(device, parents.toList());

    final started = DateTime.now();
    var totalSent = 0;
    var lastTime = started;
    var lastBytes = 0;
    final pushed = <AdbPushedFile>[];
    for (var index = 0; index < files.length; index++) {
      final item = files[index];
      final size = sizes[index];
      final remotePath = joinRemote(target, item.relative);
      onProgress?.call(
        SyncTransferUpdate(
          name: item.relative,
          fileIndex: index + 1,
          fileCount: files.length,
          fileTransferred: 0,
          fileTotal: size,
          totalTransferred: totalSent,
          totalBytes: totalBytes,
          speedBytesPerSec: 0,
          etaSeconds: null,
        ),
      );
      final ProcessResult result;
      try {
        result = await _run(
          'adb',
          _deviceArgs(device, ['push', item.file.path, remotePath]),
        );
      } on Object catch (error) {
        throw AdbPushException(
          'adb push failed for ${item.relative}: $error',
          pushed: List.unmodifiable(pushed),
          failedPath: item.relative,
        );
      }
      if (result.exitCode != 0) {
        final message = _errorText(result);
        final denied = message.toLowerCase().contains(
          'operation not permitted',
        );
        throw AdbPushException(
          'adb push failed for ${item.relative}'
          '${message.isEmpty ? '' : ': $message'}'
          '${denied ? ' (the phone refused to create $remotePath; pick a writable folder such as /sdcard/Music)' : ''}',
          pushed: List.unmodifiable(pushed),
          failedPath: item.relative,
        );
      }
      totalSent += size;
      pushed.add(AdbPushedFile(relativePath: item.relative, bytes: size));
      final now = DateTime.now();
      final elapsed = now.difference(lastTime).inMilliseconds;
      double speed;
      if (elapsed >= 250) {
        speed = (totalSent - lastBytes) * 1000.0 / elapsed;
        lastTime = now;
        lastBytes = totalSent;
      } else {
        final totalElapsed = now.difference(started).inMilliseconds;
        speed = totalElapsed > 0 ? totalSent * 1000.0 / totalElapsed : 0;
      }
      final eta = speed > 0 ? ((totalBytes - totalSent) / speed).round() : null;
      onProgress?.call(
        SyncTransferUpdate(
          name: item.relative,
          fileIndex: index + 1,
          fileCount: files.length,
          fileTransferred: size,
          fileTotal: size,
          totalTransferred: totalSent,
          totalBytes: totalBytes,
          speedBytesPerSec: speed,
          etaSeconds: eta,
        ),
      );
    }
    return AdbPushSummary(
      remoteDir: target,
      files: pushed,
      totalBytes: totalSent,
    );
  }

  static Future<List<({File file, String relative})>> _collectLocalFiles(
    List<String> paths,
  ) async {
    final out = <({File file, String relative})>[];
    for (final path in paths) {
      final type = FileSystemEntity.typeSync(path);
      if (type == FileSystemEntityType.directory) {
        final root = Directory(path);
        final base = p.basename(p.normalize(root.path));
        await for (final entry in root.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entry is File) {
            final relative = p.relative(entry.path, from: root.path);
            // Android shared storage rejects characters such as '?' when
            // creating files, even when the folder itself already exists.
            out.add((
              file: entry,
              relative: sanitizeRelativePath(
                '$base/${relative.replaceAll(p.separator, '/')}',
              ),
            ));
          }
        }
      } else if (type == FileSystemEntityType.file) {
        final file = File(path);
        out.add((file: file, relative: sanitizeComponent(p.basename(path))));
      } else {
        throw AdbException('Not a file or folder: $path');
      }
    }
    return out;
  }

  /// Normalizes an absolute phone path and rejects traversal.
  static String normalizeRemotePath(String input) {
    final path = input.trim();
    if (path.isEmpty) {
      throw const AdbException('Choose a destination folder on the phone.');
    }
    if (!path.startsWith('/')) {
      throw const AdbException(
        'Phone destination must be an absolute path, e.g. /sdcard/Music.',
      );
    }
    if (path.contains('\u0000')) {
      throw const AdbException('Invalid phone path.');
    }
    final parts = <String>[];
    for (final part in path.replaceAll('\\', '/').split('/')) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        throw const AdbException('Phone destination cannot contain ..');
      }
      parts.add(part);
    }
    return '/${parts.join('/')}';
  }

  /// Joins [relative] under the absolute phone directory [dir].
  static String joinRemote(String dir, String relative) {
    final cleanDir = normalizeRemotePath(dir);
    final parts = <String>[];
    for (final part in relative.replaceAll('\\', '/').split('/')) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        throw const AdbException('Unsafe remote path');
      }
      parts.add(part);
    }
    if (parts.isEmpty) return cleanDir;
    final cleanRel = parts.join('/');
    return cleanDir == '/' ? '/$cleanRel' : '$cleanDir/$cleanRel';
  }

  /// Single-quotes a value for the phone's POSIX shell.
  static String shellQuote(String value) =>
      "'${value.replaceAll("'", "'\\''")}'";

  static String _errorText(ProcessResult result) {
    final stderr = '${result.stderr}'.trim();
    final stdout = '${result.stdout}'.trim();
    return _clean(stderr.isNotEmpty ? stderr : stdout);
  }

  static String _clean(Object? value) {
    final text = '$value'.trim();
    return text.length > 300 ? '${text.substring(0, 300)}…' : text;
  }
}

class AdbException implements Exception {
  const AdbException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// A push that failed after transferring some files. [pushed] lists the files
/// that reached the phone so a retry can skip them.
class AdbPushException extends AdbException {
  const AdbPushException(
    super.message, {
    required this.pushed,
    required this.failedPath,
  });

  final List<AdbPushedFile> pushed;
  final String failedPath;
}

class AdbDeviceInfo {
  const AdbDeviceInfo({required this.serial, required this.state});

  final String serial;
  final String state;
}

class AdbDeviceStatus {
  const AdbDeviceStatus({required this.ok, required this.message, this.device});

  final bool ok;
  final String message;
  final String? device;
}

class AdbRemoteListing {
  const AdbRemoteListing({
    required this.path,
    required this.directories,
    required this.files,
  });

  final String path;
  final List<String> directories;
  final List<String> files;
}

class AdbPushedFile {
  const AdbPushedFile({required this.relativePath, required this.bytes});

  final String relativePath;
  final int bytes;
}

class AdbPushSummary {
  const AdbPushSummary({
    required this.remoteDir,
    required this.files,
    required this.totalBytes,
  });

  final String remoteDir;
  final List<AdbPushedFile> files;
  final int totalBytes;
}
