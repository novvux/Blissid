// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:blissid_companion/core/db/app_database.dart';
import 'package:blissid_companion/core/library/library_file_system.dart';
import 'package:blissid_companion/core/library/library_writer.dart';
import 'package:blissid_companion/core/lyrics/lrclib_client.dart';
import 'package:blissid_companion/core/lyrics/lyrics_service.dart';
import 'package:blissid_companion/core/metadata/artwork_service.dart';
import 'package:blissid_companion/core/metadata/metadata_service.dart';
import 'package:blissid_companion/core/metadata/musicbrainz_client.dart';
import 'package:blissid_companion/core/settings/companion_settings.dart';
import 'package:blissid_companion/core/util/http_client.dart';
import 'package:blissid_companion/core/vectors/portable_recommendations.dart';
import 'package:blissid_companion/core/vectors/track_feature_service.dart';
import 'package:blissid_companion/core/youtube/download_orchestrator.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fakes.dart';

const _featureA = [
  0.0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0, 1.1, //
  1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.9, 2.0, 2.1, 2.2,
];

Future<Track> _insertTrack(
  AppDatabase db, {
  required String id,
  required String videoId,
  required String title,
  String artist = 'Fixture Artist',
  String album = 'Fixture Album',
  String? filePath,
  int durationMs = 1000,
  DateTime? createdAt,
}) async {
  final now = createdAt ?? DateTime(2026, 1, 1);
  await db
      .into(db.tracks)
      .insert(
        TracksCompanion.insert(
          id: id,
          videoId: videoId,
          filePath: filePath ?? '$id.wav',
          title: title,
          artist: artist,
          album: album,
          albumArtist: artist,
          durationMs: Value(durationMs),
          createdAt: now,
          updatedAt: now,
        ),
      );
  return (db.select(db.tracks)..where((t) => t.id.equals(id))).getSingle();
}

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  test('analyzeLibrary fills missing features, skips current and honors force',
      () async {
    final library = Directory.systemTemp.createTempSync('blissid_features');
    addTearDown(() => library.deleteSync(recursive: true));
    File('${library.path}/a.wav').writeAsBytesSync([1, 2, 3]);
    Directory('${library.path}/sub').createSync();
    File('${library.path}/sub/b.opus').writeAsBytesSync([4, 5, 6]);

    final repository = SettingsRepository(db);
    await repository.save(CompanionSettings(libraryRoot: library.path));
    await _insertTrack(
      db,
      id: 't1',
      videoId: 'v1',
      title: 'Alpha',
      filePath: 'a.wav',
      createdAt: DateTime(2026, 1, 1),
    );
    await _insertTrack(
      db,
      id: 't2',
      videoId: 'v2',
      title: 'Beta',
      filePath: 'sub/b.opus',
      createdAt: DateTime(2026, 1, 2),
    );
    final rust = FakeRustCore(analyzeFeatures: _featureA);
    final service = TrackFeatureService(
      db: db,
      rust: rust,
      settingsRepository: repository,
      clock: () => DateTime(2026, 2, 3, 4, 5, 6),
    );

    final events = <FeatureAnalysisProgress>[];
    final first = await service.analyzeLibrary(onProgress: events.add);
    expect(first.total, 2);
    expect(first.analyzed, 2);
    expect(first.skipped, 0);
    expect(first.failed, 0);
    expect(first.missing, 0);
    expect(events, hasLength(2));
    expect(rust.analyzeCalls, 2);
    expect(rust.analyzedIsOpus, [false, true]);
    expect(rust.analyzedPaths.last.endsWith('sub/b.opus'), isTrue);

    final rows = await db.select(db.trackFeatures).get();
    expect(rows, hasLength(2));
    expect(rows.every((r) => r.engineVersion == blissEngineVersion), isTrue);
    expect(
      rows.every((r) => r.analyzedAt == DateTime(2026, 2, 3, 4, 5, 6)),
      isTrue,
    );
    expect(
      decodeFeatureVector(rows.first.featuresJson),
      Float32List.fromList(_featureA).toList(),
    );

    final second = await service.analyzeLibrary();
    expect(second.analyzed, 0);
    expect(second.skipped, 2);
    expect(rust.analyzeCalls, 2);

    // A stale engine marker makes just that row eligible again.
    await (db.update(db.trackFeatures)
          ..where((t) => t.trackId.equals('t1')))
        .write(const TrackFeaturesCompanion(engineVersion: Value('old-engine')));
    final third = await service.analyzeLibrary();
    expect(third.analyzed, 1);
    expect(third.skipped, 1);
    expect(rust.analyzeCalls, 3);

    final forced = await service.analyzeLibrary(force: true);
    expect(forced.analyzed, 2);
    expect(forced.skipped, 0);
    expect(rust.analyzeCalls, 5);
  });

  test('failures and missing files do not abort the pass or throw', () async {
    final library = Directory.systemTemp.createTempSync('blissid_features_fail');
    addTearDown(() => library.deleteSync(recursive: true));
    File('${library.path}/good.wav').writeAsBytesSync([1]);
    File('${library.path}/bad.wav').writeAsBytesSync([2]);
    final repository = SettingsRepository(db);
    await repository.save(CompanionSettings(libraryRoot: library.path));
    await _insertTrack(db, id: 'good', videoId: 'vg', title: 'Good', filePath: 'good.wav');
    await _insertTrack(db, id: 'bad', videoId: 'vb', title: 'Bad', filePath: 'bad.wav');
    await _insertTrack(
      db,
      id: 'missing',
      videoId: 'vm',
      title: 'Missing',
      filePath: 'gone.wav',
    );
    final rust = FakeRustCore(
      analyzeFails: (path) => path.endsWith('bad.wav'),
    );
    final service = TrackFeatureService(
      db: db,
      rust: rust,
      settingsRepository: repository,
    );
    final report = await service.analyzeLibrary();
    expect(report.total, 3);
    expect(report.analyzed, 1);
    expect(report.failed, 1);
    expect(report.missing, 1);
    expect(report.ok, isFalse);
    expect(report.errors.single, contains('vb'));
    final rows = await db.select(db.trackFeatures).get();
    expect(rows.map((r) => r.trackId), ['good']);

    // analyzeTrack swallows errors too and reports false.
    expect(await service.analyzeTrack('bad'), isFalse);
    expect(await service.analyzeTrack('missing'), isFalse);
    expect(await service.analyzeTrack('good'), isFalse); // up to date

    final bogus = TrackFeatureService(
      db: db,
      rust: FakeRustCore(analyzeFeatures: const [1.0, 2.0]),
      settingsRepository: repository,
    );
    final invalid = await bogus.analyzeLibrary(force: true);
    // good and bad both return an invalid 2-value vector; missing stays missing.
    expect(invalid.failed, 2);
    expect(invalid.analyzed, 0);
    expect(invalid.missing, 1);
  });

  test('library root must be set', () async {
    final repository = SettingsRepository(db);
    await repository.save(const CompanionSettings(libraryRoot: ''));
    final service = TrackFeatureService(
      db: db,
      rust: FakeRustCore(),
      settingsRepository: repository,
    );
    await expectLater(service.analyzeLibrary(), throwsStateError);
  });

  test('import pipeline analyses finished tracks and survives failures',
      () async {
    Future<void> runImport({required bool failAnalysis}) async {
      final library = Directory.systemTemp.createTempSync('blissid_pipe_feat');
      final support = Directory.systemTemp.createTempSync('blissid_pipe_sup');
      addTearDown(() {
        library.deleteSync(recursive: true);
        support.deleteSync(recursive: true);
      });
      final pipeDb = AppDatabase(NativeDatabase.memory());
      addTearDown(pipeDb.close);
      final repository = SettingsRepository(pipeDb);
      await repository.save(
        CompanionSettings(
          libraryRoot: library.path,
          lyricsEnabled: false,
          concurrency: 1,
        ),
      );
      final httpClient = ResilientHttpClient(
        MockClient((request) async => http.Response('no', 404)),
        maxAttempts: 1,
      );
      addTearDown(httpClient.close);
      final rust = FakeRustCore(
        analyzeFeatures: _featureA,
        analyzeFails: failAnalysis ? (_) => true : null,
      );
      final featureService = TrackFeatureService(
        db: pipeDb,
        rust: rust,
        settingsRepository: repository,
      );
      final orchestrator = DownloadOrchestrator(
        db: pipeDb,
        backend: FakeDownloadBackend(fixturePreview),
        rust: rust,
        metadata: MetadataService(
          musicBrainz: MusicBrainzClient(
            httpClient,
            userAgent: 'test',
            minInterval: Duration.zero,
            sleep: (_) async {},
          ),
          artwork: ArtworkService(httpClient),
        ),
        lyrics: LyricsService(client: LrclibClient(httpClient)),
        libraryWriter: LibraryWriter(fs: LocalLibraryFileSystem(library.path)),
        settings: repository,
        log: SilentAppLog(support),
        supportDirectory: support,
        featureService: featureService,
      );
      final playlistId = await orchestrator.createPlaylist(
        preview: fixturePreview,
        plan: const ImportPlanOptions(
          settings: CompanionSettings(lyricsEnabled: false),
        ),
      );
      await orchestrator.run(playlistId);
      await orchestrator.dispose();
      final entries = await pipeDb.select(pipeDb.playlistEntries).get();
      expect(
        entries.where((e) => e.state == 'done'),
        hasLength(2),
        reason: 'analysis failure must not fail entries',
      );
      expect(await pipeDb.select(pipeDb.tracks).get(), hasLength(2));
      final features = await pipeDb.select(pipeDb.trackFeatures).get();
      expect(rust.analyzeCalls, 2);
      if (failAnalysis) {
        expect(features, isEmpty);
      } else {
        expect(features, hasLength(2));
        expect(
          features.every((row) => decodeFeatureVector(row.featuresJson) != null),
          isTrue,
        );
      }
    }

    await runImport(failAnalysis: false);
    await runImport(failAnalysis: true);
  });

  test('exports PortableRecommendations matching the Kotlin DataJson shape',
      () async {
    final temp = Directory.systemTemp.createTempSync('blissid_export');
    addTearDown(() => temp.deleteSync(recursive: true));
    await _insertTrack(
      db,
      id: 't1',
      videoId: 'v1',
      title: 'beta',
      artist: 'Artist B; Artist A',
      album: 'Album',
      durationMs: 123000,
    );
    await _insertTrack(
      db,
      id: 't2',
      videoId: 'v2',
      title: 'Alpha',
      artist: 'Zed',
      album: '',
      durationMs: 0,
    );
    await _insertTrack(
      db,
      id: 't3',
      videoId: 'v3',
      title: 'zeta',
      artist: '',
      album: 'Unknown Album',
      durationMs: 5000,
    );
    await _insertTrack(db, id: 't4', videoId: 'v4', title: 'No features');
    await _insertTrack(db, id: 't5', videoId: 'v5', title: 'Broken');
    final now = DateTime(2026, 2, 3);
    Future<void> addFeatures(String trackId, List<double> values) =>
        db.into(db.trackFeatures).insert(
          TrackFeaturesCompanion.insert(
            trackId: trackId,
            featuresJson: encodeFeatureVector(values),
            engineVersion: blissEngineVersion,
            analyzedAt: now,
          ),
        );
    await addFeatures('t1', _featureA);
    await addFeatures('t2', _featureA.reversed.toList());
    await addFeatures('t3', List<double>.filled(23, 0.25));
    await db.into(db.trackFeatures).insert(
      TrackFeaturesCompanion.insert(
        trackId: 't5',
        featuresJson: '[1.0, 2.0]',
        engineVersion: blissEngineVersion,
        analyzedAt: now,
      ),
    );

    final document = await buildPortableRecommendations(db);
    expect(document.version, 1);
    expect(document.tracks.map((t) => t.title), ['Alpha', 'beta', 'zeta']);

    final map = document.toJson();
    expect(map.keys.toSet(), {'version', 'tracks'});
    final tracks = map['tracks'] as List;
    expect(tracks, hasLength(3));
    final alpha = tracks[0] as Map<String, Object>;
    expect(alpha.keys.toSet(), {'title', 'artists', 'durationMs', 'features'});
    expect(alpha['artists'], ['Zed']);
    expect(alpha['durationMs'], 0);
    expect(alpha['features'], _featureA.reversed.toList());
    final beta = tracks[1] as Map<String, Object>;
    expect(beta.keys.toSet(), {
      'title',
      'artists',
      'album',
      'durationMs',
      'features',
    });
    expect(beta['artists'], ['Artist B', 'Artist A']);
    expect(beta['album'], 'Album');
    expect(beta['durationMs'], 123000);
    expect(beta['features'], _featureA);
    final zeta = tracks[2] as Map<String, Object>;
    expect(zeta['artists'], isEmpty);
    expect(zeta.containsKey('album'), isFalse);

    final encoded = document.encode();
    expect(encoded, isNot(contains('"album": null')));
    final decoded = jsonDecode(encoded) as Map<String, dynamic>;
    expect(decoded['version'], 1);
    final decodedTracks = decoded['tracks'] as List;
    for (final item in decodedTracks.cast<Map<String, dynamic>>()) {
      expect(item['title'], isA<String>());
      expect(item['artists'], isA<List>());
      expect((item['artists'] as List).every((v) => v is String), isTrue);
      expect(item['durationMs'], isA<int>());
      expect(item['features'], isA<List>());
      final features = item['features'] as List;
      expect(features, hasLength(23));
      expect(features.every((v) => v is num && v.isFinite), isTrue);
      if (item.containsKey('album')) expect(item['album'], isA<String>());
    }

    final file = await writePortableRecommendations(
      document,
      '${temp.path}/nested/portable_recommendations.json',
    );
    expect(file.existsSync(), isTrue);
    expect(file.lengthSync(), encoded.length);
    expect(jsonDecode(file.readAsStringSync()), decoded);

    expect(
      defaultPortableExportPath(home: '/home/tester'),
      '/home/tester/Download/blissid-recommendations.json',
    );
    expect(
      defaultPortableExportPath(home: '', libraryRoot: '/music/lib'),
      '/music/lib/Download/blissid-recommendations.json',
    );
    expect(decodeFeatureVector('[1.0, 2.0]'), isNull);
    expect(decodeFeatureVector('[NaN]'), isNull);
  });

  test('materializes SAF tracks for analysis and removes temporary copies',
      () async {
    final repository = SettingsRepository(db);
    await repository.save(
      const CompanionSettings(libraryRoot: 'content://tree/music'),
    );
    await _insertTrack(
      db,
      id: 'saf1',
      videoId: 'vsaf1',
      title: 'Saf Song',
      filePath: 'Album/01 - Song.opus',
    );
    final rust = FakeRustCore(analyzeFeatures: _featureA);
    final materialized = <File>[];
    final service = TrackFeatureService(
      db: db,
      rust: rust,
      settingsRepository: repository,
      materializeFile: (path, extension) async {
        expect(path, 'Album/01 - Song.opus');
        expect(extension, '.opus');
        final file = File(
          '${Directory.systemTemp.path}/blissid-test-${materialized.length}$extension',
        )..writeAsBytesSync([1, 2, 3]);
        materialized.add(file);
        return file;
      },
    );

    expect(await service.analyzeTrack('saf1'), isTrue);
    expect(materialized, hasLength(1));
    expect(materialized.single.existsSync(), isFalse);
    expect(rust.analyzedIsOpus, [true]);
    expect((await service.featureFor('saf1'))!.engineVersion,
        blissEngineVersion);

    final report = await service.analyzeLibrary(force: true);
    expect(report.analyzed, 1);
    expect(materialized, hasLength(2));
    expect(materialized.last.existsSync(), isFalse);
  });
}
