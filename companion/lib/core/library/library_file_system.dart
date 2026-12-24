// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../platform/saf_folder.dart';
import '../sync/sync_protocol.dart';

/// Destination of the library tree. Desktop writes straight to a directory;
/// Android writes into a SAF tree URI.
abstract class LibraryFileSystem implements SyncFileSink {
  Future<void> ensureDirectory(String relativeDir);

  @override
  Future<bool> fileExists(String relativePath);

  @override
  Future<void> importFile(String localPath, String relativePath);

  Future<void> writeText(String relativePath, String contents);

  Future<void> delete(String relativePath);
}

class LocalLibraryFileSystem implements LibraryFileSystem, SyncFileLister {
  LocalLibraryFileSystem(this.root);

  final String root;

  String get rootPath => root;

  String _absolute(String relativePath) =>
      '$root${Platform.pathSeparator}${relativePath.replaceAll('/', Platform.pathSeparator)}';

  @override
  Future<void> ensureDirectory(String relativeDir) async {
    await Directory(_absolute(relativeDir)).create(recursive: true);
  }

  @override
  @override
  @override
  Future<bool> fileExists(String relativePath) =>
      File(_absolute(relativePath)).exists();

  @override
  @override
  Future<void> importFile(String localPath, String relativePath) async {
    final target = File(_absolute(relativePath));
    await target.parent.create(recursive: true);
    final source = File(localPath);
    // Write to a sibling temp name first so a crash never leaves a half file
    // under the final name, then rename atomically.
    final temp = File('${target.path}.blissid-part');
    if (await temp.exists()) await temp.delete();
    await source.copy(temp.path);
    await temp.rename(target.path);
    if (await source.exists()) await source.delete();
  }

  @override
  Future<List<String>> listFiles() async {
    final root = Directory(rootPath);
    if (!root.existsSync()) return const [];
    final out = <String>[];
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        final relative = p.relative(entity.path, from: root.path);
        if (!relative.endsWith('.blissid-part')) {
          out.add(relative.replaceAll(Platform.pathSeparator, '/'));
        }
      }
    }
    out.sort();
    return out;
  }

  @override
  Future<void> writeText(String relativePath, String contents) async {
    final target = File(_absolute(relativePath));
    await target.parent.create(recursive: true);
    final temp = File('${target.path}.blissid-part');
    await temp.writeAsString(contents, flush: true);
    await temp.rename(target.path);
  }

  @override
  Future<void> delete(String relativePath) async {
    final file = File(_absolute(relativePath));
    if (await file.exists()) await file.delete();
  }
}

class SafLibraryFileSystem implements LibraryFileSystem {
  SafLibraryFileSystem(this.treeUri, {SafFolderChannel? channel})
    : _channel = channel ?? SafFolderChannel();

  final String treeUri;
  final SafFolderChannel _channel;

  @override
  Future<void> ensureDirectory(String relativeDir) async {
    if (relativeDir.isEmpty) return;
    await _channel.makeDirectory(treeUri, relativeDir);
  }

  @override
  Future<bool> fileExists(String relativePath) =>
      _channel.exists(treeUri, relativePath);

  @override
  @override
  Future<void> importFile(String localPath, String relativePath) async {
    final parent = relativePath.contains('/')
        ? relativePath.substring(0, relativePath.lastIndexOf('/'))
        : '';
    if (parent.isNotEmpty) await ensureDirectory(parent);
    final bytes = await File(localPath).readAsBytes();
    await _channel.write(treeUri, relativePath, bytes);
    await File(localPath).delete();
  }

  @override
  Future<void> writeText(String relativePath, String contents) async {
    final parent = relativePath.contains('/')
        ? relativePath.substring(0, relativePath.lastIndexOf('/'))
        : '';
    if (parent.isNotEmpty) await ensureDirectory(parent);
    await _channel.write(treeUri, relativePath, utf8.encode(contents));
  }

  @override
  Future<void> delete(String relativePath) => _channel.delete(treeUri, relativePath);
}
