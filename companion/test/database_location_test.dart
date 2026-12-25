// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:blissid_companion/core/db/database_location.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('default shared data dir is under ~/.local/share', () {
    final dir = defaultSharedDataDirectory(
      environment: {'HOME': '/home/tester'},
    );
    expect(dir.path, '/home/tester/.local/share/blissid_companion');
    final file = defaultSharedDatabaseFile(
      environment: {'HOME': '/home/tester'},
    );
    expect(
      file.path,
      '/home/tester/.local/share/blissid_companion/blissid_companion.sqlite',
    );
  });

  test('XDG_DATA_HOME wins when set', () {
    final dir = defaultSharedDataDirectory(
      environment: {'HOME': '/home/tester', 'XDG_DATA_HOME': '/data/xdg'},
    );
    expect(dir.path, '/data/xdg/blissid_companion');
  });
}
