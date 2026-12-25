// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';
import 'dart:io';

import 'package:blissid_companion/core/settings/companion_settings.dart';
import 'package:blissid_companion/core/util/http_client.dart';
import 'package:blissid_companion/core/yandex/yandex_download_backend.dart';
import 'package:blissid_companion/core/yandex/yandex_music_client.dart';
import 'package:blissid_companion/core/youtube/playlist_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

const _token = 'dummy-secret-token-value';

String _fixture(String name) =>
    File('test/fixtures/yandex/$name').readAsStringSync();

void main() {
  late Directory temp;
  late File fakeBinary;
  late File logFile;
  late File audioFixture;
  late ResilientHttpClient httpClient;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('ymd_backend');
    audioFixture = File(p.join(temp.path, 'audio.fixture'))
      ..writeAsBytesSync(List<int>.generate(128, (i) => i));
    logFile = File(p.join(temp.path, 'invocations.jsonl'));
    fakeBinary = File(p.join(temp.path, 'yandex_music_downloader'));
    fakeBinary.writeAsStringSync('''
#!/usr/bin/env python3
import json, os, pathlib, shutil, sys, tomllib

here = pathlib.Path(__file__).resolve().parent
config_path = here / 'config.toml'
cfg = tomllib.loads(config_path.read_text())
log_path = pathlib.Path(${jsonEncode(logFile.path)})
with open(log_path, 'a') as log:
    log.write(json.dumps({
        'args': sys.argv[1:],
        'config': cfg,
        'mode': oct(config_path.stat().st_mode & 0o777),
    }) + '\\n')

if not cfg.get('token', '').strip():
    sys.stderr.write('token can\\'t be empty\\n')
    sys.exit(1)
args = sys.argv[1:]
url = args[args.index('-u') + 1]
track_id = url.rsplit('/track/', 1)[1] if '/track/' in url else url.rsplit('/', 1)[1]
if track_id == '9999':
    sys.stderr.write(
        'Error: reqwest::Error { kind: Status(401), url: "https://api.music.yandex.net/account/about" } bad token='
        + cfg['token'] + '\\n')
    sys.exit(1)
out = pathlib.Path(cfg['out_path'])
album_dir = out / 'Fixture Artist - Fixture Album'
album_dir.mkdir(parents=True, exist_ok=True)
dest = album_dir / ('01 - ' + track_id + '.flac')
shutil.copyfile(${jsonEncode(audioFixture.path)}, dest)
print(str(dest))
''');
    fakeBinary.writeAsStringSync(fakeBinary.readAsStringSync());
    Process.runSync('chmod', ['755', fakeBinary.path]);
    httpClient = ResilientHttpClient(
      MockClient((request) async {
        if (request.url.path == '/albums/2001/with-tracks') {
          return http.Response(_fixture('album_with_tracks.json'), 200);
        }
        return http.Response('not found', 404);
      }),
      maxAttempts: 1,
      timeout: const Duration(seconds: 5),
    );
  });

  tearDown(() {
    httpClient.close();
    temp.deleteSync(recursive: true);
  });

  YandexDownloadBackend backendWith(CompanionSettings settings) =>
      YandexDownloadBackend(
        client: YandexMusicClient(
          httpClient,
          baseUrl: 'https://api.music.yandex.net',
        ),
        settingsLoader: () async => settings,
      );

  CompanionSettings settings() => CompanionSettings(
    libraryRoot: p.join(temp.path, 'library'),
    yandexToken: _token,
    yandexDownloaderPath: fakeBinary.path,
    audioFormat: 'flac',
  );

  test('downloads through the fake binary and keeps its metadata', () async {
    final workDir = Directory(p.join(temp.path, 'work1'))..createSync();
    final backend = backendWith(settings());
    final result = await backend.download(
      const PlaylistEntryPreview(
        videoId: '3001',
        title: 'Fixture Song One',
        uploader: 'Fixture Artist',
        durationSec: 180,
        url: 'https://music.yandex.ru/album/2001/track/3001',
      ),
      workDir: workDir.path,
      audioFormat: 'flac',
      audioQuality: '0',
    );

    expect(result.outputPath, p.join(workDir.path, '3001.flac'));
    expect(File(result.outputPath).readAsBytesSync(), audioFixture.readAsBytesSync());
    expect(result.infoJsonPath, p.join(workDir.path, '3001.info.json'));
    final info =
        jsonDecode(File(result.infoJsonPath!).readAsStringSync())
            as Map<String, dynamic>;
    expect(info['title'], 'Fixture Song One');
    expect(info['artist'], 'Fixture Artist');
    expect(info['album_artist'], 'Fixture Artist');
    expect(info['album'], 'Fixture Album');
    expect(info['release_year'], 2024);
    expect(info['track_number'], 1);
    expect(info['duration'], 180);
    expect(jsonEncode(info), isNot(contains(_token)));

    // Token/config/tool artifacts are gone after the download.
    expect(Directory(p.join(workDir.path, '.yandex-tool')).existsSync(), isFalse);
    for (final entity in workDir.listSync(recursive: true)) {
      expect(entity.path, isNot(endsWith('config.toml')));
    }

    final log = File(logFile.path)
        .readAsLinesSync()
        .map((line) => jsonDecode(line) as Map<String, dynamic>)
        .toList();
    expect(log, hasLength(1));
    final entry = log.single;
    expect((entry['args'] as List), [
      '-u',
      'https://music.yandex.ru/album/2001/track/3001',
    ]);
    final config = entry['config'] as Map<String, dynamic>;
    expect(config['token'], _token);
    expect(config['format'], 4);
    expect(config['out_path'], workDir.absolute.path);
    expect(config['write_covers'], isTrue);
    expect(config['write_lyrics'], isTrue);
    expect(config['keep_covers'], isFalse);
    expect(entry['mode'], '0o600');
  });

  test('maps lossy audio formats to downloader format 3', () async {
    final backend = backendWith(settings());
    for (final format in ['opus', 'm4a', 'mp3']) {
      final workDir = Directory(
        p.join(temp.path, 'work_$format'),
      )..createSync();
      await backend.download(
        PlaylistEntryPreview(
          videoId: '3002',
          title: 'Fixture Song Two',
          uploader: 'Fixture Artist',
          durationSec: 240,
          url: 'https://music.yandex.ru/album/2001/track/3002',
        ),
        workDir: workDir.path,
        audioFormat: format,
        audioQuality: '0',
      );
    }
    final configs = File(logFile.path)
        .readAsLinesSync()
        .map(
          (line) =>
              (jsonDecode(line) as Map<String, dynamic>)['config']
                  as Map<String, dynamic>,
        )
        .toList();
    expect(configs.map((c) => c['format']), [3, 3, 3]);
    final firstConfig = configs.first;
    expect(firstConfig['album_template'], isNotEmpty);
    expect(firstConfig['track_template'], isNotEmpty);
  });

  test('requires token and binary before launching anything', () async {
    final workDir = Directory(p.join(temp.path, 'work_missing'))..createSync();
    await expectLater(
      backendWith(settings().copyWith(yandexToken: '')).download(
        const PlaylistEntryPreview(
          videoId: '3001',
          title: 'Fixture Song One',
          url: 'https://music.yandex.ru/album/2001/track/3001',
        ),
        workDir: workDir.path,
        audioFormat: 'flac',
        audioQuality: '0',
      ),
      throwsA(
        isA<YandexMusicException>().having(
          (e) => e.message,
          'message',
          contains('token'),
        ),
      ),
    );
    await expectLater(
      backendWith(
        settings().copyWith(yandexDownloaderPath: '/definitely/missing'),
      ).download(
        const PlaylistEntryPreview(
          videoId: '3001',
          title: 'Fixture Song One',
          url: 'https://music.yandex.ru/album/2001/track/3001',
        ),
        workDir: workDir.path,
        audioFormat: 'flac',
        audioQuality: '0',
      ),
      throwsA(
        isA<YandexMusicException>().having(
          (e) => e.message,
          'message',
          contains('not found'),
        ),
      ),
    );
    expect(logFile.existsSync(), isFalse);
  });

  test('binary failure is reported without leaking the token', () async {
    final workDir = Directory(p.join(temp.path, 'work_fail'))..createSync();
    await expectLater(
      backendWith(settings()).download(
        const PlaylistEntryPreview(
          videoId: '9999',
          title: 'Failing track',
          url: 'https://music.yandex.ru/album/2001/track/9999',
        ),
        workDir: workDir.path,
        audioFormat: 'flac',
        audioQuality: '0',
      ),
      throwsA(
        isA<YandexMusicException>()
            .having((e) => e.message, 'message', contains('401'))
            .having((e) => e.message, 'message', isNot(contains(_token))),
      ),
    );
    expect(File(p.join(workDir.path, '9999.flac')).existsSync(), isFalse);
    expect(
      Directory(p.join(workDir.path, '.yandex-tool')).existsSync(),
      isFalse,
    );
  });
}
