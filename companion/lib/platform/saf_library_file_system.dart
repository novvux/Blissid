// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';
import 'dart:io';

import '../core/library/library_file_system.dart';
import 'saf_folder.dart';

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
