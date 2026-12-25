// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:blissid_companion/core/subscriptions/youtube_subscription_source.dart';
import 'package:blissid_companion/core/youtube/download_backend.dart';
import 'package:blissid_companion/core/youtube/playlist_models.dart';
import 'package:flutter_test/flutter_test.dart';

class _ResolveBackend implements DownloadBackend {
  String? url;
  int? playlistEnd;
  String? cookiesFile;
  String? proxy;
  PlaylistPreview preview = const PlaylistPreview(
    id: 'UCfixture',
    title: 'Fixture Channel',
    uploader: 'Fixture Channel',
    entries: [],
  );

  @override
  Future<PlaylistPreview> resolve(
    String url, {
    int? playlistEnd,
    String? cookiesFile,
    String? proxy,
  }) async {
    this.url = url;
    this.playlistEnd = playlistEnd;
    this.cookiesFile = cookiesFile;
    this.proxy = proxy;
    return preview;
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
  }) => throw UnimplementedError();

  @override
  Future<void> cancel(String workDir) async {}
}

void main() {
  final source = YouTubeSubscriptionSource(backend: _ResolveBackend());

  group('resolveRef', () {
    test('accepts @handle, channel and music.youtube URLs', () {
      for (final input in [
        'https://www.youtube.com/@FixtureArtist',
        'https://www.youtube.com/@FixtureArtist/',
        'https://www.youtube.com/@FixtureArtist/videos',
        'https://m.youtube.com/@FixtureArtist/shorts',
        '@FixtureArtist',
        'www.youtube.com/@FixtureArtist',
      ]) {
        final resolved = source.resolveRef(input);
        expect(resolved, isNotNull, reason: input);
        expect(resolved!.ref, 'https://www.youtube.com/@FixtureArtist');
        expect(resolved.suggestedName, '@FixtureArtist');
      }

      for (final input in [
        'https://www.youtube.com/channel/UC1234567890abcdefghijkl',
        'https://www.youtube.com/channel/UC1234567890abcdefghijkl/videos',
        'https://music.youtube.com/channel/UC1234567890abcdefghijkl',
        'https://m.youtube.com/channel/UC1234567890abcdefghijkl/featured',
      ]) {
        final resolved = source.resolveRef(input);
        expect(resolved, isNotNull, reason: input);
        expect(
          resolved!.ref,
          'https://www.youtube.com/channel/UC1234567890abcdefghijkl',
        );
        expect(resolved.suggestedName, 'UC1234567890abcdefghijkl');
      }
    });

    test('rejects watch, playlist and foreign URLs', () {
      for (final input in [
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
        'https://www.youtube.com/playlist?list=PL123',
        'https://example.com/@FixtureArtist',
        'https://youtu.be/dQw4w9WgXcQ',
        'not a url',
        '',
      ]) {
        expect(source.resolveRef(input), isNull, reason: input);
      }
    });
  });

  test('fetchTracks lists the channel /videos tab with the limit', () async {
    final backend = _ResolveBackend()
      ..preview = const PlaylistPreview(
        id: 'UCfixture',
        title: 'Channel title',
        uploader: 'Fixture Channel',
        entries: [
          PlaylistEntryPreview(
            videoId: 'v1',
            title: 'First',
            uploader: 'Fixture Channel',
            durationSec: 180,
            url: 'https://www.youtube.com/watch?v=v1',
            thumbnail: 'https://i.ytimg.com/vi/v1/hq.jpg',
          ),
          PlaylistEntryPreview(
            videoId: 'v2',
            title: 'Private video',
            availability: 'private',
            url: 'https://www.youtube.com/watch?v=v2',
          ),
        ],
      );
    final youTube = YouTubeSubscriptionSource(backend: backend);

    final result = await youTube.fetchTracks(
      ref: 'https://www.youtube.com/@FixtureArtist',
      limit: 12,
      cookiesFile: '/tmp/cookies.txt',
      proxy: 'http://127.0.0.1:8080',
    );
    expect(backend.url, 'https://www.youtube.com/@FixtureArtist/videos');
    expect(backend.playlistEnd, 12);
    expect(backend.cookiesFile, '/tmp/cookies.txt');
    expect(backend.proxy, 'http://127.0.0.1:8080');
    expect(result.channelName, 'Fixture Channel');
    expect(result.tracks, hasLength(2));
    expect(result.tracks.first.itemKey, 'v1');
    expect(result.tracks.first.title, 'First');
    expect(result.tracks.first.artist, 'Fixture Channel');
    expect(result.tracks.first.durationSec, 180);
    expect(result.tracks.first.availability, 'available');
    expect(result.tracks.last.availability, 'private');
  });
}
