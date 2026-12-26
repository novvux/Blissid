// SPDX-License-Identifier: GPL-3.0-or-later
import '../youtube/download_backend.dart';
import 'subscription_source.dart';

/// YouTube channel source backed by yt-dlp's flat playlist listing on the
/// channel's `/videos` tab. Chosen over the channel RSS feed because the flat
/// listing is already wired through the Rust/yt-dlp path (cookies, proxy and
/// extractor args included), returns durations for filtering Shorts and can
/// be bounded with `--playlist-end` before any per-video request.
class YouTubeSubscriptionSource implements SubscriptionSource {
  YouTubeSubscriptionSource({required this.backend});

  final DownloadBackend backend;

  @override
  String get kind => 'youtube';

  @override
  ResolvedSubscriptionRef? resolveRef(String input) {
    var trimmed = input.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('@')) trimmed = 'https://www.youtube.com/$trimmed';
    if (!trimmed.contains('://')) trimmed = 'https://$trimmed';
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) return null;
    if (uri.scheme != 'https' && uri.scheme != 'http') return null;
    final host = uri.host.toLowerCase();
    const hosts = {
      'youtube.com',
      'www.youtube.com',
      'm.youtube.com',
      'music.youtube.com',
    };
    if (!hosts.contains(host)) return null;
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return null;

    final first = segments.first;
    if (first.startsWith('@') && first.length > 1) {
      // /@handle, /@handle/videos, /@handle/shorts, ...
      return ResolvedSubscriptionRef(
        ref: 'https://www.youtube.com/$first',
        suggestedName: first,
      );
    }
    if (first == 'channel' &&
        segments.length >= 2 &&
        segments[1].startsWith('UC') &&
        segments[1].length > 2) {
      final id = segments[1];
      return ResolvedSubscriptionRef(
        ref: 'https://www.youtube.com/channel/$id',
        suggestedName: id,
      );
    }
    // Legacy /user/... and /c/... vanity URLs are not canonicalised here;
    // users can paste the /channel/UC… URL instead.
    return null;
  }

  /// Canonical channel URL plus the `/videos` tab.
  static String videosUrl(String ref) =>
      '${ref.replaceAll(RegExp(r'/+$'), '')}/videos';

  @override
  Future<SourceFetch> fetchTracks({
    required String ref,
    required int limit,
    String? cookiesFile,
    String? proxy,
    bool fullDiscography = false,
  }) async {
    final effectiveLimit = limit < 1 ? 1 : limit;
    final preview = await backend.resolve(
      videosUrl(ref),
      playlistEnd: fullDiscography ? null : effectiveLimit,
      cookiesFile: cookiesFile,
      proxy: proxy,
    );
    final tracks = preview.entries
        .map(
          (entry) => SourceTrack(
            itemKey: entry.videoId,
            title: entry.title,
            artist: entry.uploader,
            durationSec: entry.durationSec,
            url: entry.url,
            thumbnail: entry.thumbnail,
            availability: entry.availability,
          ),
        )
        .toList();
    final channelName = (preview.uploader != null &&
            preview.uploader!.trim().isNotEmpty)
        ? preview.uploader!.trim()
        : (preview.title.trim().isNotEmpty ? preview.title.trim() : null);
    return SourceFetch(tracks: tracks, channelName: channelName);
  }
}
