// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/yandex/yandex_config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('maps audio formats onto downloader format numbers', () {
    expect(yandexFormatForAudioFormat('flac'), 4);
    expect(yandexFormatForAudioFormat('FLAC'), 4);
    expect(yandexFormatForAudioFormat('opus'), 3);
    expect(yandexFormatForAudioFormat('m4a'), 3);
    expect(yandexFormatForAudioFormat('mp3'), 3);
    expect(yandexFormatForAudioFormat('something-else'), 3);
  });

  test('config contains every key and safely quotes the token', () {
    final config = buildYandexConfig(
      token: 'secret-"quoted"-\\token',
      format: 4,
      outPath: '/tmp/out dir',
    );
    for (final key in [
      'token',
      'format',
      'album_template',
      'track_template',
      'write_covers',
      'write_lyrics',
      'get_original_covers',
      'keep_covers',
      'sleep',
      'use_ffmpeg_env_var',
      'out_path',
    ]) {
      expect(config, contains('$key = '), reason: key);
    }
    expect(config, contains('format = 4'));
    expect(config, contains('album_template = "$yandexDefaultAlbumTemplate"'));
    expect(config, contains('track_template = "$yandexDefaultTrackTemplate"'));
    expect(config, contains('write_covers = true'));
    expect(config, contains('write_lyrics = true'));
    expect(config, contains('get_original_covers = false'));
    expect(config, contains('keep_covers = false'));
    expect(config, contains('sleep = false'));
    expect(config, contains('use_ffmpeg_env_var = false'));
    expect(config, contains('out_path = "/tmp/out dir"'));
    expect(config, contains(r'token = "secret-\"quoted\"-\\token"'));
    expect(() => buildYandexConfig(token: '  ', format: 4, outPath: '/x'),
        throwsArgumentError);
    expect(() => buildYandexConfig(token: 't', format: 5, outPath: '/x'),
        throwsArgumentError);
  });

  test('maskSecret strips token occurrences from messages', () {
    final sanitized = maskSecret('401 for token super-secret-value end',
        'super-secret-value');
    expect(sanitized, isNot(contains('super-secret-value')));
    expect(sanitized, contains('***'));
    expect(maskSecret('nothing', ''), 'nothing');
    expect(
      maskSecret('401 for token%20super-secret-value end', 'super-secret-value'),
      isNot(contains('super-secret-value')),
    );
  });

  test('resolves the downloader from setting, PATH, then ~/.local/bin', () {
    final temp = Directory.systemTemp.createTempSync('ymd_path');
    addTearDown(() => temp.deleteSync(recursive: true));
    final configured = File(p.join(temp.path, 'configured-ymd'))
      ..writeAsStringSync('#!/bin/sh\n');
    final pathDir = Directory(p.join(temp.path, 'pathbin'))..createSync();
    final pathBin = File(p.join(pathDir.path, 'yandex_music_downloader'))
      ..writeAsStringSync('#!/bin/sh\n');
    final home = Directory(p.join(temp.path, 'home'))..createSync();
    final localBinDir = Directory(p.join(home.path, '.local', 'bin'))
      ..createSync(recursive: true);
    File(
      p.join(localBinDir.path, 'yandex_music_downloader'),
    ).writeAsStringSync('#!/bin/sh\n');

    expect(
      resolveYandexDownloaderPath(
        configured: configured.path,
        environment: {'PATH': pathDir.path, 'HOME': home.path},
      ),
      configured.absolute.path,
    );
    expect(
      resolveYandexDownloaderPath(
        configured: '',
        environment: {'PATH': pathDir.path, 'HOME': home.path},
      ),
      pathBin.absolute.path,
    );
    expect(
      resolveYandexDownloaderPath(
        configured: '',
        environment: {'PATH': '/nonexistent', 'HOME': home.path},
      ),
      File(
        p.join(localBinDir.path, 'yandex_music_downloader'),
      ).absolute.path,
    );
    expect(
      resolveYandexDownloaderPath(
        configured: p.join(temp.path, 'missing'),
        environment: {'PATH': pathDir.path, 'HOME': home.path},
      ),
      isNull,
    );
    expect(
      resolveYandexDownloaderPath(
        configured: '',
        environment: {'PATH': '/nonexistent', 'HOME': temp.path},
      ),
      isNull,
    );
    expect(
      resolveYandexDownloaderPath(
        configured: '',
        environment: {'PATH': '${p.join(temp.path, 'other')};${pathDir.path}'},
        pathSeparator: ';',
      ),
      pathBin.absolute.path,
    );
  });
}
