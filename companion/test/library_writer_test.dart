// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/library/library_file_system.dart';
import 'package:blissid_companion/core/library/library_writer.dart';
import 'package:blissid_companion/core/library/path_template.dart';
import 'package:blissid_companion/core/library/track_metadata.dart';
import 'package:blissid_companion/core/settings/companion_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('flat layout writes audio, cover and sidecars directly into the root',
      () async {
    final root = Directory.systemTemp.createTempSync('blissid_flat');
    final work = Directory.systemTemp.createTempSync('blissid_flat_work');
    addTearDown(() {
      root.deleteSync(recursive: true);
      work.deleteSync(recursive: true);
    });
    final audio = File('${work.path}/song.opus')..writeAsBytesSync([1, 2, 3]);
    final cover = File('${work.path}/cover.jpg')..writeAsBytesSync([4, 5, 6]);
    final track = TrackMetadata(
      videoId: 'vid1',
      title: 'Song / Title',
      artists: const ['Artist'],
      album: 'Album',
      albumArtist: 'Artist',
      trackNo: 3,
      durationMs: 180000,
    );
    final writer = LibraryWriter(
      fs: LocalLibraryFileSystem(root.path),
      template: PathTemplate.flatTemplate,
    );
    final result = await writer.publish(
      track: track,
      localAudioPath: audio.path,
      extension: 'opus',
      coverPath: cover.path,
      lrcText: '[00:01.00]hello',
      infoJsonText: '{"id":"vid1"}',
    );

    expect(result.relativePath, 'Song _ Title.opus');
    expect(result.coverPath, 'Song _ Title.jpg');
    expect(result.lyricsPath, 'Song _ Title.lrc');
    expect(result.infoJsonPath, 'Song _ Title.info.json');
    for (final file in root.listSync()) {
      expect(file is File, isTrue, reason: 'flat mode must not create folders');
      expect(p.dirname(file.path), root.path);
    }
    expect(File('${root.path}/Song _ Title.opus').readAsBytesSync(), [1, 2, 3]);
    expect(File('${root.path}/Song _ Title.jpg').readAsBytesSync(), [4, 5, 6]);
    expect(audio.existsSync(), isFalse);
    expect(cover.existsSync(), isFalse);
  });

  test('structured layout keeps the path template and sidecars', () async {
    final root = Directory.systemTemp.createTempSync('blissid_structured');
    final work = Directory.systemTemp.createTempSync('blissid_structured_work');
    addTearDown(() {
      root.deleteSync(recursive: true);
      work.deleteSync(recursive: true);
    });
    final audio = File('${work.path}/song.opus')..writeAsBytesSync([1, 2, 3]);
    final track = TrackMetadata(
      videoId: 'vid2',
      title: 'Song',
      artists: const ['Artist'],
      album: 'Album',
      albumArtist: 'Artist',
      trackNo: 2,
      year: 2024,
      durationMs: 180000,
    );
    final writer = LibraryWriter(
      fs: LocalLibraryFileSystem(root.path),
      template: const PathTemplate(PathTemplate.defaultTemplate),
    );
    final result = await writer.publish(
      track: track,
      localAudioPath: audio.path,
      extension: 'opus',
    );
    expect(
      result.relativePath,
      'Artist/2024 - Album/02 - Song.opus',
    );
    expect(
      File('${root.path}/Artist/2024 - Album/02 - Song.opus').existsSync(),
      isTrue,
    );
  });

  test('directory layout setting defaults to off and round-trips', () {
    const defaults = CompanionSettings();
    expect(defaults.useDirectoryLayout, isFalse);
    expect(CompanionSettings.fromMap({}) .useDirectoryLayout, isFalse);
    final enabled = defaults.copyWith(useDirectoryLayout: true);
    expect(enabled.toMap()['useDirectoryLayout'], 'true');
    expect(CompanionSettings.fromMap(enabled.toMap()).useDirectoryLayout, isTrue);
  });
}
