// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../db/app_database.dart';

const portableRecommendationsVersion = 1;
const blissFeatureDimension = 23;

/// Engine identity stored with each feature row so a future engine bump can
/// trigger re-analysis.
const blissEngineVersion =
    'blissid-core@3d7b0d140024d213a467de3c59d83712680e154b';

/// Parses a stored feature JSON list, or returns null when malformed or not
/// exactly [blissFeatureDimension] finite numbers.
List<double>? decodeFeatureVector(String json) {
  try {
    final decoded = jsonDecode(json);
    if (decoded is! List) return null;
    final values = <double>[];
    for (final value in decoded) {
      if (value is! num) return null;
      final number = value.toDouble();
      if (!number.isFinite) return null;
      values.add(number);
    }
    if (values.length != blissFeatureDimension) return null;
    return values;
  } on FormatException {
    return null;
  }
}

String encodeFeatureVector(Iterable<double> features) => jsonEncode([
  for (final feature in features)
    if (feature.isFinite) feature.toDouble(),
]);

/// Splits the DB artist line (`A; B`) back into the list the Android player
/// matches against. Keeps a single unknown/empty artist list when blank.
List<String> splitArtistNames(String artistLine) => artistLine
    .split(';')
    .map((part) => part.trim())
    .where((part) => part.isNotEmpty)
    .toList();

/// Mirror of Kotlin `PortableTrackRecommendation` in
/// `app/src/main/java/org/sunsetware/phocid/data/PortableRecommendations.kt`.
/// `DataJson` encodes defaults (`artists`, `durationMs`, `version`) and omits
/// nulls (`explicitNulls = false`), so `album` is present only when known.
class PortableTrackRecommendation {
  const PortableTrackRecommendation({
    required this.title,
    required this.artists,
    this.album,
    required this.durationMs,
    required this.features,
  });

  final String title;
  final List<String> artists;
  final String? album;
  final int durationMs;
  final List<double> features;

  Map<String, Object> toJson() => {
    'title': title,
    'artists': artists,
    'album': ?album,
    'durationMs': durationMs,
    'features': features,
  };
}

/// Mirror of Kotlin `PortableRecommendations` (`version`, `tracks`).
class PortableRecommendationsDocument {
  const PortableRecommendationsDocument({
    this.version = portableRecommendationsVersion,
    required this.tracks,
  });

  final int version;
  final List<PortableTrackRecommendation> tracks;

  Map<String, Object> toJson() => {
    'version': version,
    'tracks': [for (final track in tracks) track.toJson()],
  };

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());
}

/// Builds the portable recommendation file from analysed tracks. Tracks
/// without a valid feature vector are omitted; ordering matches the player's
/// `buildPortableRecommendations` sort (title → artists → album → duration).
Future<PortableRecommendationsDocument> buildPortableRecommendations(
  AppDatabase db,
) async {
  final tracks = await db.select(db.tracks).get();
  final featureRows = await db.select(db.trackFeatures).get();
  final featuresByTrack = <String, List<double>>{};
  for (final row in featureRows) {
    final parsed = decodeFeatureVector(row.featuresJson);
    if (parsed != null) featuresByTrack[row.trackId] = parsed;
  }
  final out = <PortableTrackRecommendation>[];
  for (final track in tracks) {
    final features = featuresByTrack[track.id];
    if (features == null) continue;
    final album = track.album.trim();
    out.add(
      PortableTrackRecommendation(
        title: track.title,
        artists: splitArtistNames(track.artist),
        album: album.isEmpty || album == 'Unknown Album' ? null : track.album,
        durationMs: track.durationMs,
        features: List.unmodifiable(features),
      ),
    );
  }
  out.sort((a, b) {
    var cmp = a.title.toLowerCase().compareTo(b.title.toLowerCase());
    if (cmp != 0) return cmp;
    cmp = a.artists.join(', ').toLowerCase().compareTo(
      b.artists.join(', ').toLowerCase(),
    );
    if (cmp != 0) return cmp;
    cmp = (a.album ?? '').toLowerCase().compareTo((b.album ?? '').toLowerCase());
    if (cmp != 0) return cmp;
    return a.durationMs.compareTo(b.durationMs);
  });
  return PortableRecommendationsDocument(
    version: portableRecommendationsVersion,
    tracks: out,
  );
}

/// `~/Download/blissid-recommendations.json` (creates the folder on write).
String defaultPortableExportPath({String? home, String? libraryRoot}) {
  // Android has no HOME env var; a SAF libraryRoot (content://...) cannot be
  // used as an output path either. Export to shared downloads instead.
  if (home == null && Platform.isAndroid) {
    return '/sdcard/Download/blissid-recommendations.json';
  }
  final envHome = home ?? Platform.environment['HOME'];
  final root = envHome != null && envHome.trim().isNotEmpty
      ? envHome.trim()
      : (libraryRoot != null && libraryRoot.trim().isNotEmpty
            ? libraryRoot.trim()
            : Directory.current.path);
  return p.join(root, 'Download', 'blissid-recommendations.json');
}

Future<File> writePortableRecommendations(
  PortableRecommendationsDocument document,
  String path,
) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsString(document.encode(), flush: true);
  return file;
}
