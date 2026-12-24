// SPDX-License-Identifier: GPL-3.0-or-later

/// Builds the `.lrc` sidecar written next to a track. Synced lyrics are kept
/// verbatim; plain lyrics are written as plain text lines.
class LrcWriter {
  const LrcWriter();

  String build({
    String? synced,
    String? plain,
    String? title,
    String? artist,
  }) {
    final syncedText = synced?.trim();
    if (syncedText != null && syncedText.isNotEmpty) return '$syncedText\n';
    final plainText = plain?.trim();
    if (plainText == null || plainText.isEmpty) return '';
    final header = [
      if (title != null && title.isNotEmpty) '[ti:$title]',
      if (artist != null && artist.isNotEmpty) '[ar:$artist]',
    ];
    return [...header, plainText, ''].join('\n');
  }
}
