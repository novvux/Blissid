// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/db/app_database.dart';
import 'package:blissid_companion/core/library/library_writer.dart';
import 'package:blissid_companion/core/lyrics/lrclib_client.dart';
import 'package:blissid_companion/core/lyrics/lyrics_service.dart';
import 'package:blissid_companion/core/metadata/artwork_service.dart';
import 'package:blissid_companion/core/metadata/metadata_service.dart';
import 'package:blissid_companion/core/metadata/musicbrainz_client.dart';
import 'package:blissid_companion/core/settings/companion_settings.dart';
import 'package:blissid_companion/core/subscriptions/subscription_service.dart';
import 'package:blissid_companion/core/subscriptions/subscription_source.dart';
import 'package:blissid_companion/core/util/http_client.dart';
import 'package:blissid_companion/core/youtube/download_orchestrator.dart';
import 'package:blissid_companion/core/youtube/import_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fakes.dart';

class _FakeSource implements SubscriptionSource {
  _FakeSource({this.kind = 'fake'});

  @override
  final String kind;

  List<SourceTrack> tracks = [];
  int fetches = 0;
  Object? failWith;
  String? lastRef;
  int? lastLimit;

  @override
  ResolvedSubscriptionRef? resolveRef(String input) {
    final prefix = '$kind:';
    if (!input.startsWith(prefix)) return null;
    final name = input.substring(prefix.length);
    if (name.isEmpty) return null;
    return ResolvedSubscriptionRef(
      ref: '$kind://$name',
      suggestedName: name,
    );
  }

  bool? lastFullDiscography;

  @override
  Future<SourceFetch> fetchTracks({
    required String ref,
    required int limit,
    String? cookiesFile,
    String? proxy,
    bool fullDiscography = false,
  }) async {
    fetches++;
    lastRef = ref;
    lastLimit = limit;
    lastFullDiscography = fullDiscography;
    if (failWith != null) throw failWith!;
    return SourceFetch(
      tracks: fullDiscography ? tracks : tracks.take(limit).toList(),
      channelName: 'Channel $ref',
    );
  }
}

SourceTrack _track(
  String key, {
  int? durationSec = 200,
  String? title,
  String availability = 'available',
}) => SourceTrack(
  itemKey: key,
  title: title ?? 'Track $key',
  artist: 'Fixture Artist',
  durationSec: durationSec,
  url: 'https://www.youtube.com/watch?v=$key',
  availability: availability,
);

void main() {
  late AppDatabase db;
  late Directory support;
  late _FakeSource source;
  late FakeDownloadBackend backend;
  late DownloadOrchestrator orchestrator;
  late ImportService importer;
  late SubscriptionService service;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    support = Directory.systemTemp.createTempSync('blissid_subs');
    backend = FakeDownloadBackend(fixturePreview);
    source = _FakeSource();
    final repository = SettingsRepository(db);
    await repository.save(
      CompanionSettings(
        libraryRoot: '${support.path}/library',
        lyricsEnabled: false,
        concurrency: 1,
      ),
    );
    final httpClient = ResilientHttpClient(
      MockClient((request) async => http.Response('no', 404)),
      maxAttempts: 1,
    );
    orchestrator = DownloadOrchestrator(
      db: db,
      backend: backend,
      rust: FakeRustCore(),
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
      libraryWriter: LibraryWriter(fs: MemoryLibraryFileSystem()),
      settings: repository,
      log: SilentAppLog(support),
      supportDirectory: support,
    );
    importer = ImportService(
      backend: backend,
      orchestrator: orchestrator,
      db: db,
      settingsRepository: repository,
    );
    service = SubscriptionService(
      db: db,
      importService: importer,
      settingsRepository: repository,
      sources: {'fake': source},
      log: SilentAppLog(support),
    );
  });

  tearDown(() async {
    await orchestrator.dispose();
    await db.close();
    support.deleteSync(recursive: true);
  });

  test('queues new tracks through the import pipeline once', () async {
    source.tracks = [_track('t1'), _track('t2')];
    final sub = await service.add('fake:channel', name: 'Test Channel');
    final events = <SubscriptionCheckEvent>[];

    final report = await service.check(sub, onEvent: events.add);
    expect(report.error, isNull);
    expect(report.fetched, 2);
    expect(report.enqueued, 2);
    expect(report.done, 2);
    expect(report.failed, 0);
    expect(backend.downloads, 2);
    expect(
      events.where((e) => e.type == SubscriptionEventType.queued),
      hasLength(2),
    );
    expect(
      events.where((e) => e.type == SubscriptionEventType.itemDone),
      hasLength(2),
    );

    final items = await service.items(sub.id);
    expect(items, hasLength(2));
    expect(items.every((i) => i.state == 'done'), isTrue);
    expect(items.every((i) => i.entryId != null), isTrue);
    expect(items.every((i) => i.playlistId != null), isTrue);
    expect(await db.select(db.tracks).get(), hasLength(2));
    final playlists = await db.select(db.playlists).get();
    expect(playlists, hasLength(1));
    expect(
      playlists.single.title,
      startsWith('Subscriptions: Test Channel'),
    );

    // A second check sees the same videos: no duplicates, no new download.
    final again = await service.check(sub);
    expect(again.fetched, 2);
    expect(again.known, 2);
    expect(again.enqueued, 0);
    expect(again.done, 0);
    expect(backend.downloads, 2);
    expect(await service.items(sub.id), hasLength(2));
    expect(await db.select(db.playlists).get(), hasLength(1));
    final refreshed = await service.findByIdOrPrefix(sub.id);
    expect(refreshed!.lastCheckedAt, isNotNull);
  });

  test('maxNew limits each check and resumes with the next unseen items', () async {
    source.tracks = [for (var i = 1; i <= 5; i++) _track('v$i')];
    final sub = await service.add('fake:channel', name: 'Five Tracks');

    final first = await service.check(sub, maxNew: 3);
    expect(first.enqueued, 3);
    expect(first.done, 3);
    expect(backend.downloads, 3);

    final second = await service.check(sub, maxNew: 3);
    expect(second.known, 3);
    expect(second.enqueued, 2);
    expect(second.done, 2);
    expect(backend.downloads, 5);

    final third = await service.check(sub, maxNew: 3);
    expect(third.known, 5);
    expect(third.enqueued, 0);
    expect(backend.downloads, 5);
    final items = await service.items(sub.id);
    expect(items, hasLength(5));
    expect(items.every((i) => i.state == 'done'), isTrue);
    expect(await db.select(db.playlists).get(), hasLength(1));
    final entries = await db.select(db.playlistEntries).get();
    expect(entries, hasLength(5));
    expect(entries.map((e) => e.position), [1, 2, 3, 4, 5]);
  });

  test('retries failed items on the next check without duplicating rows',
      () async {
    source.tracks = [_track('t1'), _track('t2')];
    backend.failVideoIds.add('t1');
    final sub = await service.add('fake:channel', name: 'Retry');

    final first = await service.check(sub);
    expect(first.enqueued, 2);
    expect(first.done, 1);
    expect(first.failed, 1);
    final firstItems = await service.items(sub.id);
    expect(firstItems.singleWhere((i) => i.itemKey == 't1').state, 'failed');
    expect(firstItems.singleWhere((i) => i.itemKey == 't2').state, 'done');

    backend.failVideoIds.clear();
    final second = await service.check(sub);
    expect(second.known, 1);
    expect(second.enqueued, 1);
    expect(second.done, 1);
    expect(second.failed, 0);
    expect(backend.downloads, 3);
    final secondItems = await service.items(sub.id);
    expect(secondItems, hasLength(2));
    expect(secondItems.every((i) => i.state == 'done'), isTrue);
    expect(await db.select(db.playlists).get(), hasLength(1));
    expect(await db.select(db.tracks).get(), hasLength(2));
  });

  test('full discography mode ignores the small source limit and maxNew cap',
      () async {
    await SettingsRepository(db).save(
      (await SettingsRepository(db).load()).copyWith(
        useDirectoryLayout: true,
      ),
    );
    source.tracks = [for (var i = 1; i <= 35; i++) _track('v$i')];
    final sub = await service.add('fake:channel', sourceLimit: 2);

    final report = await service.check(sub);
    expect(source.lastFullDiscography, isTrue);
    expect(report.fetched, 35);
    expect(report.enqueued, 35);
    expect(report.done, 35);
    expect(await service.items(sub.id), hasLength(35));
  });

  test('disabled subscription is not fetched or queued', () async {
    source.tracks = [_track('t1')];
    final sub = await service.add('fake:channel', name: 'Paused');
    final paused = await service.toggle(sub.id, enabled: false);
    expect(paused!.enabled, isFalse);

    final report = await service.check(paused);
    expect(report.disabled, isTrue);
    expect(report.enqueued, 0);
    expect(source.fetches, 0);
    expect(backend.downloads, 0);
    expect(await service.items(sub.id), isEmpty);

    final resumed = await service.toggle(sub.id, enabled: true);
    final report2 = await service.check(resumed!);
    expect(report2.enqueued, 1);
    expect(report2.done, 1);
  });

  test('filters Shorts by duration and skips unavailable tracks', () async {
    source.tracks = [
      _track('short', durationSec: 30, title: 'A Short'),
      _track('long', durationSec: 240, title: 'Long Song'),
      _track('unknown', durationSec: null, title: 'Unknown Length'),
      _track('private', title: 'Private', availability: 'private'),
    ];
    final sub = await service.add(
      'fake:channel',
      name: 'Filtered',
      minDurationSec: 60,
    );
    final report = await service.check(sub);
    expect(report.fetched, 4);
    expect(report.skipped, 2);
    expect(report.enqueued, 2);
    expect(report.done, 2);
    expect(backend.downloads, 2);

    final items = await service.items(sub.id);
    final byKey = {for (final item in items) item.itemKey: item};
    expect(byKey['short']!.state, 'skipped');
    expect(byKey['short']!.error, contains('duration'));
    expect(byKey['short']!.entryId, isNull);
    expect(byKey['private']!.state, 'skipped');
    expect(byKey['private']!.error, contains('unavailable'));
    expect(byKey['long']!.state, 'done');
    expect(byKey['unknown']!.state, 'done');

    // Skipped items are remembered and not re-evaluated next time.
    final again = await service.check(sub);
    expect(again.known, 4);
    expect(again.skipped, 0);
    expect(again.enqueued, 0);
    expect(await service.items(sub.id), hasLength(4));
  });

  test('a broken source does not stop other subscriptions', () async {
    final broken = _FakeSource(kind: 'broken')..failWith = StateError('boom');
    final multi = SubscriptionService(
      db: db,
      importService: importer,
      settingsRepository: SettingsRepository(db),
      sources: {'broken': broken, 'fake': source},
      log: SilentAppLog(support),
    );
    final bad = await multi.add('broken:one', name: 'Broken One');
    source.tracks = [_track('good1')];
    final good = await multi.add('fake:two', name: 'Good Two');
    final events = <SubscriptionCheckEvent>[];

    final reports = await multi.checkAll(onEvent: events.add);
    expect(reports, hasLength(2));
    final badReport = reports.firstWhere((r) => r.subscriptionId == bad.id);
    final goodReport = reports.firstWhere((r) => r.subscriptionId == good.id);
    expect(badReport.error, contains('boom'));
    expect(badReport.enqueued, 0);
    expect(goodReport.error, isNull);
    expect(goodReport.enqueued, 1);
    expect(goodReport.done, 1);
    expect(
      events.any(
        (e) =>
            e.subscriptionId == bad.id &&
            e.type == SubscriptionEventType.subscriptionError,
      ),
      isTrue,
    );
    expect((await multi.findByIdOrPrefix(bad.id))!.lastCheckedAt, isNull);
    expect((await multi.findByIdOrPrefix(good.id))!.lastCheckedAt, isNotNull);
  });

  test('dry-run reports new tracks without touching the database', () async {
    source.tracks = [_track('t1'), _track('t2'), _track('t3')];
    final sub = await service.add('fake:channel', name: 'Dry');
    final events = <SubscriptionCheckEvent>[];
    final report = await service.check(
      sub,
      maxNew: 2,
      dryRun: true,
      onEvent: events.add,
    );
    expect(report.dryRun, isTrue);
    expect(report.newTracks.map((t) => t.itemKey), ['t1', 't2']);
    expect(report.enqueued, 0);
    expect(report.done, 0);
    expect(backend.downloads, 0);
    expect(await service.items(sub.id), isEmpty);
    expect(await db.select(db.playlists).get(), isEmpty);
    expect((await service.findByIdOrPrefix(sub.id))!.lastCheckedAt, isNull);
    expect(
      events.where(
        (e) => e.type == SubscriptionEventType.queued && e.message == 'dry-run',
      ),
      hasLength(2),
    );

    final real = await service.check(sub, maxNew: 2);
    expect(real.enqueued, 2);
    expect(real.done, 2);
    expect(await service.items(sub.id), hasLength(2));
  });

  test('add rejects unknown URLs and duplicate refs; remove cascades', () async {
    await expectLater(
      service.add('https://example.com/@nope'),
      throwsA(isA<FormatException>()),
    );
    final sub = await service.add('fake:channel');
    await expectLater(
      service.add('fake:channel'),
      throwsA(isA<StateError>()),
    );
    source.tracks = [_track('t1')];
    await service.check(sub);
    expect(await service.items(sub.id), hasLength(1));
    expect(await service.remove(sub.id), isTrue);
    expect(await service.items(sub.id), isEmpty);
    expect(await service.list(), isEmpty);
  });
}
