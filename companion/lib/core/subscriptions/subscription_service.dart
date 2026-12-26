// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../db/app_database.dart';
import '../settings/companion_settings.dart';
import '../util/app_log.dart';
import '../youtube/download_orchestrator.dart';
import '../youtube/entry_state.dart';
import '../youtube/import_service.dart';
import '../youtube/playlist_models.dart';
import 'subscription_source.dart';

const int defaultSubscriptionSourceLimit = 30;
const int defaultSubscriptionMaxNew = 30;

enum SubscriptionEventType {
  subscriptionStarted,
  fetched,
  skipped,
  queued,
  progress,
  itemDone,
  itemFailed,
  subscriptionError,
  subscriptionFinished,
}

class SubscriptionCheckEvent {
  const SubscriptionCheckEvent({
    required this.type,
    required this.subscriptionId,
    this.itemKey,
    this.entryId,
    this.title,
    this.message,
    this.fraction,
  });

  final SubscriptionEventType type;
  final String subscriptionId;
  final String? itemKey;
  final String? entryId;
  final String? title;
  final String? message;
  final double? fraction;
}

class SubscriptionCheckReport {
  const SubscriptionCheckReport({
    required this.subscriptionId,
    required this.displayName,
    required this.source,
    required this.ref,
    required this.fetched,
    required this.known,
    required this.skipped,
    required this.enqueued,
    required this.done,
    required this.failed,
    this.newTracks = const [],
    this.error,
    this.playlistId,
    this.dryRun = false,
    this.disabled = false,
  });

  final String subscriptionId;
  final String displayName;
  final String source;
  final String ref;
  final int fetched;
  final int known;
  final int skipped;
  final int enqueued;
  final int done;
  final int failed;

  /// Tracks that were (or, in dry-run mode, would be) queued as new entries.
  final List<SourceTrack> newTracks;
  final String? error;
  final String? playlistId;
  final bool dryRun;
  final bool disabled;

  bool get ok => error == null;
  bool get hasFailures => failed > 0;
}

/// Tracks followed channels/artists and feeds their new items into the same
/// [ImportService] pipeline as a manual playlist import. Widget-free so the
/// GUI and the headless watch CLI share exactly this code path.
class SubscriptionService {
  SubscriptionService({
    required this.db,
    required Map<String, SubscriptionSource> sources,
    this.importService,
    this.settingsRepository,
    this.log,
    DateTime Function()? clock,
    String Function()? idGenerator,
  }) : sources = Map.unmodifiable(sources),
       _now = clock ?? DateTime.now,
       _newId = idGenerator ?? (() => const Uuid().v4());

  final AppDatabase db;
  final ImportService? importService;
  final SettingsRepository? settingsRepository;
  final Map<String, SubscriptionSource> sources;
  final AppLog? log;
  final DateTime Function() _now;
  final String Function() _newId;

  // --- CRUD -----------------------------------------------------------------

  /// Recognises [input] through the registered sources, or returns null.
  ({SubscriptionSource source, ResolvedSubscriptionRef ref})? findSource(
    String input,
  ) {
    for (final source in sources.values) {
      final ref = source.resolveRef(input);
      if (ref != null) return (source: source, ref: ref);
    }
    return null;
  }

  Future<Subscription> add(
    String input, {
    String? name,
    int sourceLimit = defaultSubscriptionSourceLimit,
    int minDurationSec = 0,
    bool enabled = true,
  }) async {
    final match = findSource(input);
    if (match == null) {
      throw const FormatException(
        'Unsupported subscription URL. Use a YouTube channel URL like '
        'https://www.youtube.com/@handle or '
        'https://www.youtube.com/channel/UC…',
      );
    }
    final existing = await (db.select(db.subscriptions)..where(
          (t) =>
              t.source.equals(match.source.kind) & t.ref.equals(match.ref.ref),
        ))
        .getSingleOrNull();
    if (existing != null) {
      throw StateError(
        'Already subscribed: ${existing.id} (${existing.displayName})',
      );
    }
    final displayName = (name != null && name.trim().isNotEmpty)
        ? name.trim()
        : match.ref.suggestedName;
    final id = _newId();
    await db
        .into(db.subscriptions)
        .insert(
          SubscriptionsCompanion.insert(
            id: id,
            source: match.source.kind,
            ref: match.ref.ref,
            displayName: Value(displayName),
            enabled: Value(enabled),
            sourceLimit: Value(sourceLimit < 1 ? 1 : sourceLimit),
            minDurationSec: Value(minDurationSec < 0 ? 0 : minDurationSec),
            createdAt: _now(),
          ),
        );
    final row = await _subscription(id);
    return row!;
  }

  Future<List<Subscription>> list() =>
      (db.select(db.subscriptions)
            ..orderBy([(t) => OrderingTerm(expression: t.createdAt)]))
          .get();

  Stream<List<Subscription>> watchSubscriptions() =>
      (db.select(db.subscriptions)
            ..orderBy([(t) => OrderingTerm(expression: t.createdAt)]))
          .watch();

  Future<Subscription?> _subscription(String id) => (db.select(
    db.subscriptions,
  )..where((t) => t.id.equals(id))).getSingleOrNull();

  /// Exact id first, then a unique id prefix (handy on the CLI).
  Future<Subscription?> findByIdOrPrefix(String idOrPrefix) async {
    final exact = await _subscription(idOrPrefix);
    if (exact != null) return exact;
    if (idOrPrefix.isEmpty) return null;
    final matches = (await list())
        .where((row) => row.id.startsWith(idOrPrefix))
        .toList();
    if (matches.length > 1) {
      throw StateError('Ambiguous subscription id prefix "$idOrPrefix"');
    }
    return matches.isEmpty ? null : matches.first;
  }

  Future<bool> remove(String id) async {
    final deleted = await (db.delete(
      db.subscriptions,
    )..where((t) => t.id.equals(id))).go();
    return deleted > 0;
  }

  Future<Subscription?> toggle(String id, {bool? enabled}) async {
    final row = await _subscription(id);
    if (row == null) return null;
    final next = enabled ?? !row.enabled;
    await (db.update(db.subscriptions)..where((t) => t.id.equals(id))).write(
      SubscriptionsCompanion(enabled: Value(next)),
    );
    return _subscription(id);
  }

  Future<List<SubscriptionItem>> items(String subscriptionId) =>
      (db.select(db.subscriptionItems)
            ..where((t) => t.subscriptionId.equals(subscriptionId))
            ..orderBy([(t) => OrderingTerm(expression: t.firstSeenAt)]))
          .get();

  Stream<List<SubscriptionItem>> watchItems(String subscriptionId) =>
      (db.select(db.subscriptionItems)
            ..where((t) => t.subscriptionId.equals(subscriptionId))
            ..orderBy([(t) => OrderingTerm(expression: t.firstSeenAt)]))
          .watch();

  Future<Map<String, int>> itemStateCounts(String subscriptionId) async {
    final counts = <String, int>{};
    for (final row in await items(subscriptionId)) {
      counts[row.state] = (counts[row.state] ?? 0) + 1;
    }
    return counts;
  }

  // --- checking -------------------------------------------------------------

  /// Checks every subscription (or just [subscriptionId]). A source error is
  /// reported on that subscription's report and never aborts the rest.
  Future<List<SubscriptionCheckReport>> checkAll({
    String? subscriptionId,
    int? maxNew,
    bool dryRun = false,
    void Function(SubscriptionCheckEvent)? onEvent,
  }) async {
    final rows = <Subscription>[];
    if (subscriptionId == null) {
      rows.addAll(await list());
    } else {
      final row = await _subscription(subscriptionId);
      if (row != null) rows.add(row);
    }
    final reports = <SubscriptionCheckReport>[];
    for (final subscription in rows) {
      try {
        reports.add(
          await check(
            subscription,
            maxNew: maxNew,
            dryRun: dryRun,
            onEvent: onEvent,
          ),
        );
      } on Object catch (error) {
        final message = error.toString();
        await log?.write(
          'Subscription ${subscription.id} crashed: $error',
        );
        onEvent?.call(
          SubscriptionCheckEvent(
            type: SubscriptionEventType.subscriptionError,
            subscriptionId: subscription.id,
            message: message,
          ),
        );
        reports.add(
          SubscriptionCheckReport(
            subscriptionId: subscription.id,
            displayName: subscription.displayName,
            source: subscription.source,
            ref: subscription.ref,
            fetched: 0,
            known: 0,
            skipped: 0,
            enqueued: 0,
            done: 0,
            failed: 0,
            error: message,
            dryRun: dryRun,
          ),
        );
      }
    }
    return reports;
  }

  static String? _skipReason(SourceTrack track, int minDurationSec) {
    if (!track.isAvailable) return 'unavailable:${track.availability}';
    final duration = track.durationSec;
    if (minDurationSec > 0 && duration != null && duration < minDurationSec) {
      return 'duration ${duration}s < ${minDurationSec}s';
    }
    return null;
  }

  String _effectiveDisplayName(
    Subscription subscription,
    SubscriptionSource source,
    String? channelName,
  ) {
    final channel = channelName?.trim();
    if (channel == null || channel.isEmpty) return subscription.displayName;
    final current = subscription.displayName.trim();
    final suggested = source.resolveRef(subscription.ref)?.suggestedName;
    if (current.isEmpty || current == suggested) return channel;
    return subscription.displayName;
  }

  Future<void> _touchSubscription(
    String id, {
    required String displayName,
    required DateTime checkedAt,
  }) async {
    await (db.update(db.subscriptions)..where((t) => t.id.equals(id))).write(
      SubscriptionsCompanion(
        displayName: Value(displayName),
        lastCheckedAt: Value(checkedAt),
      ),
    );
  }

  /// Fetches the source's recent tracks, filters already-known/filtered ones
  /// and queues the rest as new entries through [ImportService].
  Future<SubscriptionCheckReport> check(
    Subscription subscription, {
    int? maxNew,
    bool dryRun = false,
    void Function(SubscriptionCheckEvent)? onEvent,
  }) async {
    void emit(
      SubscriptionEventType type, {
      String? itemKey,
      String? entryId,
      String? title,
      String? message,
      double? fraction,
    }) {
      onEvent?.call(
        SubscriptionCheckEvent(
          type: type,
          subscriptionId: subscription.id,
          itemKey: itemKey,
          entryId: entryId,
          title: title,
          message: message,
          fraction: fraction,
        ),
      );
    }

    SubscriptionCheckReport bare({
      String? displayName,
      int fetched = 0,
      int known = 0,
      int skipped = 0,
      int enqueued = 0,
      int done = 0,
      int failed = 0,
      List<SourceTrack> newTracks = const [],
      String? error,
      String? playlistId,
      bool disabled = false,
    }) => SubscriptionCheckReport(
      subscriptionId: subscription.id,
      displayName: displayName ?? subscription.displayName,
      source: subscription.source,
      ref: subscription.ref,
      fetched: fetched,
      known: known,
      skipped: skipped,
      enqueued: enqueued,
      done: done,
      failed: failed,
      newTracks: newTracks,
      error: error,
      playlistId: playlistId,
      dryRun: dryRun,
      disabled: disabled,
    );

    if (!subscription.enabled) {
      return bare(disabled: true);
    }
    final source = sources[subscription.source];
    if (source == null) {
      final message = 'Unknown subscription source "${subscription.source}"';
      emit(SubscriptionEventType.subscriptionError, message: message);
      return bare(error: message);
    }

    final importer = importService;
    final repository = settingsRepository;
    if (importer == null || repository == null) {
      const message =
          'Subscription checks need the import pipeline (run this from the '
          'watch CLI check command or the GUI)';
      emit(SubscriptionEventType.subscriptionError, message: message);
      return bare(error: message);
    }
    emit(
      SubscriptionEventType.subscriptionStarted,
      title: subscription.displayName,
    );
    final settings = await repository.load();
    final now = _now();
    final SourceFetch fetch;
    try {
      fetch = await source.fetchTracks(
        ref: subscription.ref,
        limit: subscription.sourceLimit > 0
            ? subscription.sourceLimit
            : defaultSubscriptionSourceLimit,
        cookiesFile: settings.cookiesFile.isEmpty
            ? null
            : settings.cookiesFile,
        proxy: settings.proxy.isEmpty ? null : settings.proxy,
        fullDiscography: settings.useDirectoryLayout,
      );
    } on Object catch (error) {
      final message = error.toString();
      await log?.write(
        'Subscription ${subscription.id} source error: $message',
      );
      emit(SubscriptionEventType.subscriptionError, message: message);
      return bare(error: message);
    }
    final displayName = _effectiveDisplayName(
      subscription,
      source,
      fetch.channelName,
    );
    emit(
      SubscriptionEventType.fetched,
      message: '${fetch.tracks.length} tracks',
    );

    final knownRows = await items(subscription.id);
    // Failed items are deliberately not treated as known so transient errors
    // (network hiccups, bot checks, temporary 451) are retried on later checks.
    final knownKeys = {
      for (final row in knownRows)
        if (row.state != 'failed') row.itemKey,
    };
    final failedByKey = {
      for (final row in knownRows)
        if (row.state == 'failed') row.itemKey: row,
    };
    final seenInFetch = <String>{};
    var known = 0;
    var skipped = 0;
    final candidates = <SourceTrack>[];
    final skippedTracks = <({SourceTrack track, String reason})>[];
    for (final track in fetch.tracks) {
      if (!seenInFetch.add(track.itemKey)) continue;
      if (knownKeys.contains(track.itemKey)) {
        known++;
        continue;
      }
      final reason = _skipReason(track, subscription.minDurationSec);
      if (reason != null) {
        skipped++;
        skippedTracks.add((track: track, reason: reason));
        continue;
      }
      candidates.add(track);
    }
    final limitNew = maxNew == null
        ? (settings.useDirectoryLayout
            ? candidates.length
            : defaultSubscriptionMaxNew)
        : (maxNew < 0 ? 0 : maxNew);
    final selected = candidates.take(limitNew).toList();

    if (dryRun) {
      for (final entry in skippedTracks) {
        emit(
          SubscriptionEventType.skipped,
          itemKey: entry.track.itemKey,
          title: entry.track.title,
          message: entry.reason,
        );
      }
      for (final track in selected) {
        emit(
          SubscriptionEventType.queued,
          itemKey: track.itemKey,
          title: track.title,
          message: 'dry-run',
        );
      }
      return bare(
        displayName: displayName,
        fetched: fetch.tracks.length,
        known: known,
        skipped: skipped,
        newTracks: selected,
      );
    }

    for (final entry in skippedTracks) {
      final existingFailed = failedByKey[entry.track.itemKey];
      if (existingFailed != null) {
        await (db.update(db.subscriptionItems)
              ..where((t) => t.id.equals(existingFailed.id)))
            .write(
          SubscriptionItemsCompanion(
            state: const Value('skipped'),
            error: Value(entry.reason),
          ),
        );
      } else {
        await db
            .into(db.subscriptionItems)
            .insert(
              SubscriptionItemsCompanion.insert(
                id: _newId(),
                subscriptionId: subscription.id,
                itemKey: entry.track.itemKey,
                title: entry.track.title,
                artist: Value(entry.track.artist),
                durationSec: Value(entry.track.durationSec),
                url: Value(entry.track.url),
                state: const Value('skipped'),
                error: Value(entry.reason),
                firstSeenAt: now,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      }
      emit(
        SubscriptionEventType.skipped,
        itemKey: entry.track.itemKey,
        title: entry.track.title,
        message: entry.reason,
      );
    }

    if (selected.isEmpty) {
      await _touchSubscription(
        subscription.id,
        displayName: displayName,
        checkedAt: now,
      );
      emit(
        SubscriptionEventType.subscriptionFinished,
        message:
            'fetched=${fetch.tracks.length} known=$known skipped=$skipped new=0',
      );
      return bare(
        displayName: displayName,
        fetched: fetch.tracks.length,
        known: known,
        skipped: skipped,
      );
    }

    // One persistent playlist per subscription keeps repeated checks from
    // creating a new playlist (and UI clutter) on every timer tick. The
    // synthetic URL is a stable key for ImportService.findExisting.
    final syntheticUrl = 'blissid-subscription://${subscription.id}';
    PlaylistPreview buildPreview(List<SourceTrack> tracks) => PlaylistPreview(
          id: 'sub-${subscription.id}',
          title: 'Subscriptions: $displayName',
          uploader: displayName,
          webpageUrl: syntheticUrl,
          entries: [
            for (final track in tracks)
              PlaylistEntryPreview(
                videoId: track.itemKey,
                title: track.title,
                uploader: track.artist,
                durationSec: track.durationSec,
                url: track.url,
                thumbnail: track.thumbnail,
                availability: track.availability,
              ),
          ],
          reportedCount: tracks.length,
        );
    ImportPlanOptions buildPlan(int count) => ImportPlanOptions(
          settings: settings,
          rangeStart: 1,
          rangeEnd: count,
          lyricsEnabled: settings.lyricsEnabled,
          treatAsAlbum: false,
          preserveTags: subscription.source == 'yandex',
        );

    final existingPlaylistId = await importer.findExisting(
      buildPreview(const []),
    );
    // Legacy subscriptions may still point at per-check playlists; reuse that
    // playlist when no persistent subscription playlist exists yet.
    String? legacyPlaylistId;
    for (final failed in failedByKey.values) {
      if (failed.playlistId != null) {
        legacyPlaylistId = failed.playlistId;
        break;
      }
    }
    String? playlistId = existingPlaylistId ?? legacyPlaylistId;

    // Failed items reuse their existing playlist entry (re-queued instead of
    // duplicated, since (playlist_id, video_id) is unique); genuinely new
    // items are appended to the subscription's playlist.
    final retryById = <String, SubscriptionItem>{};
    final newTracks = <SourceTrack>[];
    for (final track in selected) {
      final failed = failedByKey[track.itemKey];
      if (failed != null &&
          failed.entryId != null &&
          (playlistId == null || failed.playlistId == null || failed.playlistId == playlistId)) {
        retryById[failed.entryId!] = failed;
      } else {
        newTracks.add(track);
      }
    }
    if (playlistId != null && retryById.isNotEmpty) {
      playlistId = retryById.values.first.playlistId ?? playlistId;
    }

    if (newTracks.isNotEmpty) {
      final preview = buildPreview(newTracks);
      final plan = buildPlan(newTracks.length);
      if (playlistId != null) {
        await importer.appendEntries(
          playlistId: playlistId,
          preview: preview,
          plan: plan,
        );
      } else {
        playlistId = await importer.start(preview: preview, plan: plan);
      }
    }
    if (playlistId == null) {
      throw StateError(
        'Could not resolve a playlist for subscription ${subscription.id}',
      );
    }
    for (final retry in retryById.entries) {
      final entryId = retry.key;
      final failed = retry.value;
      await (db.update(db.playlistEntries)
            ..where((t) => t.id.equals(entryId)))
          .write(
        PlaylistEntriesCompanion(
          state: const Value('queued'),
          errorCode: const Value(null),
          errorMessage: const Value(null),
          updatedAt: Value(now),
        ),
      );
      await (db.update(db.subscriptionItems)
            ..where((t) => t.id.equals(failed.id)))
          .write(
        SubscriptionItemsCompanion(
          state: const Value('queued'),
          error: const Value(null),
          playlistId: Value(playlistId),
        ),
      );
    }
    final entryByKey = <String, PlaylistEntry>{
      for (final entry in await importer.entries(playlistId))
        entry.videoId: entry,
    };
    for (final track in selected) {
      final entry = entryByKey[track.itemKey];
      final existingFailed = failedByKey[track.itemKey];
      if (existingFailed == null) {
        await db
            .into(db.subscriptionItems)
            .insert(
              SubscriptionItemsCompanion.insert(
                id: _newId(),
                subscriptionId: subscription.id,
                itemKey: track.itemKey,
                title: track.title,
                artist: Value(track.artist),
                durationSec: Value(track.durationSec),
                url: Value(track.url),
                state: const Value('queued'),
                entryId: Value(entry?.id),
                playlistId: Value(playlistId),
                firstSeenAt: now,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      } else if (!retryById.containsKey(existingFailed.entryId)) {
        await (db.update(db.subscriptionItems)
              ..where((t) => t.id.equals(existingFailed.id)))
            .write(
          SubscriptionItemsCompanion(
            state: const Value('queued'),
            error: const Value(null),
            entryId: Value(entry?.id),
            playlistId: Value(playlistId),
          ),
        );
      }
      emit(
        SubscriptionEventType.queued,
        itemKey: track.itemKey,
        entryId: entry?.id,
        title: track.title,
      );
    }

    final entryFractions = <String, double>{
      for (final track in selected)
        if (entryByKey[track.itemKey] case final entry?) entry.id: 0.0,
    };
    var lastEmitted = -1.0;
    void emitProgress() {
      if (entryFractions.isEmpty) return;
      final total = entryFractions.values.fold<double>(0, (a, b) => a + b);
      final overall = (total / entryFractions.length).clamp(0.0, 1.0);
      if (overall <= lastEmitted + 0.005 && overall < 1.0) return;
      lastEmitted = overall;
      emit(
        SubscriptionEventType.progress,
        fraction: overall,
        message: displayName,
      );
    }

    final stateSub = importer.watchEntries(playlistId).listen((rows) {
      var changed = false;
      for (final row in rows) {
        if (!entryFractions.containsKey(row.id)) continue;
        final state = EntryState.fromWire(row.state);
        if (state.isTerminal && (entryFractions[row.id] ?? 0) < 1.0) {
          entryFractions[row.id] = 1.0;
          changed = true;
        }
      }
      if (changed) emitProgress();
    });
    final progressSub = importer.progress.listen((progress) {
      final current = entryFractions[progress.entryId];
      if (current == null) return;
      final fraction = progress.fraction.clamp(0.0, 1.0);
      if (fraction > current) {
        entryFractions[progress.entryId] = fraction;
        emitProgress();
      }
    });

    Object? runError;
    try {
      await importer.run(playlistId);
    } on Object catch (error) {
      runError = error;
      await log?.write(
        'Subscription ${subscription.id} run error: $error',
      );
    } finally {
      await stateSub.cancel();
      await progressSub.cancel();
    }

    final finalEntries = await importer.entries(playlistId);
    final finalById = {for (final entry in finalEntries) entry.id: entry};
    var done = 0;
    var failed = 0;
    for (final track in selected) {
      final initial = entryByKey[track.itemKey];
      final entry = initial == null ? null : finalById[initial.id];
      final ok = entry?.state == EntryState.done.wireName;
      final error = ok
          ? null
          : (entry?.errorMessage ??
                entry?.errorCode ??
                runError?.toString() ??
                entry?.state ??
                'missing entry');
      await (db.update(db.subscriptionItems)..where(
            (t) =>
                t.subscriptionId.equals(subscription.id) &
                t.itemKey.equals(track.itemKey),
          ))
          .write(
            SubscriptionItemsCompanion(
              state: Value(ok ? 'done' : 'failed'),
              error: Value(error),
              entryId: Value(entry?.id ?? initial?.id),
              playlistId: Value(playlistId),
            ),
          );
      if (ok) {
        done++;
        emit(
          SubscriptionEventType.itemDone,
          itemKey: track.itemKey,
          entryId: entry?.id,
          title: track.title,
        );
      } else {
        failed++;
        emit(
          SubscriptionEventType.itemFailed,
          itemKey: track.itemKey,
          entryId: entry?.id,
          title: track.title,
          message: error,
        );
      }
    }
    await _touchSubscription(
      subscription.id,
      displayName: displayName,
      checkedAt: now,
    );
    final summary =
        'fetched=${fetch.tracks.length} known=$known skipped=$skipped '
        'new=${selected.length} done=$done failed=$failed';
    await log?.write(
      'Subscription ${subscription.id} "$displayName": $summary',
    );
    emit(SubscriptionEventType.subscriptionFinished, message: summary);
    return bare(
      displayName: displayName,
      fetched: fetch.tracks.length,
      known: known,
      skipped: skipped,
      enqueued: selected.length,
      done: done,
      failed: failed,
      newTracks: selected,
      playlistId: playlistId,
    );
  }
}
