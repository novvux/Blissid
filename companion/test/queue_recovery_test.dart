// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:blissid_companion/core/db/app_database.dart';
import 'package:blissid_companion/core/youtube/queue_recovery.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> seedEntry(String id, String state) async {
    await db
        .into(db.playlists)
        .insert(
          PlaylistsCompanion.insert(
            id: 'p1',
            url: 'https://www.youtube.com/playlist?list=PL1',
            title: 'Fixture',
            resolvedAt: DateTime.now(),
          ),
        );
    await db
        .into(db.playlistEntries)
        .insert(
          PlaylistEntriesCompanion.insert(
            id: id,
            playlistId: 'p1',
            videoId: id,
            position: 1,
            rawTitle: 'Track $id',
            updatedAt: DateTime.now(),
            state: Value(state),
          ),
        );
  }

  test('a row stuck downloading becomes failed/interrupted', () async {
    await seedEntry('e1', 'downloading');
    expect(await QueueRecovery.recover(db), 1);
    final row = await db.select(db.playlistEntries).getSingle();
    expect(row.state, 'failed');
    expect(row.errorCode, 'interrupted');
    expect(row.progress, 0);
  });

  test('done rows are never touched or re-downloaded', () async {
    await seedEntry('e2', 'done');
    expect(await QueueRecovery.recover(db), 0);
    final row = await db.select(db.playlistEntries).getSingle();
    expect(row.state, 'done');
    expect(row.errorCode, isNull);
  });

  test('later stages keep their completed work', () async {
    await seedEntry('e3', 'tagged');
    expect(await QueueRecovery.recover(db), 0);
    final row = await db.select(db.playlistEntries).getSingle();
    expect(row.state, 'tagged');
  });

  test('a unique playlist/video pair is enforced', () async {
    await seedEntry('e4', 'queued');
    await expectLater(
      db
          .into(db.playlistEntries)
          .insert(
            PlaylistEntriesCompanion.insert(
              id: 'e5',
              playlistId: 'p1',
              videoId: 'e4',
              position: 2,
              rawTitle: 'Duplicate',
              updatedAt: DateTime.now(),
            ),
          ),
      throwsA(anything),
    );
  });
}
