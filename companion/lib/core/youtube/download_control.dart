// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Progress and cancel markers shared with the Rust core. The FRB download
/// call has no streaming surface, so Rust writes progress here and watches the
/// cancel marker; the Dart side polls and creates them.
class DownloadControl {
  const DownloadControl._();

  static const progressFileName = '.blissid-download-progress';
  static const cancelFileName = '.blissid-download-cancel';
  static const logFileName = '.blissid-download-log';

  static String progressPath(String outputDir) =>
      p.join(outputDir, progressFileName);

  static String cancelPath(String outputDir) =>
      p.join(outputDir, cancelFileName);

  static String logPath(String outputDir) => p.join(outputDir, logFileName);

  /// Synchronous write from a download progress callback.
  static void writeProgress(
    String outputDir, {
    required double fraction,
    int? etaSeconds,
    double? speed,
  }) {
    try {
      final file = File(progressPath(outputDir));
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        jsonEncode({
          'fraction': fraction.clamp(0.0, 1.0),
          'eta': ?etaSeconds,
          'speed': ?speed,
        }),
      );
    } on FileSystemException {
      // Progress is best-effort.
    }
  }

  static Future<void> requestCancel(String outputDir) async {
    final marker = File(cancelPath(outputDir));
    await marker.parent.create(recursive: true);
    await marker.writeAsString('cancel');
  }

  static Future<void> clearCancel(String outputDir) async {
    final marker = File(cancelPath(outputDir));
    if (await marker.exists()) await marker.delete();
  }

  static num? _asNumber(Object? value) {
    if (value is num) return value.isFinite ? value : null;
    if (value is String) return num.tryParse(value.trim());
    return null;
  }

  /// Reads the snapshot written by the download engine. Returns null when
  /// absent or malformed; individual bad fields are ignored rather than
  /// throwing, because this runs from a timer callback.
  static Future<DownloadProgress?> readProgress(String outputDir) async {
    final file = File(progressPath(outputDir));
    if (!file.existsSync()) return null;
    try {
      final value = jsonDecode(file.readAsStringSync());
      if (value is! Map) return null;
      final fraction = _asNumber(value['fraction'])?.toDouble();
      if (fraction == null) return null;
      final title = value['title'];
      return DownloadProgress(
        fraction: fraction.clamp(0.0, 1.0),
        title: title is String && title.isNotEmpty ? title : null,
        speed: _asNumber(value['speed'])?.toDouble(),
        etaSeconds: _asNumber(value['eta'])?.toInt(),
        downloadedBytes: _asNumber(value['downloaded_bytes'])?.toInt(),
        totalBytes: _asNumber(value['total_bytes'])?.toInt(),
      );
    } on Object {
      // Ignore non-FormatException/Object errors alike: the progress file is
      // written concurrently and can be partially written or stale.
      return null;
    }
  }

  static Future<String> readLog(String outputDir, {int maxLines = 60}) async {
    final file = File(logPath(outputDir));
    if (!file.existsSync()) return '';
    try {
      final lines = file.readAsStringSync().split('\n');
      if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
      if (lines.length <= maxLines) return lines.join('\n');
      return lines.sublist(lines.length - maxLines).join('\n');
    } on FileSystemException {
      return '';
    }
  }
}

class DownloadProgress {
  const DownloadProgress({
    required this.fraction,
    this.title,
    this.speed,
    this.etaSeconds,
    this.downloadedBytes,
    this.totalBytes,
  });

  final double fraction;
  final String? title;
  final double? speed;
  final int? etaSeconds;
  final int? downloadedBytes;
  final int? totalBytes;
}
