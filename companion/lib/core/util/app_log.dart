// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

/// Rotating log file under the app support directory, plus a diagnostics
/// string the settings screen can copy.
class AppLog {
  AppLog(this.directory, {this.maxBytes = 512 * 1024, this.keepFiles = 3});

  final Directory directory;
  final int maxBytes;
  final int keepFiles;
  final List<String> _memory = [];

  File get _file => File('${directory.path}/companion.log');

  List<String> get recent => List.unmodifiable(_memory);

  Future<void> write(String message) async {
    final line =
        '${DateTime.now().toIso8601String()} $message';
    _memory.add(line);
    if (_memory.length > 500) _memory.removeAt(0);
    try {
      await directory.create(recursive: true);
      final file = _file;
      if (await file.exists() && await file.length() > maxBytes) {
        await _rotate();
      }
      await file.writeAsString('$line\n', mode: FileMode.append, flush: true);
    } on FileSystemException {
      // Logging must never break the import.
    }
  }

  Future<void> _rotate() async {
    for (var index = keepFiles - 1; index >= 1; index--) {
      final from = File('${directory.path}/companion.$index.log');
      final to = File('${directory.path}/companion.${index + 1}.log');
      if (await from.exists()) {
        if (await to.exists()) await to.delete();
        await from.rename(to.path);
      }
    }
    if (await _file.exists()) {
      final target = File('${directory.path}/companion.1.log');
      if (await target.exists()) await target.delete();
      await _file.rename(target.path);
    }
  }

  Future<String> diagnostics() async {
    final buffer = StringBuffer('Blissid Companion diagnostics\n');
    buffer.writeln('platform: ${Platform.operatingSystem}');
    buffer.writeln('dart: ${Platform.version}');
    buffer.writeln('log: ${_file.path}');
    buffer.writeln();
    buffer.writeln(recent.join('\n'));
    return buffer.toString();
  }

  Future<void> clear() async {
    _memory.clear();
    try {
      final dir = directory;
      if (await dir.exists()) {
        await for (final entity in dir.list()) {
          if (entity is File && entity.path.contains('companion.')) {
            await entity.delete();
          }
        }
      }
    } on FileSystemException {
      // Ignore.
    }
  }
}
