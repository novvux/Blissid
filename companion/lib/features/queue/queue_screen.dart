// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/db/app_database.dart';
import '../../core/youtube/entry_state.dart';
import '../common/widgets.dart';

enum _Filter { all, active, failed, done }

class QueueScreen extends ConsumerStatefulWidget {
  const QueueScreen({super.key});

  @override
  ConsumerState<QueueScreen> createState() => _QueueScreenState();
}

class _QueueScreenState extends ConsumerState<QueueScreen> {
  _Filter _filter = _Filter.all;

  String? _playlistId(BuildContext context) =>
      GoRouterState.of(context).uri.queryParameters['playlistId'];

  @override
  Widget build(BuildContext context) {
    final queryId = _playlistId(context);
    final playlists = ref.watch(playlistsProvider).asData?.value ?? const [];
    final playlistId = queryId ?? (playlists.isEmpty ? null : playlists.first.id);
    if (playlistId == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Queue')),
        body: const EmptyState(
          icon: Icons.download,
          title: 'Nothing in the queue',
          message: 'Import a playlist to start downloading.',
        ),
      );
    }
    final playlist = ref.watch(playlistProvider(playlistId)).asData?.value;
    final entriesAsync = ref.watch(playlistEntriesProvider(playlistId));
    final entries = entriesAsync.asData?.value ?? const <PlaylistEntry>[];
    final counts = <EntryState, int>{};
    for (final entry in entries) {
      final state = EntryState.fromWire(entry.state);
      counts[state] = (counts[state] ?? 0) + 1;
    }
    final doneCount = counts[EntryState.done] ?? 0;
    final failedCount = entries
        .where((e) => EntryState.fromWire(e.state).isFailure)
        .length;
    final overall = entries.isEmpty
        ? 0.0
        : entries
                  .map(
                    (e) => EntryState.fromWire(e.state) == EntryState.done
                        ? 1.0
                        : EntryState.fromWire(e.state).isFailure
                        ? 0.0
                        : e.progress,
                  )
                  .reduce((a, b) => a + b) /
              entries.length;

    final totalSpeed = entries.fold<double>(
      0,
      (sum, entry) => sum + (entry.speedBytesPerSec ?? 0),
    );
    final etaValues = entries
        .where((entry) => entry.etaSeconds != null && entry.etaSeconds! > 0)
        .map((entry) => entry.etaSeconds!)
        .toList();
    final eta = etaValues.isEmpty
        ? null
        : etaValues.reduce((a, b) => a < b ? a : b);
    final paused = playlist?.paused ?? false;
    final hasPending = entries.any(
      (entry) => !EntryState.fromWire(entry.state).isTerminal,
    );

    final filtered = entries.where((entry) {
      final state = EntryState.fromWire(entry.state);
      return switch (_filter) {
        _Filter.all => true,
        _Filter.done => state == EntryState.done,
        _Filter.failed => state.isFailure,
        _Filter.active => !state.isTerminal && state != EntryState.queued,
      };
    }).toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(playlist?.title ?? 'Queue'),
        actions: [
          IconButton(
            tooltip: 'Export M3U',
            onPressed: doneCount == 0
                ? null
                : () async {
                    final name = await ref
                        .read(downloadOrchestratorProvider)
                        .exportM3u(playlistId);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Wrote $name')),
                      );
                    }
                  },
            icon: const Icon(Icons.playlist_play),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: LinearProgressIndicator(
                        value: overall,
                        minHeight: 8,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text('${(overall * 100).round()}%'),
                  ],
                ),
                if (totalSpeed > 0 || eta != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      [
                        if (totalSpeed > 0) formatSpeed(totalSpeed),
                        if (eta != null) 'ETA ${formatEta(eta)}',
                      ].join(' · '),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                const SizedBox(height: 6),
                Text(
                  [
                    '$doneCount done',
                    '$failedCount failed',
                    '${entries.length} total',
                    if (paused) 'paused',
                  ].join(' · '),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final filter in _Filter.values)
                      FilterChip(
                        label: Text(switch (filter) {
                          _Filter.all => 'All',
                          _Filter.active => 'Active',
                          _Filter.failed => 'Failed',
                          _Filter.done => 'Done',
                        }),
                        selected: _filter == filter,
                        onSelected: (_) => setState(() => _filter = filter),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    TextButton.icon(
                      onPressed: failedCount == 0
                          ? null
                          : () => ref
                                .read(downloadOrchestratorProvider)
                                .retryFailed(playlistId),
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry all failed'),
                    ),
                    TextButton.icon(
                      onPressed: () async {
                        final orchestrator = ref.read(
                          downloadOrchestratorProvider,
                        );
                        if (paused) {
                          await orchestrator.resumePlaylist(playlistId);
                        } else {
                          await orchestrator.pausePlaylist(playlistId);
                        }
                      },
                      icon: Icon(
                        paused ? Icons.play_arrow : Icons.pause,
                      ),
                      label: Text(paused ? 'Resume' : 'Pause'),
                    ),
                    TextButton.icon(
                      onPressed: hasPending
                          ? () async {
                              final confirmed = await showDialog<bool>(
                                context: context,
                                builder: (context) => AlertDialog(
                                  title: const Text('Cancel all downloads?'),
                                  content: const Text(
                                    'Queued items are stopped and running downloads are cancelled. Nothing already finished is removed.',
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(context, false),
                                      child: const Text('Keep downloading'),
                                    ),
                                    FilledButton(
                                      onPressed: () =>
                                          Navigator.pop(context, true),
                                      child: const Text('Cancel all'),
                                    ),
                                  ],
                                ),
                              );
                              if (confirmed == true) {
                                await ref
                                    .read(downloadOrchestratorProvider)
                                    .cancelPlaylist(playlistId);
                              }
                            }
                          : null,
                      icon: const Icon(Icons.stop_circle_outlined),
                      label: const Text('Cancel all'),
                    ),
                  ],
                ),
                const Divider(),
              ],
            ),
          ),
          Expanded(
            child: filtered.isEmpty
                ? EmptyState(
                    icon: Icons.inbox_outlined,
                    title: entries.isEmpty
                        ? 'No entries yet'
                        : 'Nothing matches this filter',
                  )
                : ListView.builder(
                    itemCount: filtered.length,
                    itemBuilder: (context, index) =>
                        _EntryRow(entry: filtered[index]),
                  ),
          ),
        ],
      ),
    );
  }
}

class _EntryRow extends ConsumerWidget {
  const _EntryRow({required this.entry});

  final PlaylistEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = EntryState.fromWire(entry.state);
    final orchestrator = ref.read(downloadOrchestratorProvider);
    return ListTile(
      leading: SizedBox(
        width: 28,
        child: Center(
          child: Text(
            '${entry.position}',
            style: Theme.of(context).textTheme.labelMedium,
          ),
        ),
      ),
      title: Text(
        entry.rawTitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              StatusChip(state: state),
              const SizedBox(width: 8),
              if (!state.isTerminal && state != EntryState.queued)
                Expanded(
                  child: LinearProgressIndicator(
                    value: entry.progress,
                    minHeight: 4,
                  ),
                ),
            ],
          ),
          if (entry.speedBytesPerSec != null || entry.etaSeconds != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                [
                  if (entry.speedBytesPerSec != null)
                    formatSpeed(entry.speedBytesPerSec),
                  if (entry.etaSeconds != null)
                    'ETA ${formatEta(entry.etaSeconds)}',
                ].where((text) => text.isNotEmpty).join(' · '),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (entry.errorMessage != null && state.isFailure)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                entry.errorMessage!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 12,
                ),
              ),
            ),
          if (entry.needsReview)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Flagged for review: probed duration differs from YouTube',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.tertiary,
                  fontSize: 12,
                ),
              ),
            ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (state.isFailure)
            IconButton(
              tooltip: 'Retry',
              icon: const Icon(Icons.refresh),
              onPressed: () => orchestrator.retryEntry(entry.id),
            )
          else if (state == EntryState.queued || state.isActive)
            IconButton(
              tooltip: 'Cancel',
              icon: const Icon(Icons.close),
              onPressed: () => orchestrator.cancelEntry(entry.id),
            )
          else if (state == EntryState.done && entry.trackId != null)
            IconButton(
              tooltip: 'Open track',
              icon: const Icon(Icons.chevron_right),
              onPressed: () => context.go(
                '/library/track/${entry.trackId}',
              ),
            ),
        ],
      ),
    );
  }
}
