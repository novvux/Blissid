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

  test('upgrades a v3 database with subscriptions tables and keeps data', () async {
    final directory = Directory.systemTemp.createTempSync('blissid_migrate_v3');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/blissid_companion.sqlite');

    // Build a v4 file so the v1..v3 schema is exact, then remove the v4
    // additions and mark it as v3 to exercise the real upgrade path.
    final seeded = AppDatabase(NativeDatabase(file));
    await seeded
        .into(seeded.playlists)
        .insert(
          PlaylistsCompanion.insert(
            id: 'p1',
            url: 'https://www.youtube.com/playlist?list=PL1',
            title: 'Existing Playlist',
            resolvedAt: DateTime(2026, 1, 1),
          ),
        );
    await seeded
        .into(seeded.settingsEntries)
        .insert(
          SettingsEntriesCompanion.insert(
            key: 'libraryRoot',
            value: '/music/library',
          ),
        );
    await seeded.customStatement('DROP TABLE subscription_items');
    await seeded.customStatement('DROP TABLE subscriptions');
    await seeded.customStatement('PRAGMA user_version = 3');
    await seeded.close();

    final db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    final playlists = await db.select(db.playlists).get();
    expect(playlists.single.title, 'Existing Playlist');
    expect((await SettingsRepositoryForMigration.readRoot(db)), '/music/library');
    final version = await db.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.first, db.schemaVersion);

    await db
        .into(db.subscriptions)
        .insert(
          SubscriptionsCompanion.insert(
            id: 'sub1',
            source: 'youtube',
            ref: 'https://www.youtube.com/@fixture',
            createdAt: DateTime(2026, 1, 2),
          ),
        );
    await db
        .into(db.subscriptionItems)
        .insert(
          SubscriptionItemsCompanion.insert(
            id: 'item1',
            subscriptionId: 'sub1',
            itemKey: 'vid1',
            title: 'First Track',
            firstSeenAt: DateTime(2026, 1, 2),
          ),
        );
    final items = await db.select(db.subscriptionItems).get();
    expect(items.single.itemKey, 'vid1');
    expect(items.single.state, 'new');
    expect((await db.select(db.subscriptions).get()).single.sourceLimit, 30);
  });

  test('upgrades a v4 database with track_features and cascades', () async {
    final directory = Directory.systemTemp.createTempSync('blissid_migrate_v4');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/blissid_companion.sqlite');

    final seeded = AppDatabase(NativeDatabase(file));
    await seeded
        .into(seeded.tracks)
        .insert(
          TracksCompanion.insert(
            id: 'track1',
            videoId: 'vid1',
            filePath: 'Artist/Album/01 - Song.opus',
            title: 'Song',
            artist: 'Artist',
            album: 'Album',
            albumArtist: 'Artist',
            createdAt: DateTime(2026, 1, 1),
            updatedAt: DateTime(2026, 1, 1),
          ),
        );
    await seeded.customStatement('DROP TABLE track_features');
    await seeded.customStatement('PRAGMA user_version = 4');
    await seeded.close();

    final db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    final version = await db.customSelect('PRAGMA user_version').getSingle();
    expect(version.data.values.first, db.schemaVersion);
    expect(await db.select(db.trackFeatures).get(), isEmpty);
    expect((await db.select(db.tracks).get()).single.title, 'Song');

    await db
        .into(db.trackFeatures)
        .insert(
          TrackFeaturesCompanion.insert(
            trackId: 'track1',
            featuresJson: '[1.0, 2.0]',
            engineVersion: 'blissid-core@test',
            analyzedAt: DateTime(2026, 1, 2),
          ),
        );
    expect(
      (await db.select(db.trackFeatures).get()).single.featuresJson,
      '[1.0, 2.0]',
    );

    await (db.delete(db.tracks)..where((t) => t.id.equals('track1'))).go();
    expect(await db.select(db.trackFeatures).get(), isEmpty);
  });
}

/// Tiny reader so the migration assertion does not depend on settings layout
/// details elsewhere.
class SettingsRepositoryForMigration {
  static Future<String> readRoot(AppDatabase db) async {
    final row = await (db.select(db.settingsEntries)
          ..where((t) => t.key.equals('libraryRoot')))
        .getSingle();
    return row.value;
  }
}
