// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:material_ui/material_ui.dart';

import '../../core/youtube/entry_state.dart';

class StatusChip extends StatelessWidget {
  const StatusChip({super.key, required this.state});

  final EntryState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (background, foreground) = switch (state) {
      EntryState.done => (scheme.primaryContainer, scheme.onPrimaryContainer),
      EntryState.queued ||
      EntryState.resolved => (scheme.surfaceContainerHighest, scheme.onSurface),
      _ when state.isFailure => (scheme.errorContainer, scheme.onErrorContainer),
      _ => (scheme.secondaryContainer, scheme.onSecondaryContainer),
    };
    return Chip(
      label: Text(state.label),
      labelStyle: TextStyle(color: foreground, fontSize: 12),
      backgroundColor: background,
      side: BorderSide.none,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }
}

class SectionCard extends StatelessWidget {
  const SectionCard({
    super.key,
    required this.title,
    required this.child,
    this.trailing,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: Theme.of(context).textTheme.titleMedium),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
                ?trailing,
              ],
            ),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: Theme.of(context).colorScheme.outline),
            const SizedBox(height: 12),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            if (message != null) ...[
              const SizedBox(height: 6),
              Text(message!, textAlign: TextAlign.center),
            ],
            if (action != null) ...[const SizedBox(height: 16), action!],
          ],
        ),
      ),
    );
  }
}

class ErrorText extends StatelessWidget {
  const ErrorText(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, color: scheme.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: scheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}

/// Turns exceptions into short, actionable text instead of raw stack traces.
String friendlyError(Object error) {
  final text = error
      .toString()
      .replaceFirst(RegExp(r'^(Exception|Bad state|StateError): '), '')
      .trim();
  final lower = text.toLowerCase();
  if (lower.contains('socketexception') || lower.contains('no network')) {
    return 'No network connection. Check your connection and retry.';
  }
  if (lower.contains('timed out') || lower.contains('timeout')) {
    return 'The request timed out. Check your connection or proxy and retry.';
  }
  if (lower.contains('cannot run yt-dlp') || lower.contains('yt-dlp: not found')) {
    return 'yt-dlp is not installed or not on PATH.';
  }
  if (lower.contains('cannot run ffmpeg') || lower.contains('ffprobe')) {
    return 'FFmpeg/ffprobe is not installed or not on PATH.';
  }
  if (lower.contains('private')) return 'This video is private.';
  if (lower.contains('members_only') || lower.contains('members-only')) {
    return 'This video is members-only.';
  }
  if (lower.contains('age')) return 'This video is age restricted.';
  if (lower.contains('geo')) return 'This video is blocked in your country.';
  if (lower.contains('live')) return 'Live streams cannot be downloaded.';
  if (lower.contains('rust core is not available')) {
    return 'The native core is not available on this platform build.';
  }
  if (text.length > 280) return '${text.substring(0, 280)}…';
  return text.isEmpty ? 'Something went wrong.' : text;
}

String formatDuration(Duration duration) {
  final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  if (duration.inHours > 0) {
    return '${duration.inHours}:$minutes:$seconds';
  }
  return '$minutes:$seconds';
}

String formatSpeed(double? bytesPerSecond) {
  if (bytesPerSecond == null || bytesPerSecond <= 0) return '';
  const units = ['B/s', 'KB/s', 'MB/s', 'GB/s'];
  var value = bytesPerSecond;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unit]}';
}

String formatEta(int? seconds) {
  if (seconds == null || seconds <= 0) return '';
  return formatDuration(Duration(seconds: seconds));
}

String formatSeconds(int? seconds) {
  if (seconds == null || seconds <= 0) return '--:--';
  return formatDuration(Duration(seconds: seconds));
}
