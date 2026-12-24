// SPDX-License-Identifier: GPL-3.0-or-later

/// Accepts a YouTube playlist URL (or a watch URL carrying `list=`) and
/// returns a canonical playlist URL. Returns null for anything else.
String? normalizePlaylistUrl(String input) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme) return null;
  final host = uri.host.toLowerCase();
  final isYouTube =
      host == 'youtube.com' ||
      host.endsWith('.youtube.com') ||
      host == 'youtu.be' ||
      host.endsWith('.youtu.be');
  if (!isYouTube) return null;
  final list = uri.queryParameters['list'];
  if (list == null || list.isEmpty) return null;
  return 'https://www.youtube.com/playlist?list=$list';
}

bool isPlaylistUrl(String input) => normalizePlaylistUrl(input) != null;
