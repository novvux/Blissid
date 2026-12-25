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

/// A followed artist/channel whose new tracks are picked up automatically.
/// `source` is the upstream kind (`youtube` now, `yandex` later); `ref` is the
/// canonical upstream identifier (for YouTube the canonical channel URL).
class Subscriptions extends Table {
  TextColumn get id => text()();
  TextColumn get source => text()();
  TextColumn get ref => text()();
  TextColumn get displayName => text().withDefault(const Constant(''))();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  IntColumn get sourceLimit => integer().withDefault(const Constant(30))();
  IntColumn get minDurationSec => integer().withDefault(const Constant(0))();
  DateTimeColumn get lastCheckedAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {source, ref},
  ];
}

/// One upstream item (video/track) seen for a subscription. `itemKey` is the
/// stable upstream id (YouTube video id), `state` moves new → queued →
/// done/failed, or jumps to skipped for filtered/unavailable items.
class SubscriptionItems extends Table {
  TextColumn get id => text()();
  TextColumn get subscriptionId =>
      text().references(Subscriptions, #id, onDelete: KeyAction.cascade)();
  TextColumn get itemKey => text()();
  TextColumn get title => text()();
  TextColumn get artist => text().nullable()();
  IntColumn get durationSec => integer().nullable()();
  TextColumn get url => text().nullable()();
  TextColumn get state => text().withDefault(const Constant('new'))();
  TextColumn get entryId =>
      text().nullable().references(PlaylistEntries, #id, onDelete: KeyAction.setNull)();
  TextColumn get playlistId =>
      text().nullable().references(Playlists, #id, onDelete: KeyAction.setNull)();
  TextColumn get error => text().nullable()();
  DateTimeColumn get firstSeenAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {subscriptionId, itemKey},
  ];
}

/// Bliss feature vector for a library track, keyed by the track row. Stored
/// as JSON text so exports and diagnostics stay readable; `engineVersion`
/// records which blissid-core produced it so an engine bump can re-analyse.
class TrackFeatures extends Table {
  TextColumn get trackId =>
      text().references(Tracks, #id, onDelete: KeyAction.cascade)();
  TextColumn get featuresJson => text()();
  TextColumn get engineVersion => text()();
  DateTimeColumn get analyzedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {trackId};

  @override
  String get tableName => 'track_features';
}

@DriftDatabase(
  tables: [
    Playlists,
    PlaylistEntries,
    Tracks,
    LyricsTable,
    SettingsEntries,
    Subscriptions,
    SubscriptionItems,
    TrackFeatures,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  @override
  int get schemaVersion => 5;

  Future<bool> _hasColumn(String table, String column) async {
    final rows = await customSelect('PRAGMA table_info($table)').get();
    return rows.any((row) => row.data['name'] == column);
  }

  Future<bool> _hasTable(String table) async {
    final row = await customSelect(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
      variables: [Variable<String>(table)],
    ).getSingleOrNull();
    return row != null;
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
      if (from < 4) {
        // v4: subscriptions + their discovered items. Guarded so a stale
        // user_version marker on an already-v4 database stays harmless.
        if (!await _hasTable('subscriptions')) {
          await m.createTable(subscriptions);
        }
        if (!await _hasTable('subscription_items')) {
          await m.createTable(subscriptionItems);
        }
      }
      if (from < 5) {
        // v5: per-track Bliss feature vectors.
        if (!await _hasTable('track_features')) {
          await m.createTable(trackFeatures);
        }
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      // The Linux desktop GUI and headless tools (including the systemd timer)
      // share one SQLite file across processes. WAL allows readers while
      // another process writes, and busy_timeout avoids immediate SQLITE_BUSY
      // errors when two processes commit at the same time.
      await customStatement('PRAGMA busy_timeout = 10000');
      await customStatement('PRAGMA journal_mode = WAL');
    },
  );
}
