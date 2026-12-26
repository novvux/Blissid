// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../src/rust/api.dart' as ffi;
import '../db/app_database.dart';
import '../library/library_writer.dart';
import '../library/track_metadata.dart';
import '../lyrics/lrc_writer.dart';
import '../lyrics/lyrics_matcher.dart';
import '../lyrics/lyrics_service.dart';
import '../metadata/metadata_service.dart';
import '../rust/rust_core.dart';
import '../vectors/track_feature_service.dart';
import '../settings/companion_settings.dart';
import '../util/app_log.dart';
import 'download_backend.dart';
import 'download_control.dart';
import 'entry_state.dart';
import 'playlist_models.dart';

class EntryProgress {
  const EntryProgress({
    required this.entryId,
    required this.fraction,
    this.title,
    this.speedBytesPerSec,
    this.etaSeconds,
  });

  final String entryId;
  final double fraction;
  final String? title;
  final double? speedBytesPerSec;
  final int? etaSeconds;
}

class ImportPlanOptions {
  const ImportPlanOptions({
    required this.settings,
    this.rangeStart,
    this.rangeEnd,
    this.lyricsEnabled,
    this.treatAsAlbum = false,
    this.preserveTags = false,
  });

  final CompanionSettings settings;
  final int? rangeStart;
  final int? rangeEnd;
  final bool? lyricsEnabled;
  final bool treatAsAlbum;

  /// When true (Yandex Music downloads) the source tool already wrote tags,
  /// cover art and lyrics; skip MusicBrainz/LRCLIB and re-tagging.
  final bool preserveTags;
}

/// Owns the per-entry pipeline: state transitions in transactions, bounded
/// concurrency, progress, cancellation and resumption. A failure is recorded
/// on the entry and never aborts the playlist.
class DownloadOrchestrator {
  DownloadOrchestrator({
    required this.db,
    required this.backend,
    required this.rust,
    required this.metadata,
    required this.lyrics,
    required this.libraryWriter,
    required this.settings,
    required this.log,
    required this.supportDirectory,
    this.lrc = const LrcWriter(),
    this.featureService,
  });

  final AppDatabase db;
  final DownloadBackend backend;
  final RustCore rust;
  final MetadataService metadata;
  final LyricsService lyrics;
  final LibraryWriter libraryWriter;
  final SettingsRepository settings;
  final AppLog log;
  final Directory supportDirectory;
  final LrcWriter lrc;

  /// Optional bliss analysis run after a track is published; failures are
  /// logged and never fail the import entry.
  final TrackFeatureService? featureService;
  final _uuid = const Uuid();

  final _progressController = StreamController<EntryProgress>.broadcast();
  final Set<String> _processing = {};
  final Map<String, bool> _cancelFlags = {};
  final Map<String, String> _cancelReasons = {};
  final Map<String, Future<void>> _runs = {};

  Stream<EntryProgress> get progress => _progressController.stream;

  String _workDir(String entryId) =>
      p.join(supportDirectory.path, 'quarantine', entryId);

  Future<void> dispose() => _progressController.close();

  // --- playlist creation ---------------------------------------------------

  Future<String> createPlaylist({
    required PlaylistPreview preview,
    required ImportPlanOptions plan,
  }) async {
    final playlistId = _uuid.v4();
    final options = jsonEncode({
      'audioFormat': plan.settings.audioFormat,
      'audioQuality': plan.settings.audioQuality,
      'lyricsEnabled': plan.lyricsEnabled ?? plan.settings.lyricsEnabled,
      'treatAsAlbum': plan.treatAsAlbum,
      'preserveTags': plan.preserveTags,
      'keepInfoJson': plan.settings.keepInfoJson,
      'proxy': plan.settings.proxy,
      'cookiesFile': plan.settings.cookiesFile,
      'cookiesFromBrowser': plan.settings.cookiesFromBrowser,
    });
    final now = DateTime.now();
    await db.transaction(() async {
      await db.into(db.playlists).insert(
        PlaylistsCompanion.insert(
          id: playlistId,
          url: preview.webpageUrl ?? '',
          title: preview.title,
          channel: Value(preview.uploader),
          thumbnailUrl: Value(preview.thumbnail),
          resolvedAt: now,
          optionsJson: Value(options),
        ),
      );
      await _insertEntries(playlistId, preview, plan, now, startPosition: 1);
    });
    await log.write('Created playlist "$playlistId" with ${preview.entries.length} entries');
    return playlistId;
  }

  /// Appends new entries to an existing playlist (used by subscription checks
  /// so repeated checks accumulate items in one playlist instead of creating a
  /// new playlist on every run).
  Future<void> appendEntries({
    required String playlistId,
    required PlaylistPreview preview,
    required ImportPlanOptions plan,
  }) async {
    final playlist = await _playlist(playlistId);
    if (playlist == null) {
      throw StateError('Playlist $playlistId does not exist');
    }
    final maxExpr = db.playlistEntries.position.max();
    final maxQuery = db.selectOnly(db.playlistEntries)..addColumns([maxExpr]);
    final maxPosition = await maxQuery.getSingle();
    final nextPosition = maxPosition.read(maxExpr) ?? 0;
    final now = DateTime.now();
    await db.transaction(() async {
      await _insertEntries(
        playlistId,
        preview,
        plan,
        now,
        startPosition: nextPosition + 1,
      );
    });
    await log.write('Appended ${preview.entries.length} entries to playlist "$playlistId"');
  }

  Future<void> _insertEntries(
    String playlistId,
    PlaylistPreview preview,
    ImportPlanOptions plan,
    DateTime now, {
    required int startPosition,
  }) async {
    final rangeStart = plan.rangeStart ?? 1;
    final rangeEnd = plan.rangeEnd;
    for (var index = 0; index < preview.entries.length; index++) {
      final relativePosition = index + 1;
      if (relativePosition < rangeStart) continue;
      if (rangeEnd != null && relativePosition > rangeEnd) continue;
      final position = startPosition + index;
      final entry = preview.entries[index];
      final failure = _availabilityState(entry.availability);
      await db.into(db.playlistEntries).insert(
        PlaylistEntriesCompanion.insert(
          id: _uuid.v4(),
          playlistId: playlistId,
          videoId: entry.videoId,
          position: position,
          rawTitle: entry.title,
          rawUploader: Value(entry.uploader),
          durationSec: Value(entry.durationSec),
          state: Value(
            (failure ?? EntryState.queued).wireName,
          ),
          errorCode: Value(failure?.wireName),
          errorMessage: Value(
            failure == null
                ? null
                : 'Not available on YouTube (${entry.availability})',
          ),
          updatedAt: now,
        ),
        mode: InsertMode.insertOrIgnore,
      );
    }
  }

  static EntryState? _availabilityState(String availability) {
    return switch (availability) {
      'available' => null,
      'private' || 'members_only' => EntryState.private,
      'live' => EntryState.live,
      'age_restricted' => EntryState.ageRestricted,
      'geo_blocked' => EntryState.geoBlocked,
      _ => EntryState.unavailable,
    };
  }

  // --- running -------------------------------------------------------------

  Future<void> run(String playlistId) {
    final existing = _runs[playlistId];
    if (existing != null) return existing;
    final future = _run(playlistId);
    _runs[playlistId] = future;
    return future.whenComplete(() => _runs.remove(playlistId));
  }

  Future<void> _run(String playlistId) async {
    final playlist = await _playlist(playlistId);
    if (playlist == null) return;
    final options = _Options.parse(playlist.optionsJson);
    final settings = await this.settings.load();
    final concurrency = settings.concurrency.clamp(1, 3);
    final pending = await (db.select(db.playlistEntries)
          ..where(
            (t) =>
                t.playlistId.equals(playlistId) &
                t.state.equals(EntryState.queued.wireName),
          )
          ..orderBy([(t) => OrderingTerm(expression: t.position)]))
        .get()
        .then((rows) => rows.map((row) => row.id).toList());
    var index = 0;
    Future<void> worker() async {
      while (index < pending.length) {
        // Pause stops taking new entries; Resume starts a fresh run.
        final row = await _playlist(playlistId);
        if (row == null || row.paused) break;
        final current = pending[index++];
        // A cancel-all may have changed the row after the list was taken.
        final entry = await _entry(current);
        if (entry == null || entry.state != EntryState.queued.wireName) {
          continue;
        }
        await _process(current, playlist, options);
      }
    }

    await Future.wait([
      for (var i = 0; i < concurrency; i++) worker(),
    ]);
    await _writeM3u(playlistId);
  }

  Future<void> _setPaused(String playlistId, bool paused) async {
    await (db.update(db.playlists)
          ..where((t) => t.id.equals(playlistId)))
        .write(PlaylistsCompanion(paused: Value(paused)));
  }

  /// Stops taking new entries and cancels the ones currently downloading.
  /// Interrupted downloads stay queued, so Resume continues where it left off.
  Future<void> pausePlaylist(String playlistId) async {
    await _setPaused(playlistId, true);
    final active = await (db.select(db.playlistEntries)..where(
          (t) =>
              t.playlistId.equals(playlistId) &
              t.state.equals(EntryState.downloading.wireName),
        ))
        .get();
    for (final row in active) {
      _cancelReasons[row.id] = 'pause';
      await cancelEntry(row.id);
    }
  }

  Future<void> resumePlaylist(String playlistId) async {
    await _setPaused(playlistId, false);
    final running = _runs[playlistId];
    if (running != null) {
      try {
        await running;
      } on Object {
        // A failed entry is recorded; the run itself is done.
      }
      _runs.remove(playlistId);
    }
    await run(playlistId);
  }

  Future<void> retryEntry(String entryId) async {
    final entry = await _entry(entryId);
    if (entry == null || entry.state == EntryState.done.wireName) return;
    await _transition(
      entryId,
      EntryState.queued,
      errorCode: null,
      errorMessage: null,
      progress: 0,
    );
    final playlist = await _playlist(entry.playlistId);
    if (playlist == null) return;
    await _process(entryId, playlist, _Options.parse(playlist.optionsJson));
  }

  Future<void> retryFailed(String playlistId) async {
    final rows = await (db.select(db.playlistEntries)..where(
          (t) => t.playlistId.equals(playlistId) & t.state.isNotIn([
            EntryState.done.wireName,
            EntryState.queued.wireName,
            EntryState.downloading.wireName,
          ]),
        ))
        .get();
    for (final row in rows) {
      final state = EntryState.fromWire(row.state);
      if (!state.isFailure) continue;
      await _transition(
        row.id,
        EntryState.queued,
        errorCode: null,
        errorMessage: null,
        progress: 0,
      );
    }
    await run(playlistId);
  }

  Future<void> cancelEntry(String entryId) async {
    _cancelFlags[entryId] = true;
    await backend.cancel(_workDir(entryId));
  }

  Future<void> cancelPlaylist(String playlistId) async {
    await _setPaused(playlistId, false);
    final rows = await (db.select(db.playlistEntries)..where(
          (t) =>
              t.playlistId.equals(playlistId) &
              t.state.isIn([
                EntryState.queued.wireName,
                EntryState.downloading.wireName,
              ]),
        ))
        .get();
    for (final row in rows) {
      if (row.state == EntryState.downloading.wireName) {
        _cancelReasons[row.id] = 'cancel';
        await cancelEntry(row.id);
      }
    }
    await db.transaction(() async {
      for (final row in rows) {
        if (row.state == EntryState.downloading.wireName) {
          // The running download marks itself cancelled when it stops.
          continue;
        }
        await (db.update(db.playlistEntries)
              ..where((t) => t.id.equals(row.id)))
            .write(
              PlaylistEntriesCompanion(
                state: Value(EntryState.failed.wireName),
                errorCode: const Value('cancelled'),
                errorMessage: const Value('Cancelled by user'),
                progress: const Value(0),
                speedBytesPerSec: const Value(null),
                etaSeconds: const Value(null),
                updatedAt: Value(DateTime.now()),
              ),
            );
      }
    });
  }

  // --- one entry -----------------------------------------------------------

  Future<void> _process(
    String entryId,
    Playlist playlist,
    _Options options,
  ) async {
    if (!_processing.add(entryId)) return;
    try {
      var entry = await _entry(entryId);
      if (entry == null || entry.state == EntryState.done.wireName) return;
      var state = EntryState.fromWire(entry.state);
      if (state.isFailure) return; // retry must be explicit
      final workDir = _workDir(entryId);
      Directory(workDir).createSync(recursive: true);

      DownloadedEntry? downloaded;
      if (state.stage! < EntryState.downloading.stage!) {
        await _transition(entryId, EntryState.downloading, progress: 0);
        try {
          downloaded = await _downloadWithProgress(entry, options, workDir);
          if (_cancelFlags[entryId] == true) {
            throw const DownloadCancelled();
          }
          await _transition(
            entryId,
            EntryState.downloaded,
            progress: 1,
            errorCode: null,
            errorMessage: null,
          );
        } on Object catch (error) {
          final cancelled = _cancelFlags.remove(entryId) == true;
          final reason = _cancelReasons.remove(entryId) ??
              (cancelled ? 'cancel' : null);
          if (reason != null) {
            await _cleanWorkDir(workDir);
            await (db.update(db.playlistEntries)
                  ..where((t) => t.id.equals(entryId)))
                .write(
                  PlaylistEntriesCompanion(
                    state: Value(
                      reason == 'pause'
                          ? EntryState.queued.wireName
                          : EntryState.failed.wireName,
                    ),
                    errorCode: Value(
                      reason == 'pause' ? 'paused' : 'cancelled',
                    ),
                    errorMessage: Value(
                      reason == 'pause' ? 'Paused' : 'Cancelled by user',
                    ),
                    progress: const Value(0),
                    speedBytesPerSec: const Value(null),
                    etaSeconds: const Value(null),
                    updatedAt: Value(DateTime.now()),
                  ),
                );
          } else {
            final code = _errorCode(error);
            await _transition(
              entryId,
              _stateForCode(code),
              errorCode: code,
              errorMessage: error.toString(),
              progress: 0,
            );
          }
          return;
        }
      }

      entry = await _entry(entryId);
      if (entry == null) return;
      state = EntryState.fromWire(entry.state);

      final audioPath = await _findAudioFile(workDir);
      if (audioPath == null) {
        await _transition(
          entryId,
          EntryState.failed,
          errorCode: 'missing_file',
          errorMessage: 'Downloaded audio file is missing; retry the entry',
        );
        return;
      }

      // Probe and compare against YouTube's duration.
      if (state.stage! < EntryState.probed.stage!) {
        try {
          final probe = await rust.probeMedia(audioPath);
          final expected = entry.durationSec == null
              ? null
              : entry.durationSec! * 1000;
          final mismatch =
              expected != null &&
              expected > 0 &&
              probe.durationMs > 0 &&
              (probe.durationMs - expected).abs() > 5000;
          await _transition(
            entryId,
            EntryState.probed,
            needsReview: mismatch,
            errorCode: mismatch ? 'duration_mismatch' : null,
            errorMessage: mismatch
                ? 'Probed duration differs from YouTube by more than 5 seconds'
                : null,
          );
        } on Object catch (error) {
          // Android has no ffprobe on PATH. When YouTube already told us the
          // duration, keep the file and flag it instead of rejecting it.
          if (entry.durationSec != null && entry.durationSec! > 0) {
            await _transition(
              entryId,
              EntryState.probed,
              needsReview: true,
              errorCode: 'probe_unavailable',
              errorMessage:
                  'Could not probe the file on this platform; using YouTube duration',
            );
          } else {
            await _transition(
              entryId,
              EntryState.noAudio,
              errorCode: 'no_audio',
              errorMessage: error.toString(),
            );
            return;
          }
        }
      }

      entry = await _entry(entryId);
      if (entry == null) return;
      state = EntryState.fromWire(entry.state);

      // Metadata.
      RawTrackInfo? raw;
      EnrichmentResult? enrichment;
      final localThumbnail =
          downloaded?.thumbnailPath ?? await _findLocalThumbnail(workDir, entry.videoId);
      if (state.stage! < EntryState.tagged.stage!) {
        try {
          final infoJson = await _readInfoJson(workDir);
          raw = RawTrackInfo.fromInfoJson(
            infoJson,
            videoId: entry.videoId,
            fallbackTitle: entry.rawTitle,
            fallbackDurationMs: entry.durationSec == null
                ? null
                : entry.durationSec! * 1000,
            position: entry.position - 1,
          );
          final existing = entry.trackId == null
              ? null
              : await _track(entry.trackId!);
          if (options.preserveTags) {
            enrichment = await _preserveEnrichment(entry, workDir, audioPath);
          } else {
            enrichment = await metadata.enrich(
              info: raw,
              workDir: workDir,
              treatAsAlbum: options.treatAsAlbum,
              localThumbnailPath: localThumbnail,
              playlistTitle: playlist.title,
              playlistUploader: playlist.channel,
              existing: existing == null ? null : _toMetadata(existing),
              manualFields: existing == null
                  ? const {}
                  : _manualFields(existing.metadataSourceJson),
            );
          }
          if (state.stage! < EntryState.metadataMatched.stage!) {
            await _transition(
              entryId,
              EntryState.metadataMatched,
              needsReview: enrichment.needsReview,
            );
          }
        } on Object catch (error) {
          await _transition(
            entryId,
            EntryState.failed,
            errorCode: 'metadata_failed',
            errorMessage: error.toString(),
          );
          return;
        }
      }

      entry = await _entry(entryId);
      if (entry == null) return;
      state = EntryState.fromWire(entry.state);

      // Lyrics are fetched before tagging so the plain text can be embedded.
      // Yandex tracks already carry binary-written lyrics/cover/tags.
      var lyricsMatch = const LyricsMatchHolder(null, null);
      if (options.preserveTags) {
        enrichment ??= await _preserveEnrichment(entry, workDir, audioPath);
      } else if (state.stage! < EntryState.done.stage!) {
        enrichment ??= await _reenrich(
          entry,
          playlist,
          options,
          workDir,
          localThumbnailPath: localThumbnail,
        );
        lyricsMatch = await _maybeFetchLyrics(enrichment.metadata, options);
      }
      final enriched = enrichment!;

      if (state.stage! < EntryState.tagged.stage!) {
        if (options.preserveTags) {
          // The source file is already fully tagged; do not rewrite it.
          await _transition(entryId, EntryState.tagged);
        } else {
          try {
            await rust.writeAudioTags(
              path: audioPath,
              tags: ffi.TagSetDto(
                title: enriched.metadata.title,
                artists: enriched.metadata.artists,
                album: enriched.metadata.album,
                albumArtists: [enriched.metadata.albumArtist],
                genres: enriched.metadata.genre == null
                    ? null
                    : [enriched.metadata.genre!],
                year: enriched.metadata.year,
                trackNumber: enriched.metadata.trackNo,
                discNumber: enriched.metadata.discNo,
                lyrics: lyricsMatch.match?.result.plainLyrics,
              ),
              coverPath: enriched.metadata.artworkPath,
            );
            await _transition(entryId, EntryState.tagged);
          } on Object catch (error) {
            await _transition(
              entryId,
              EntryState.tagFailed,
              errorCode: 'tag_failed',
              errorMessage: error.toString(),
            );
            return;
          }
        }
      }

      entry = await _entry(entryId);
      if (entry == null) return;
      state = EntryState.fromWire(entry.state);

      if (lyricsMatch.match != null &&
          state.stage! < EntryState.lyricsMatched.stage!) {
        await _transition(entryId, EntryState.lyricsMatched);
      }

      // Publish into the library.
      entry = await _entry(entryId);
      if (entry == null) return;
      final extension = p.extension(audioPath).replaceFirst('.', '');
      final lrcText = lyricsMatch.match == null
          ? null
          : lrc.build(
              synced: lyricsMatch.match!.result.syncedLyrics,
              plain: lyricsMatch.match!.result.plainLyrics,
              title: enriched.metadata.title,
              artist: enriched.metadata.artistLine,
            );
      final infoText = options.keepInfoJson
          ? await _readInfoJsonText(workDir)
          : null;
      final published = await libraryWriter.publish(
        track: enriched.metadata,
        localAudioPath: audioPath,
        extension: extension,
        coverPath: enriched.metadata.artworkPath,
        lrcText: lrcText,
        infoJsonText: infoText,
      );

      final entryVideoId = entry.videoId;
      final entryVideoUrl = options.preserveTags
          ? 'https://music.yandex.ru/track/${entry.videoId}'
          : _videoUrl(entry);
      final now = DateTime.now();
      late final String trackId;
      await db.transaction(() async {
        // `tracks.video_id` is UNIQUE while insertOnConflictUpdate resolves
        // conflicts on the primary key (`id`) only. Re-importing a video (or
        // pulling it from a second subscription playlist) therefore used to
        // fail with SQLITE_CONSTRAINT_UNIQUE. Resolve the existing row first
        // and upsert on video_id so concurrent writes cannot break it either.
        final existingByVideo = await (db.select(db.tracks)
              ..where((t) => t.videoId.equals(entryVideoId)))
            .getSingleOrNull();
        final resolvedId = entry?.trackId ?? existingByVideo?.id ?? _uuid.v4();
        final companion = TracksCompanion.insert(
          id: resolvedId,
          videoId: entryVideoId,
          filePath: published.relativePath,
          title: enriched.metadata.title,
          artist: enriched.metadata.artistLine,
          album: enriched.metadata.album,
          albumArtist: enriched.metadata.albumArtist,
          trackNo: Value(enriched.metadata.trackNo),
          discNo: Value(enriched.metadata.discNo),
          year: Value(enriched.metadata.year),
          genre: Value(enriched.metadata.genre),
          isrc: Value(enriched.metadata.isrc),
          mbid: Value(enriched.metadata.mbid),
          artworkPath: Value(published.coverPath ?? enriched.metadata.artworkPath),
          durationMs: Value(enriched.metadata.durationMs),
          metadataSourceJson: Value(
            jsonEncode(enriched.metadata.metadataSource),
          ),
          lyricsState: Value(
            lyricsMatch.match == null
                ? 'none'
                : lyricsMatch.match!.synced
                ? 'synced'
                : 'plain',
          ),
          sourceUrl: Value(entryVideoUrl),
          createdAt: now,
          updatedAt: now,
        );
        final updateColumns =
            Map<String, Expression>.from(companion.toColumns(false))
              ..remove('id')
              ..remove('video_id');
        await db.into(db.tracks).insert(
          companion,
          onConflict: DoUpdate(
            (_) => _ColumnsInsertable(updateColumns),
            target: [db.tracks.videoId],
          ),
        );
        // Keep the row's authoritative id (important if another process won
        // the race and created the row with a different generated id).
        trackId = (await (db.select(db.tracks)
              ..where((t) => t.videoId.equals(entryVideoId)))
            .getSingle())
            .id;
        if (lyricsMatch.match != null) {
          await db.into(db.lyricsTable).insertOnConflictUpdate(
            LyricsTableCompanion.insert(
              trackId: trackId,
              source: 'lrclib',
              syncedText: Value(lyricsMatch.match!.result.syncedLyrics),
              plainText: Value(lyricsMatch.match!.result.plainLyrics),
              matchScore: Value(lyricsMatch.match!.score),
              sourceId: Value('${lyricsMatch.match!.result.id}'),
              fetchedAt: now,
            ),
          );
        }
        await (db.update(db.playlistEntries)
              ..where((t) => t.id.equals(entryId)))
            .write(
              PlaylistEntriesCompanion(
                state: Value(EntryState.done.wireName),
                trackId: Value(trackId),
                progress: const Value(1),
                errorCode: const Value(null),
                errorMessage: const Value(null),
                updatedAt: Value(now),
              ),
            );
      });
      if (featureService != null) {
        try {
          await featureService!.analyzeTrack(trackId);
        } on Object catch (error) {
          await log.write('Feature analysis for $trackId failed: $error');
        }
      }
      await log.write('Entry $entryId done -> ${published.relativePath}');
    } on Object catch (error, stack) {
      await log.write('Entry $entryId crashed: $error\n$stack');
      await _transition(
        entryId,
        EntryState.failed,
        errorCode: 'unexpected',
        errorMessage: error.toString(),
      );
    } finally {
      _processing.remove(entryId);
    }
  }

  static String? _firstNonEmptyText(List<String?> values) {
    for (final value in values) {
      if (value != null && value.trim().isNotEmpty) return value.trim();
    }
    return null;
  }

  /// Metadata for files whose tags/cover/lyrics were already written by the
  /// downloader (Yandex Music). Uses only the info JSON and audio file; skips
  /// MusicBrainz/LRCLIB and never re-tags the audio.
  Future<EnrichmentResult> _preserveEnrichment(
    PlaylistEntry entry,
    String workDir,
    String audioPath,
  ) async {
    final infoJson = await _readInfoJson(workDir);
    final raw = RawTrackInfo.fromInfoJson(
      infoJson,
      videoId: entry.videoId,
      fallbackTitle: entry.rawTitle,
      fallbackDurationMs: entry.durationSec == null
          ? null
          : entry.durationSec! * 1000,
      position: entry.position - 1,
    );
    String? artworkPath;
    try {
      final coverPath = p.join(workDir, 'cover.jpg');
      if (await rust.extractArtwork(audioPath, coverPath)) {
        artworkPath = coverPath;
      }
    } on Object {
      artworkPath = null;
    }
    final artistLine =
        _firstNonEmptyText([raw.artist, raw.uploader]) ?? 'Unknown Artist';
    final albumArtist =
        _firstNonEmptyText([raw.albumArtist, raw.uploader, raw.artist]) ??
        artistLine;
    final metadata = TrackMetadata(
      videoId: entry.videoId,
      title: raw.title,
      artists: [artistLine],
      album: raw.album ?? 'Unknown Album',
      albumArtist: albumArtist,
      // Playlist position is upload order, not an album track number.
      trackNo: raw.trackNo,
      discNo: 1,
      year: raw.year,
      genre: raw.genre,
      durationMs:
          raw.durationMs ??
          (entry.durationSec == null ? 0 : entry.durationSec! * 1000),
      artworkPath: artworkPath,
      sourceUrl: 'https://music.yandex.ru/track/${entry.videoId}',
      metadataSource: {
        'title': 'yandex',
        'artist': 'yandex',
        'album': 'yandex',
        'albumArtist': 'yandex',
        if (raw.year != null) 'year': 'yandex',
        if (raw.genre != null) 'genre': 'yandex',
      },
    );
    return EnrichmentResult(
      metadata: metadata,
      confidence: 1.0,
      needsReview: false,
    );
  }

  Future<EnrichmentResult> _reenrich(
    PlaylistEntry entry,
    Playlist playlist,
    _Options options,
    String workDir, {
    String? localThumbnailPath,
  }) async {
    final infoJson = await _readInfoJson(workDir);
    final raw = RawTrackInfo.fromInfoJson(
      infoJson,
      videoId: entry.videoId,
      fallbackTitle: entry.rawTitle,
      fallbackDurationMs: entry.durationSec == null
          ? null
          : entry.durationSec! * 1000,
      position: entry.position - 1,
    );
    final existing = entry.trackId == null ? null : await _track(entry.trackId!);
    return metadata.enrich(
      info: raw,
      workDir: workDir,
      treatAsAlbum: options.treatAsAlbum,
      localThumbnailPath: localThumbnailPath,
      playlistTitle: playlist.title,
      playlistUploader: playlist.channel,
      existing: existing == null ? null : _toMetadata(existing),
      manualFields: existing == null
          ? const {}
          : _manualFields(existing.metadataSourceJson),
    );
  }

  Future<LyricsMatchHolder> _maybeFetchLyrics(
    TrackMetadata metadata,
    _Options options,
  ) async {
    if (!options.lyricsEnabled) return const LyricsMatchHolder(null, null);
    final lookup = await lyrics.fetch(
      artist: metadata.artistLine,
      title: metadata.title,
      album: metadata.album == 'Unknown Album' ? null : metadata.album,
      durationSec: metadata.durationMs > 0
          ? (metadata.durationMs / 1000).round()
          : null,
    );
    return LyricsMatchHolder(lookup.match, lookup.error);
  }

  Future<DownloadedEntry> _downloadWithProgress(
    PlaylistEntry entry,
    _Options options,
    String workDir,
  ) async {
    var polling = true;
    var lastWritten = 0.0;
    void poll() {
      if (!polling) return;
      Timer(const Duration(milliseconds: 400), () async {
        if (!polling) return;
        try {
          if (_cancelFlags[entry.id] == true) {
            // The first cancel may land before yt-dlp has started, so keep
            // asking until the child is gone.
            await backend.cancel(workDir);
          }
          final snapshot = await DownloadControl.readProgress(workDir);
          if (snapshot != null &&
              (snapshot.fraction - lastWritten).abs() >= 0.01) {
            lastWritten = snapshot.fraction;
            await _setProgress(
              entry.id,
              snapshot.fraction,
              speed: snapshot.speed,
              eta: snapshot.etaSeconds,
            );
            if (!_progressController.isClosed) {
              _progressController.add(
                EntryProgress(
                  entryId: entry.id,
                  fraction: snapshot.fraction,
                  title: snapshot.title,
                  speedBytesPerSec: snapshot.speed,
                  etaSeconds: snapshot.etaSeconds,
                ),
              );
            }
          }
        } catch (error, stack) {
          await log.write('Progress poll error: $error\n$stack');
        } finally {
          poll();
        }
      });
    }

    poll();
    try {
      return await backend.download(
        PlaylistEntryPreview(
          videoId: entry.videoId,
          title: entry.rawTitle,
          uploader: entry.rawUploader,
          durationSec: entry.durationSec,
          url: options.preserveTags
              ? 'https://music.yandex.ru/track/${entry.videoId}'
              : _videoUrl(entry),
          availability: 'available',
        ),
        workDir: workDir,
        audioFormat: options.audioFormat,
        audioQuality: options.audioQuality,
        cookiesFile: options.cookiesFile,
        cookiesFromBrowser: options.cookiesFromBrowser,
        proxy: options.proxy,
      );
    } finally {
      polling = false;
    }
  }

  // --- helpers -------------------------------------------------------------

  static String _videoUrl(PlaylistEntry entry) =>
      'https://www.youtube.com/watch?v=${entry.videoId}';

  Future<Playlist?> _playlist(String id) => (db.select(
    db.playlists,
  )..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<PlaylistEntry?> _entry(String id) => (db.select(
    db.playlistEntries,
  )..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<Track?> _track(String id) =>
      (db.select(db.tracks)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> _setProgress(
    String entryId,
    double fraction, {
    double? speed,
    int? eta,
  }) async {
    await (db.update(db.playlistEntries)
          ..where((t) => t.id.equals(entryId)))
        .write(
          PlaylistEntriesCompanion(
            progress: Value(fraction.clamp(0, 1)),
            speedBytesPerSec: Value(speed),
            etaSeconds: Value(eta),
            updatedAt: Value(DateTime.now()),
          ),
        );
  }

  Future<void> _transition(
    String entryId,
    EntryState next, {
    String? errorCode,
    String? errorMessage,
    String? trackId,
    double? progress,
    bool? needsReview,
  }) async {
    await db.transaction(() async {
      final row = await _entry(entryId);
      if (row == null) return;
      final current = EntryState.fromWire(row.state);
      if (!canTransition(current, next)) return;
      await (db.update(db.playlistEntries)
            ..where((t) => t.id.equals(entryId)))
          .write(
            PlaylistEntriesCompanion(
              state: Value(next.wireName),
              errorCode: Value(errorCode),
              errorMessage: Value(errorMessage),
              trackId: trackId == null ? const Value.absent() : Value(trackId),
              progress: progress == null
                  ? const Value.absent()
                  : Value(progress),
              speedBytesPerSec: const Value(null),
              etaSeconds: const Value(null),
              needsReview: needsReview == null
                  ? const Value.absent()
                  : Value(needsReview),
              updatedAt: Value(DateTime.now()),
            ),
          );
    });
  }

  static String _errorCode(Object error) {
    final message = error.toString();
    for (final code in [
      'private',
      'members_only',
      'age_restricted',
      'geo_blocked',
      'live',
      'unavailable',
      'no_audio',
      'tag_failed',
      'download_failed',
      'cancelled',
    ]) {
      if (message.contains('$code:')) return code;
    }
    if (message.toLowerCase().contains('cancel')) return 'cancelled';
    return 'download_failed';
  }

  static EntryState _stateForCode(String code) => switch (code) {
    'private' || 'members_only' => EntryState.private,
    'age_restricted' => EntryState.ageRestricted,
    'geo_blocked' => EntryState.geoBlocked,
    'live' => EntryState.live,
    'unavailable' => EntryState.unavailable,
    'no_audio' => EntryState.noAudio,
    'tag_failed' => EntryState.tagFailed,
    'cancelled' => EntryState.queued,
    _ => EntryState.downloadFailed,
  };

  Future<String?> _findAudioFile(String workDir) async {
    final dir = Directory(workDir);
    if (!dir.existsSync()) return null;
    const extensions = {'opus', 'm4a', 'mp3', 'flac', 'ogg', 'oga', 'webm', 'mka', 'wav'};
    for (final entity in dir.listSync()) {
      if (entity is! File) continue;
      final extension = p.extension(entity.path).replaceFirst('.', '').toLowerCase();
      if (extensions.contains(extension) &&
          !entity.path.endsWith('.info.json')) {
        return entity.path;
      }
    }
    return null;
  }

  /// Finds the thumbnail yt-dlp wrote into the quarantine directory on a
  /// resumed entry where the download outcome is no longer available.
  Future<String?> _findLocalThumbnail(String workDir, String videoId) async {
    final dir = Directory(workDir);
    if (!dir.existsSync()) return null;
    const extensions = {'.jpg', '.jpeg', '.png', '.webp'};
    for (final entity in dir.listSync()) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (extensions.contains(p.extension(name).toLowerCase()) &&
          (name.startsWith(videoId) || name.startsWith('cover'))) {
        return entity.path;
      }
    }
    return null;
  }

  Future<Map<String, String>> _readInfoJson(String workDir) async {
    final path = _infoJsonPath(workDir);
    if (path == null) return {};
    return rust.readInfoJson(path);
  }

  Future<String?> _readInfoJsonText(String workDir) async {
    final path = _infoJsonPath(workDir);
    if (path == null) return null;
    return File(path).readAsStringSync();
  }

  static String? _infoJsonPath(String workDir) {
    final dir = Directory(workDir);
    if (!dir.existsSync()) return null;
    for (final entity in dir.listSync()) {
      if (entity is File && entity.path.endsWith('.info.json')) {
        return entity.path;
      }
    }
    return null;
  }

  Future<void> _cleanWorkDir(String workDir) async {
    try {
      final dir = Directory(workDir);
      if (dir.existsSync()) {
        for (final entity in dir.listSync()) {
          if (entity is File &&
              (entity.path.endsWith('.part') ||
                  entity.path.endsWith('.ytdl'))) {
            entity.deleteSync();
          }
        }
      }
    } on FileSystemException {
      // Best effort.
    }
  }

  Future<void> _writeM3u(String playlistId) async {
    final playlist = await _playlist(playlistId);
    if (playlist == null) return;
    final rows = await (db.select(db.playlistEntries)
          ..where(
            (t) =>
                t.playlistId.equals(playlistId) &
                t.state.equals(EntryState.done.wireName),
          )
          ..orderBy([(t) => OrderingTerm(expression: t.position)]))
        .get();
    final entries = <M3uEntry>[];
    for (final row in rows) {
      if (row.trackId == null) continue;
      final track = await _track(row.trackId!);
      if (track == null) continue;
      entries.add(
        M3uEntry(
          relativePath: track.filePath,
          durationSec: (track.durationMs / 1000).round(),
          artist: track.artist,
          title: track.title,
        ),
      );
    }
    if (entries.isEmpty) return;
    await libraryWriter.writeM3u(playlist.title, entries);
  }

  Future<String> exportM3u(String playlistId) async {
    await _writeM3u(playlistId);
    final playlist = await _playlist(playlistId);
    return '${playlist?.title ?? 'playlist'}.m3u8';
  }

  static TrackMetadata _toMetadata(Track track) => TrackMetadata(
    videoId: track.videoId,
    title: track.title,
    artists: [track.artist],
    album: track.album,
    albumArtist: track.albumArtist,
    trackNo: track.trackNo,
    discNo: track.discNo,
    year: track.year,
    genre: track.genre,
    isrc: track.isrc,
    mbid: track.mbid,
    durationMs: track.durationMs,
    artworkPath: track.artworkPath,
    sourceUrl: track.sourceUrl,
    metadataSource: _sourceMap(track.metadataSourceJson),
  );

  static Set<String> _manualFields(String json) {
    final map = _sourceMap(json);
    return {
      for (final entry in map.entries)
        if (entry.value == 'manual') entry.key,
    };
  }

  static Map<String, String> _sourceMap(String json) {
    try {
      final decoded = jsonDecode(json);
      if (decoded is Map) {
        return decoded.map((key, value) => MapEntry('$key', '$value'));
      }
    } on FormatException {
      // Ignore malformed provenance.
    }
    return const {};
  }
}

/// Adapts a prebuilt column map for Drift's `DoUpdate` upsert clause.
class _ColumnsInsertable<T> implements Insertable<T> {
  const _ColumnsInsertable(this.columns);

  final Map<String, Expression> columns;

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) => columns;
}

class LyricsMatchHolder {
  const LyricsMatchHolder(this.match, this.error);

  final LyricsMatch? match;
  final String? error;
}

class _Options {
  const _Options({
    required this.audioFormat,
    required this.audioQuality,
    required this.lyricsEnabled,
    required this.treatAsAlbum,
    required this.preserveTags,
    required this.keepInfoJson,
    required this.proxy,
    required this.cookiesFile,
    required this.cookiesFromBrowser,
  });

  final String audioFormat;
  final String audioQuality;
  final bool lyricsEnabled;
  final bool treatAsAlbum;
  final bool preserveTags;
  final bool keepInfoJson;
  final String proxy;
  final String cookiesFile;
  final String cookiesFromBrowser;

  static _Options parse(String json) {
    Map<String, dynamic> map = const {};
    try {
      final decoded = jsonDecode(json);
      if (decoded is Map<String, dynamic>) map = decoded;
    } on FormatException {
      // Defaults below.
    }
    return _Options(
      audioFormat: map['audioFormat'] as String? ?? 'opus',
      audioQuality: map['audioQuality'] as String? ?? '0',
      lyricsEnabled: map['lyricsEnabled'] as bool? ?? true,
      treatAsAlbum: map['treatAsAlbum'] as bool? ?? false,
      preserveTags: map['preserveTags'] as bool? ?? false,
      keepInfoJson: map['keepInfoJson'] as bool? ?? true,
      proxy: map['proxy'] as String? ?? '',
      cookiesFile: map['cookiesFile'] as String? ?? '',
      cookiesFromBrowser: map['cookiesFromBrowser'] as String? ?? '',
    );
  }
}


/// Thrown when a download finished after the user cancelled it; the result is
/// discarded and the entry is marked cancelled.
class DownloadCancelled implements Exception {
  const DownloadCancelled();
}
