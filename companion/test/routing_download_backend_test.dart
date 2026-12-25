// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/settings/companion_settings.dart';
import 'package:blissid_companion/core/util/http_client.dart';
import 'package:blissid_companion/core/yandex/routing_download_backend.dart';
import 'package:blissid_companion/core/yandex/yandex_download_backend.dart';
import 'package:blissid_companion/core/yandex/yandex_music_client.dart';
import 'package:blissid_companion/core/youtube/download_backend.dart';
import 'package:blissid_companion/core/youtube/playlist_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _StubYoutube implements DownloadBackend {
  final List<String> calls = [];

  @override
  Future<PlaylistPreview> resolve(
    String url, {
    int? playlistEnd,
    String? cookiesFile,
    String? proxy,
  }) async {
    calls.add('resolve:$url');
    return const PlaylistPreview(id: 'yt', title: 'YouTube', entries: []);
  }

  @override
  Future<DownloadedEntry> download(
    PlaylistEntryPreview entry, {
    required String workDir,
    required String audioFormat,
    required String audioQuality,
    String? cookiesFile,
    String? cookiesFromBrowser,
    String? proxy,
  }) async {
    calls.add('download:${entry.videoId}');
    return const DownloadedEntry(outputPath: '/tmp/x.opus');
  }

  @override
  Future<void> cancel(String workDir) async {
    calls.add('cancel:$workDir');
  }
}

class _StubYandex extends YandexDownloadBackend {
  _StubYandex()
    : super(
        client: YandexMusicClient(
          ResilientHttpClient(
            MockClient((_) async => http.Response('no', 404)),
            maxAttempts: 1,
          ),
        ),
        settingsLoader: () async => const CompanionSettings(),
      );

  final List<String> calls = [];

  @override
  Future<PlaylistPreview> resolve(
    String url, {
    int? playlistEnd,
    String? cookiesFile,
    String? proxy,
  }) async {
    calls.add('resolve:$url');
    return const PlaylistPreview(id: 'ya', title: 'Yandex', entries: []);
  }

  @override
  Future<DownloadedEntry> download(
    PlaylistEntryPreview entry, {
    required String workDir,
    required String audioFormat,
    required String audioQuality,
    String? cookiesFile,
    String? cookiesFromBrowser,
    String? proxy,
  }) async {
    calls.add('download:${entry.videoId}');
    return const DownloadedEntry(outputPath: '/tmp/y.flac');
  }

  @override
  Future<void> cancel(String workDir) async {
    calls.add('cancel:$workDir');
  }
}

void main() {
  test('routes YouTube and Yandex URLs to their backends', () async {
    final youtube = _StubYoutube();
    final yandex = _StubYandex();
    final routing = RoutingDownloadBackend(youtube: youtube, yandex: yandex);

    await routing.resolve(
      'https://www.youtube.com/playlist?list=PL1',
      playlistEnd: 3,
    );
    await routing.resolve('https://music.yandex.ru/album/2001');
    await routing.download(
      const PlaylistEntryPreview(
        videoId: 'yt1',
        title: 'YT',
        url: 'https://www.youtube.com/watch?v=yt1',
      ),
      workDir: '/tmp/w1',
      audioFormat: 'opus',
      audioQuality: '0',
    );
    await routing.download(
      const PlaylistEntryPreview(
        videoId: '3001',
        title: 'YA',
        url: 'https://music.yandex.ru/album/2001/track/3001',
      ),
      workDir: '/tmp/w2',
      audioFormat: 'flac',
      audioQuality: '0',
    );
    await routing.cancel('/tmp/w3');

    expect(youtube.calls, [
      'resolve:https://www.youtube.com/playlist?list=PL1',
      'download:yt1',
      'cancel:/tmp/w3',
    ]);
    expect(yandex.calls, [
      'resolve:https://music.yandex.ru/album/2001',
      'download:3001',
      'cancel:/tmp/w3',
    ]);
    // Silence unused import warning on IO for directory creation in CI.
    expect(Directory.systemTemp.existsSync(), isTrue);
  });
}
