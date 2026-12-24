// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:blissid_companion/core/db/app_database.dart';
import 'package:blissid_companion/core/settings/companion_settings.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('proxy survives a save/load round-trip', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = SettingsRepository(db);
    await repo.save(const CompanionSettings(proxy: 'http://127.0.0.1:8080'));
    expect((await repo.load()).proxy, 'http://127.0.0.1:8080');
    await repo.save((await repo.load()).copyWith(proxy: 'socks5://10.0.0.2:1080'));
    expect((await repo.load()).proxy, 'socks5://10.0.0.2:1080');
  });
}
