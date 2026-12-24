// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';
import 'dart:io';

import 'package:blissid_companion/core/youtube/download_control.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('blissid_progress'));
  tearDown(() => dir.deleteSync(recursive: true));

  void write(String contents) =>
      File(DownloadControl.progressPath(dir.path)).writeAsStringSync(contents);

  test('reads numeric and string-encoded progress fields', () async {
    write(
      jsonEncode({
        'fraction': '0.42',
        'speed': '1536000',
        'eta': '12',
        'downloaded_bytes': '1024',
        'total_bytes': '2048',
      }),
    );
    final progress = await DownloadControl.readProgress(dir.path);
    expect(progress, isNotNull);
    expect(progress!.fraction, closeTo(0.42, 0.0001));
    expect(progress.speed, 1536000);
    expect(progress.etaSeconds, 12);
    expect(progress.downloadedBytes, 1024);
    expect(progress.totalBytes, 2048);
  });

  test('ignores malformed individual fields without throwing', () async {
    write(jsonEncode({'fraction': 0.5, 'speed': 'fast', 'eta': 'soon'}));
    final progress = await DownloadControl.readProgress(dir.path);
    expect(progress, isNotNull);
    expect(progress!.fraction, 0.5);
    expect(progress.speed, isNull);
    expect(progress.etaSeconds, isNull);
  });

  test('returns null for partial or invalid JSON', () async {
    write('{"fraction": 0.');
    expect(await DownloadControl.readProgress(dir.path), isNull);
    write('[]');
    expect(await DownloadControl.readProgress(dir.path), isNull);
  });

  test('returns null when the file is absent', () async {
    expect(await DownloadControl.readProgress(dir.path), isNull);
  });
}
