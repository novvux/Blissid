// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:file_selector/file_selector.dart';

import 'saf_folder.dart';

/// Directory and file picking. Desktop uses native dialogs; Android uses the
/// SAF tree picker implemented in MainActivity.
class FolderPicker {
  const FolderPicker();

  Future<String?> pickDirectory({String? initialDirectory}) async {
    if (Platform.isAndroid) {
      return SafFolderChannel().pickDirectory();
    }
    return getDirectoryPath(
      initialDirectory: initialDirectory,
      confirmButtonText: 'Choose folder',
    );
  }

  /// Picks one or more directories. Android's SAF tree picker selects a
  /// single tree, so it returns at most one path there.
  Future<List<String>> pickDirectories({String? initialDirectory}) async {
    if (Platform.isAndroid) {
      final path = await SafFolderChannel().pickDirectory();
      return path == null ? const [] : [path];
    }
    final paths = await getDirectoryPaths(
      initialDirectory: initialDirectory,
      confirmButtonText: 'Choose folders',
    );
    return paths.whereType<String>().toList();
  }

  /// Picks a file and returns a real local path. On Android the SAF URI is
  /// copied into [cacheDirectory] because native tools cannot read a URI.
  Future<String?> pickFileAsLocalPath({
    required Directory cacheDirectory,
    List<XTypeGroup> groups = const [],
  }) async {
    if (Platform.isAndroid) {
      final channel = SafFolderChannel();
      final uri = await channel.pickFile();
      if (uri == null) return null;
      final bytes = await channel.readUri(uri);
      if (bytes == null) return null;
      await cacheDirectory.create(recursive: true);
      final name = uri.split('/').last;
      final target = File('${cacheDirectory.path}/$name');
      await target.writeAsBytes(bytes, flush: true);
      return target.path;
    }
    final file = await openFile(acceptedTypeGroups: groups);
    return file?.path;
  }

  /// Picks multiple local files (desktop native dialog).
  Future<List<String>> pickFilesAsLocalPaths({
    List<XTypeGroup> groups = const [],
  }) async {
    final files = await openFiles(acceptedTypeGroups: groups);
    return files.map((file) => file.path).toList();
  }

  /// Opens the system file manager. Android has no generic folder opener, so
  /// the caller shows the path instead.
  Future<bool> openFolder(String absolutePath) async {
    if (Platform.isAndroid) return false;
    final ProcessResult result;
    if (Platform.isLinux) {
      result = await Process.run('xdg-open', [absolutePath]);
    } else if (Platform.isMacOS) {
      result = await Process.run('open', [absolutePath]);
    } else if (Platform.isWindows) {
      result = await Process.run('explorer', [absolutePath]);
    } else {
      return false;
    }
    return result.exitCode == 0;
  }
}
