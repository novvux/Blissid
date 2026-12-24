// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/db/app_database.dart';
import '../../core/library/library_writer.dart';
import '../../core/library/track_mapping.dart';
import '../../core/metadata/metadata_service.dart';
import '../common/widgets.dart';

class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _openFolder(Track track) async {
    final settings = await ref.read(companionSettingsProvider.future);
    final slash = track.filePath.lastIndexOf('/');
    final dir = slash > 0 ? track.filePath.substring(0, slash) : '';
    final root = settings.libraryRoot;
    final full = root.endsWith('/') || root.endsWith('\\')
        ? '$root$dir'
        : '$root${Platform.pathSeparator}$dir';
    final opened = await ref.read(folderPickerProvider).openFolder(full);
    if (!opened && mounted) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Library folder'),
          content: SelectableText(full),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _rerunMetadata(Track track) async {
    final service = ref.read(metadataServiceProvider);
    final support = ref.read(supportDirectoryProvider);
    try {
      final existing = trackMetadataFromRow(track);
      final result = await service.enrich(
        info: RawTrackInfo(
          videoId: track.videoId,
          title: track.title,
          uploader: track.albumArtist,
          durationMs: track.durationMs,
        ),
        workDir: '${support.path}/artwork/${track.videoId}',
        treatAsAlbum: true,
        playlistTitle: track.album,
        existing: existing,
        manualFields: manualFieldsFromJson(track.metadataSourceJson),
      );
      final db = ref.read(databaseProvider);
      await (db.update(db.tracks)..where((t) => t.id.equals(track.id))).write(
        TracksCompanion(
          title: Value(result.metadata.title),
          artist: Value(result.metadata.artistLine),
          album: Value(result.metadata.album),
          albumArtist: Value(result.metadata.albumArtist),
          trackNo: Value(result.metadata.trackNo),
          year: Value(result.metadata.year),
          isrc: Value(result.metadata.isrc),
          mbid: Value(result.metadata.mbid),
          artworkPath: Value(result.metadata.artworkPath),
          metadataSourceJson: Value(
            provenanceJson(result.metadata.metadataSource),
          ),
          updatedAt: Value(DateTime.now()),
        ),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result.needsReview
                  ? 'Metadata refreshed (low confidence, kept YouTube values)'
                  : 'Metadata refreshed from MusicBrainz',
            ),
          ),
        );
      }
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(friendlyError(error))),
        );
      }
    }
  }

  Future<void> _rerunLyrics(Track track) async {
    try {
      final lookup = await ref
          .read(lyricsServiceProvider)
          .fetch(
            artist: track.artist,
            title: track.title,
            album: track.album == 'Unknown Album' ? null : track.album,
            durationSec: track.durationMs > 0
                ? (track.durationMs / 1000).round()
                : null,
          );
      final match = lookup.match;
      if (match == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                lookup.error ?? 'No confident lyrics match found',
              ),
            ),
          );
        }
        return;
      }
      final db = ref.read(databaseProvider);
      await db.into(db.lyricsTable).insertOnConflictUpdate(
        LyricsTableCompanion.insert(
          trackId: track.id,
          source: 'lrclib',
          syncedText: Value(match.result.syncedLyrics),
          plainText: Value(match.result.plainLyrics),
          matchScore: Value(match.score),
          sourceId: Value('${match.result.id}'),
          fetchedAt: DateTime.now(),
        ),
      );
      await (db.update(db.tracks)..where((t) => t.id.equals(track.id))).write(
        TracksCompanion(
          lyricsState: Value(match.synced ? 'synced' : 'plain'),
          updatedAt: Value(DateTime.now()),
        ),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Lyrics updated')),
        );
      }
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(friendlyError(error))),
        );
      }
    }
  }

  Future<void> _exportM3u(List<Track> tracks) async {
    final writer = ref.read(libraryWriterProvider);
    final name = await writer.writeM3u('Library', [
      for (final track in tracks)
        M3uEntry(
          relativePath: track.filePath,
          durationSec: (track.durationMs / 1000).round(),
          artist: track.artist,
          title: track.title,
        ),
    ]);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Wrote $name')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final tracks = ref.watch(tracksProvider).asData?.value ?? const <Track>[];
    final query = _query.toLowerCase();
    final filtered = query.isEmpty
        ? tracks
        : tracks
              .where(
                (track) =>
                    track.title.toLowerCase().contains(query) ||
                    track.artist.toLowerCase().contains(query) ||
                    track.album.toLowerCase().contains(query),
              )
              .toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Library'),
        actions: [
          IconButton(
            tooltip: 'Export M3U',
            onPressed: filtered.isEmpty ? null : () => _exportM3u(filtered),
            icon: const Icon(Icons.playlist_play),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _search,
              onChanged: (value) => setState(() => _query = value),
              decoration: InputDecoration(
                hintText: 'Search title, artist or album',
                prefixIcon: const Icon(Icons.search),
                border: const OutlineInputBorder(),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _search.clear();
                          setState(() => _query = '');
                        },
                      ),
              ),
            ),
          ),
          Expanded(
            child: filtered.isEmpty
                ? EmptyState(
                    icon: Icons.library_music_outlined,
                    title: tracks.isEmpty
                        ? 'No downloaded tracks yet'
                        : 'No matches',
                    message: tracks.isEmpty
                        ? 'Finished imports appear here.'
                        : null,
                  )
                : ListView.builder(
                    itemCount: filtered.length,
                    itemBuilder: (context, index) {
                      final track = filtered[index];
                      return ListTile(
                        leading: _Artwork(path: track.artworkPath),
                        title: Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${track.artist} · ${track.album}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: PopupMenuButton<String>(
                          onSelected: (value) {
                            switch (value) {
                              case 'folder':
                                _openFolder(track);
                              case 'metadata':
                                _rerunMetadata(track);
                              case 'lyrics':
                                _rerunLyrics(track);
                            }
                          },
                          itemBuilder: (context) => const [
                            PopupMenuItem(
                              value: 'folder',
                              child: Text('Open containing folder'),
                            ),
                            PopupMenuItem(
                              value: 'metadata',
                              child: Text('Re-run metadata'),
                            ),
                            PopupMenuItem(
                              value: 'lyrics',
                              child: Text('Re-run lyrics'),
                            ),
                          ],
                        ),
                        onTap: () => context.go('/library/track/${track.id}'),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _Artwork extends StatelessWidget {
  const _Artwork({this.path});

  final String? path;

  @override
  Widget build(BuildContext context) {
    final file = path == null ? null : File(path!);
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        width: 44,
        height: 44,
        child: file != null && file.existsSync()
            ? Image.file(file, fit: BoxFit.cover)
            : ColoredBox(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                child: const Icon(Icons.music_note),
              ),
      ),
    );
  }
}
