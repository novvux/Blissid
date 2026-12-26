// SPDX-License-Identifier: GPL-3.0-or-later

/// Canonical reference resolved from user input (for YouTube a channel URL).
class ResolvedSubscriptionRef {
  const ResolvedSubscriptionRef({
    required this.ref,
    required this.suggestedName,
  });

  final String ref;
  final String suggestedName;
}

/// One upstream track/video found while checking a subscription.
class SourceTrack {
  const SourceTrack({
    required this.itemKey,
    required this.title,
    this.artist,
    this.durationSec,
    required this.url,
    this.thumbnail,
    this.availability = 'available',
  });

  /// Stable upstream id (YouTube video id, later a Yandex track id).
  final String itemKey;
  final String title;
  final String? artist;
  final int? durationSec;
  final String url;
  final String? thumbnail;

  /// `available` or an unavailability kind such as `private`/`live`.
  final String availability;

  bool get isAvailable => availability == 'available';
}

class SourceFetch {
  const SourceFetch({required this.tracks, this.channelName});

  /// Newest-first list of recent tracks, already bounded by the fetch limit.
  final List<SourceTrack> tracks;

  /// Human name of the upstream channel/artist when the source reports one.
  final String? channelName;
}

/// Upstream that can resolve channel/artist input and list recent tracks.
/// Adding Yandex Music later means implementing this interface, not touching
/// the subscription service or database.
abstract class SubscriptionSource {
  /// Stored in `subscriptions.source`.
  String get kind;

  /// Recognizes user input and returns a canonical reference, or null when the
  /// input is not for this source.
  ResolvedSubscriptionRef? resolveRef(String input);

  /// Fetches up to [limit] most recent tracks (newest first).
  Future<SourceFetch> fetchTracks({
    required String ref,
    required int limit,
    String? cookiesFile,
    String? proxy,
    bool fullDiscography = false,
  });
}
