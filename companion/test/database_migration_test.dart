// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/db/app_database.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('migrates the old player-companion database to the new schema', () async {
    final directory = Directory.systemTemp.createTempSync('blissid_migrate');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/blissid_companion.sqlite');

    final raw = sqlite3.open(file.path);
    raw.execute('''
      CREATE TABLE sources (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL,
        label TEXT NOT NULL,
        location TEXT NOT NULL
      )
    ''');
    raw.execute('''
      CREATE TABLE kv_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)
    ''');
    raw.execute("INSERT INTO kv_settings VALUES ('theme', 'dark')");
    raw.execute('PRAGMA user_version = 1');
    raw.close();

    final db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);

    // The first query opens the database and runs the migration.
    expect(await db.select(db.playlistEntries).get(), isEmpty);
    expect(await db.select(db.tracks).get(), isEmpty);
    final version = await db
        .customSelect('PRAGMA user_version')
        .getSingle();
    expect(version.data.values.first, db.schemaVersion);
  });

  test('keeps data when the database already has the new tables', () async {
    final directory = Directory.systemTemp.createTempSync('blissid_migrate2');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/blissid_companion.sqlite');
    final db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    await db
        .into(db.settingsEntries)
        .insert(
          SettingsEntriesCompanion.insert(
            key: 'libraryRoot',
            value: 'content://tree/music',
          ),
        );
    await db.customStatement('PRAGMA user_version = 1');
    await db.close();

    final reopened = AppDatabase(NativeDatabase(file));
    addTearDown(reopened.close);
    final rows = await reopened.select(reopened.settingsEntries).get();
    expect(rows.single.value, 'content://tree/music');
  });
}
