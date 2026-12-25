// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:path/path.dart' as p;

/// Shared data directory used by the Linux desktop GUI and the headless tools:
/// `~/.local/share/blissid_companion` (honouring `XDG_DATA_HOME` when set).
Directory defaultSharedDataDirectory({Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  final xdg = env['XDG_DATA_HOME']?.trim();
  final String base;
  if (xdg != null && xdg.isNotEmpty) {
    base = xdg;
  } else {
    final home = env['HOME'];
    final root = (home == null || home.isEmpty)
        ? Directory.current.path
        : home;
    base = p.join(root, '.local', 'share');
  }
  return Directory(p.join(base, 'blissid_companion'));
}

/// The one SQLite file shared by the GUI and CLI by default.
File defaultSharedDatabaseFile({Map<String, String>? environment}) => File(
  p.join(
    defaultSharedDataDirectory(environment: environment).path,
    'blissid_companion.sqlite',
  ),
);
