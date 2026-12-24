// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:drift/drift.dart';

part 'app_database.g.dart';

/// One resolved YouTube playlist.
class Playlists extends Table {
  TextColumn get id => text()();
  TextColumn get url => text()();
  TextColumn get title => text()();
  TextColumn get channel => text().nullable()();
  TextColumn get thumbnailUrl => text().nullable()();
  DateTimeColumn get resolvedAt => dateTime()();
  TextColumn get optionsJson => text().withDefault(const Constant('{}'))();
  BoolColumn get paused => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// One video inside a playlist, with its pipeline state.
class PlaylistEntries extends Table {
  TextColumn get id => text()();
  TextColumn get playlistId =>
      text().references(Playlists, #id, onDelete: KeyAction.cascade)();
  TextColumn get videoId => text()();
  IntColumn get position => integer()();
  TextColumn get rawTitle => text()();
  TextColumn get rawUploader => text().nullable()();
  IntColumn get durationSec => integer().nullable()();
  TextColumn get state => text().withDefault(const Constant('resolved'))();
  TextColumn get errorCode => text().nullable()();
  TextColumn get errorMessage => text().nullable()();
  TextColumn get trackId => text().nullable()();
  RealColumn get progress => real().withDefault(const Constant(0))();
  RealColumn get speedBytesPerSec => real().nullable()();
  IntColumn get etaSeconds => integer().nullable()();
  BoolColumn get needsReview => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {playlistId, videoId},
  ];
}

/// A downloaded and tagged track in the local library.
class Tracks extends Table {
  TextColumn get id => text()();
  TextColumn get videoId => text().unique()();
  TextColumn get filePath => text()();
  TextColumn get title => text()();
  TextColumn get artist => text()();
  TextColumn get album => text()();
  TextColumn get albumArtist => text()();
  IntColumn get trackNo => integer().nullable()();
  IntColumn get discNo => integer().nullable()();
  IntColumn get year => integer().nullable()();
  TextColumn get genre => text().nullable()();
  TextColumn get isrc => text().nullable()();
  TextColumn get mbid => text().nullable()();
  TextColumn get artworkPath => text().nullable()();
  IntColumn get durationMs => integer().withDefault(const Constant(0))();
  TextColumn get metadataSourceJson => text().withDefault(const Constant('{}'))();
  TextColumn get lyricsState => text().withDefault(const Constant('none'))();
  TextColumn get sourceUrl => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Best lyrics found for a track.
class LyricsTable extends Table {
  TextColumn get trackId => text().references(Tracks, #id, onDelete: KeyAction.cascade)();
  TextColumn get source => text()();
  TextColumn get syncedText => text().nullable()();
  TextColumn get plainText => text().nullable()();
  RealColumn get matchScore => real().withDefault(const Constant(0))();
  TextColumn get sourceId => text().nullable()();
  DateTimeColumn get fetchedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {trackId};

  @override
  String get tableName => 'lyrics';
}

/// Key/value application settings.
class SettingsEntries extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};

  @override
  String get tableName => 'settings';
}

@DriftDatabase(
  tables: [
    Playlists,
    PlaylistEntries,
    Tracks,
    LyricsTable,
    SettingsEntries,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  @override
  int get schemaVersion => 3;

  Future<bool> _hasColumn(String table, String column) async {
    final rows = await customSelect('PRAGMA table_info($table)').get();
    return rows.any((row) => row.data['name'] == column);
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) => m.createAll(),
    onUpgrade: (m, from, to) async {
      // Version 1 was shared with the old player-companion database, whose
      // tables have nothing to do with this schema. If our tables are absent,
      // recreate from scratch (old-feature data is obsolete by design).
      final existing = await customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'playlist_entries'",
      ).getSingleOrNull();
      if (existing == null) {
        for (final entity in allSchemaEntities) {
          await m.drop(entity);
        }
        await m.createAll();
        return;
      }
      if (from < 3) {
        // v3: live speed/ETA on entries and a pause flag on playlists.
        if (!await _hasColumn('playlist_entries', 'speed_bytes_per_sec')) {
          await m.addColumn(
            playlistEntries,
            playlistEntries.speedBytesPerSec,
          );
        }
        if (!await _hasColumn('playlist_entries', 'eta_seconds')) {
          await m.addColumn(playlistEntries, playlistEntries.etaSeconds);
        }
        if (!await _hasColumn('playlists', 'paused')) {
          await m.addColumn(playlists, playlists.paused);
        }
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );
}
