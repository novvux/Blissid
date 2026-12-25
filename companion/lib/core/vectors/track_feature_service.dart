// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../db/app_database.dart';
import '../rust/rust_core.dart';
import '../settings/companion_settings.dart';
import '../util/app_log.dart';
import 'portable_recommendations.dart';

enum FeatureAnalysisOutcome { analyzed, skipped, failed, missing }

class FeatureAnalysisProgress {
  const FeatureAnalysisProgress({
    required this.processed,
    required this.total,
    required this.analyzed,
    required this.skipped,
    required this.failed,
    required this.missing,
    this.lastVideoId,
    this.lastTitle,
    this.lastOutcome,
    this.lastError,
  });

  final int processed;
  final int total;
  final int analyzed;
  final int skipped;
  final int failed;
  final int missing;
  final String? lastVideoId;
  final String? lastTitle;
  final FeatureAnalysisOutcome? lastOutcome;
  final String? lastError;
}

class FeatureAnalysisReport {
  const FeatureAnalysisReport({
    required this.total,
    required this.analyzed,
    required this.skipped,
    required this.failed,
    required this.missing,
    this.errors = const [],
  });

  final int total;
  final int analyzed;
  final int skipped;
  final int failed;
  final int missing;
  final List<String> errors;

  bool get ok => failed == 0;
}

/// Copies a library track from a non-filesystem root (Android SAF `content://`
/// tree) into a local temporary file with the same [extension] so the native
/// engine can decode it. Returns null when the file cannot be read.
typedef TrackFileMaterializer = Future<File?> Function(
  String recordedPath,
  String extension,
);

/// Computes bliss feature vectors for library tracks with the shared
/// blissid-core engine and stores them in `track_features`.
class TrackFeatureService {
  TrackFeatureService({
    required this.db,
    required this.rust,
    required this.settingsRepository,
    this.log,
    this.materializeFile,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final AppDatabase db;
  final RustCore rust;
  final SettingsRepository settingsRepository;
  final AppLog? log;
  final TrackFileMaterializer? materializeFile;
  final DateTime Function() _clock;

  static bool isOpusPath(String path) =>
      p.extension(path).toLowerCase() == '.opus';

  String trackFilePath(String libraryRoot, String recordedPath) =>
      p.joinAll([libraryRoot, ...recordedPath.split('/')]);

  Future<TrackFeature?> featureFor(String trackId) => (db.select(
    db.trackFeatures,
  )..where((t) => t.trackId.equals(trackId))).getSingleOrNull();

  bool _isUpToDate(TrackFeature? row) =>
      row != null &&
      row.engineVersion == blissEngineVersion &&
      decodeFeatureVector(row.featuresJson) != null;

  Future<void> _analyzeAndStore(Track track, String absolutePath) async {
    final features = await rust.analyzeAudioFile(
      path: absolutePath,
      isOpus: isOpusPath(absolutePath),
    );
    final values = [for (final value in features) value.toDouble()];
    if (values.length != blissFeatureDimension) {
      throw StateError(
        'analysis returned ${values.length} features, expected '
        '$blissFeatureDimension',
      );
    }
    if (values.any((value) => !value.isFinite)) {
      throw StateError('analysis returned non-finite features');
    }
    await db
        .into(db.trackFeatures)
        .insertOnConflictUpdate(
          TrackFeaturesCompanion.insert(
            trackId: track.id,
            featuresJson: encodeFeatureVector(values),
            engineVersion: blissEngineVersion,
            analyzedAt: _clock(),
          ),
        );
  }

  /// Resolves a track to a local file the native engine can read. For Android
  /// SAF libraries (`content://`) the optional [materializeFile] callback
  /// streams the file to a temporary local copy; callers delete it after use.
  Future<({String path, bool temporary})?> _readableTrackFile(
    Track track,
    String root,
  ) async {
    if (root.startsWith('content://')) {
      final materializer = materializeFile;
      if (materializer == null) return null;
      final temp = await materializer(
        track.filePath,
        p.extension(track.filePath),
      );
      return temp == null ? null : (path: temp.path, temporary: true);
    }
    final absolutePath = trackFilePath(root, track.filePath);
    if (!File(absolutePath).existsSync()) return null;
    return (path: absolutePath, temporary: false);
  }

  Future<void> _cleanupTemp(({String path, bool temporary}) readable) async {
    if (!readable.temporary) return;
    final file = File(readable.path);
    if (await file.exists()) await file.delete();
  }

  /// Analyses [trackId] (used by the import pipeline right after a track is
  /// published). Never throws: failures are logged and reported as `false` so
  /// a track stays imported even when analysis cannot run.
  Future<bool> analyzeTrack(
    String trackId, {
    bool force = false,
    String? libraryRoot,
  }) async {
    try {
      final track = await (db.select(
        db.tracks,
      )..where((t) => t.id.equals(trackId))).getSingleOrNull();
      if (track == null) return false;
      final existing = await featureFor(trackId);
      if (!force && _isUpToDate(existing)) return false;
      final root = (libraryRoot ?? (await settingsRepository.load()).libraryRoot)
          .trim();
      if (root.isEmpty) return false;
      final readable = await _readableTrackFile(track, root);
      if (readable == null) return false;
      try {
        await _analyzeAndStore(track, readable.path);
        return true;
      } finally {
        await _cleanupTemp(readable);
      }
    } on Object catch (error) {
      await log?.write('Feature analysis failed for track $trackId: $error');
      return false;
    }
  }

  /// Walks all tracks in the library database and analyses the missing (or
  /// all with [force]) ones. A bad/missing file never aborts the pass.
  Future<FeatureAnalysisReport> analyzeLibrary({
    bool force = false,
    String? libraryRoot,
    void Function(FeatureAnalysisProgress)? onProgress,
  }) async {
    final settings = await settingsRepository.load();
    final root = (libraryRoot ?? settings.libraryRoot).trim();
    if (root.isEmpty) {
      throw StateError('Library root is not configured');
    }
    final tracks = await (db.select(
      db.tracks,
    )..orderBy([(t) => OrderingTerm(expression: t.createdAt)])).get();
    var analyzed = 0;
    var skipped = 0;
    var failed = 0;
    var missing = 0;
    final errors = <String>[];
    for (var index = 0; index < tracks.length; index++) {
      final track = tracks[index];
      var outcome = FeatureAnalysisOutcome.skipped;
      String? error;
      final existing = await featureFor(track.id);
      if (!force && _isUpToDate(existing)) {
        skipped++;
      } else {
        final readable = await _readableTrackFile(track, root);
        if (readable == null) {
          outcome = FeatureAnalysisOutcome.missing;
          missing++;
          error = 'file missing: ${trackFilePath(root, track.filePath)}';
          await log?.write(
            'Feature analysis skipped ${track.videoId}: $error',
          );
        } else {
          try {
            await _analyzeAndStore(track, readable.path);
            analyzed++;
            outcome = FeatureAnalysisOutcome.analyzed;
          } on Object catch (caught) {
            failed++;
            outcome = FeatureAnalysisOutcome.failed;
            error = caught.toString();
            errors.add('${track.videoId}: $error');
            await log?.write(
              'Feature analysis failed for ${track.videoId}: $error',
            );
          } finally {
            await _cleanupTemp(readable);
          }
        }
      }
      onProgress?.call(
        FeatureAnalysisProgress(
          processed: index + 1,
          total: tracks.length,
          analyzed: analyzed,
          skipped: skipped,
          failed: failed,
          missing: missing,
          lastVideoId: track.videoId,
          lastTitle: track.title,
          lastOutcome: outcome,
          lastError: error,
        ),
      );
    }
    final report = FeatureAnalysisReport(
      total: tracks.length,
      analyzed: analyzed,
      skipped: skipped,
      failed: failed,
      missing: missing,
      errors: errors,
    );
    await log?.write(
      'Feature analysis: total=${report.total} analyzed=${report.analyzed} '
      'skipped=${report.skipped} failed=${report.failed} '
      'missing=${report.missing}',
    );
    return report;
  }
}
