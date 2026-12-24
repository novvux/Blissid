// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/db/app_database.dart';
import '../../core/library/track_mapping.dart';
import '../../core/lyrics/lrclib_result.dart';
import '../../core/metadata/metadata_service.dart';
import '../../src/rust/api.dart' as ffi;
import '../common/widgets.dart';

class TrackScreen extends ConsumerStatefulWidget {
  const TrackScreen({super.key, required this.trackId});

  final String trackId;

  @override
  ConsumerState<TrackScreen> createState() => _TrackScreenState();
}

class _TrackScreenState extends ConsumerState<TrackScreen> {
  final _controllers = <String, TextEditingController>{};
  String? _loadedFor;
  Track? _original;
  bool _saving = false;

  static const _fields = [
    'title',
    'artist',
    'album',
    'albumArtist',
    'trackNo',
    'discNo',
    'year',
    'genre',
    'isrc',
    'mbid',
  ];

  TextEditingController _controller(String name, [String? value]) =>
      _controllers.putIfAbsent(name, () => TextEditingController(text: value));

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _sync(Track track) {
    if (_loadedFor == track.id) return;
    _loadedFor = track.id;
    _original = track;
    final values = {
      'title': track.title,
      'artist': track.artist,
      'album': track.album,
      'albumArtist': track.albumArtist,
      'trackNo': track.trackNo?.toString() ?? '',
      'discNo': track.discNo?.toString() ?? '',
      'year': track.year?.toString() ?? '',
      'genre': track.genre ?? '',
      'isrc': track.isrc ?? '',
      'mbid': track.mbid ?? '',
    };
    for (final entry in values.entries) {
      _controller(entry.key).text = entry.value;
    }
  }

  String? _absoluteAudioPath(Track track, String root) {
    if (root.isEmpty || root.startsWith('content://')) return null;
    return '$root${Platform.pathSeparator}${track.filePath.replaceAll('/', Platform.pathSeparator)}';
  }

  Future<void> _save(Track track) async {
    setState(() => _saving = true);
    try {
      final original = _original ?? track;
      final source = sourceMapFromJson(track.metadataSourceJson);
      final originalValues = {
        'title': original.title,
        'artist': original.artist,
        'album': original.album,
        'albumArtist': original.albumArtist,
        'trackNo': original.trackNo?.toString() ?? '',
        'discNo': original.discNo?.toString() ?? '',
        'year': original.year?.toString() ?? '',
        'genre': original.genre ?? '',
        'isrc': original.isrc ?? '',
        'mbid': original.mbid ?? '',
      };
      for (final field in _fields) {
        if (_controller(field).text != originalValues[field]) {
          source[field] = 'manual';
        }
      }
      final db = ref.read(databaseProvider);
      final updated = TracksCompanion(
        title: Value(_controller('title').text.trim()),
        artist: Value(_controller('artist').text.trim()),
        album: Value(_controller('album').text.trim()),
        albumArtist: Value(_controller('albumArtist').text.trim()),
        trackNo: Value(int.tryParse(_controller('trackNo').text.trim())),
        discNo: Value(int.tryParse(_controller('discNo').text.trim())),
        year: Value(int.tryParse(_controller('year').text.trim())),
        genre: Value(_controller('genre').text.trim()),
        isrc: Value(_controller('isrc').text.trim()),
        mbid: Value(_controller('mbid').text.trim()),
        metadataSourceJson: Value(provenanceJson(source)),
        updatedAt: Value(DateTime.now()),
      );
      await (db.update(db.tracks)..where((t) => t.id.equals(track.id))).write(
        updated,
      );
      _original = track.copyWith(
        title: _controller('title').text.trim(),
        artist: _controller('artist').text.trim(),
        album: _controller('album').text.trim(),
        albumArtist: _controller('albumArtist').text.trim(),
        trackNo: Value(int.tryParse(_controller('trackNo').text.trim())),
        discNo: Value(int.tryParse(_controller('discNo').text.trim())),
        year: Value(int.tryParse(_controller('year').text.trim())),
        genre: Value(_controller('genre').text.trim()),
        isrc: Value(_controller('isrc').text.trim()),
        mbid: Value(_controller('mbid').text.trim()),
        metadataSourceJson: provenanceJson(source),
      );

      final settings = await ref.read(companionSettingsProvider.future);
      final audioPath = _absoluteAudioPath(track, settings.libraryRoot);
      String? note;
      if (audioPath != null && File(audioPath).existsSync()) {
        await ref.read(rustCoreProvider).writeAudioTags(
          path: audioPath,
          tags: ffi.TagSetDto(
            title: _controller('title').text.trim(),
            artists: [_controller('artist').text.trim()],
            album: _controller('album').text.trim(),
            albumArtists: [_controller('albumArtist').text.trim()],
            genres: _controller('genre').text.trim().isEmpty
                ? null
                : [_controller('genre').text.trim()],
            year: int.tryParse(_controller('year').text.trim()),
            trackNumber: int.tryParse(_controller('trackNo').text.trim()),
            discNumber: int.tryParse(_controller('discNo').text.trim()),
          ),
          coverPath: track.artworkPath,
        );
      } else {
        note = 'Saved to the database. File tags were not written on this platform.';
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(note ?? 'Saved and re-tagged')),
        );
        setState(() {});
      }
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(friendlyError(error))),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _rerunMetadata(Track track) async {
    try {
      final service = ref.read(metadataServiceProvider);
      final support = ref.read(supportDirectoryProvider);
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
      _loadedFor = null;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result.needsReview
                  ? 'Metadata refreshed (low confidence)'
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

  Future<void> _storeLyrics(
    Track track, {
    String? synced,
    String? plain,
    String source = 'manual',
    int? sourceId,
    double score = 1,
  }) async {
    final db = ref.read(databaseProvider);
    await db.into(db.lyricsTable).insertOnConflictUpdate(
      LyricsTableCompanion.insert(
        trackId: track.id,
        source: source,
        syncedText: Value(synced),
        plainText: Value(plain),
        matchScore: Value(score),
        sourceId: Value(sourceId?.toString()),
        fetchedAt: DateTime.now(),
      ),
    );
    await (db.update(db.tracks)..where((t) => t.id.equals(track.id))).write(
      TracksCompanion(
        lyricsState: Value(
          synced != null && synced.isNotEmpty
              ? 'synced'
              : plain != null && plain.isNotEmpty
              ? 'plain'
              : 'none',
        ),
        updatedAt: Value(DateTime.now()),
      ),
    );
    final settings = await ref.read(companionSettingsProvider.future);
    final audioPath = _absoluteAudioPath(track, settings.libraryRoot);
    if (audioPath != null) {
      final lrcPath = audioPath.replaceFirst(RegExp(r'\.[^./]+$'), '.lrc');
      final text = (synced != null && synced.trim().isNotEmpty)
          ? synced
          : (plain ?? '');
      if (text.trim().isNotEmpty) {
        await File(lrcPath).writeAsString('${text.trim()}\n', flush: true);
      }
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Lyrics saved')),
      );
    }
  }

  Future<void> _searchLyrics(Track track) async {
    final client = ref.read(lrclibClientProvider);
    final selected = await showDialog<LrclibResult>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Search LRCLIB'),
        content: SizedBox(
          width: 480,
          height: 360,
          child: FutureBuilder<List<LrclibResult>>(
            future: client.search(
              artist: track.artist,
              track: track.title,
              album: track.album == 'Unknown Album' ? null : track.album,
            ),
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Text(friendlyError(snapshot.error!));
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final items = snapshot.data!;
              if (items.isEmpty) {
                return const Center(child: Text('No results'));
              }
              return ListView.builder(
                itemCount: items.length,
                itemBuilder: (context, index) {
                  final item = items[index];
                  return ListTile(
                    title: Text('${item.trackName} — ${item.artistName}'),
                    subtitle: Text(
                      '${item.albumName ?? 'Unknown album'} · ${formatSeconds(item.durationSec)} · ${item.isSynced ? 'synced' : 'plain'}',
                    ),
                    onTap: () => Navigator.pop(context, item),
                  );
                },
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (selected == null) return;
    await _storeLyrics(
      track,
      synced: selected.syncedLyrics,
      plain: selected.plainLyrics,
      source: 'lrclib',
      sourceId: selected.id,
    );
  }

  Future<void> _pasteLyrics(Track track) async {
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Paste lyrics'),
        content: TextField(
          controller: controller,
          maxLines: 12,
          decoration: const InputDecoration(
            hintText: 'Paste plain or LRC lyrics',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (text == null || text.trim().isEmpty) return;
    final synced = RegExp(r'\[\d{2}:\d{2}').hasMatch(text);
    await _storeLyrics(
      track,
      synced: synced ? text : null,
      plain: synced ? null : text,
      source: 'manual',
    );
  }

  @override
  Widget build(BuildContext context) {
    final trackAsync = ref.watch(trackProvider(widget.trackId));
    final track = trackAsync.asData?.value;
    if (track == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Track')),
        body: trackAsync.isLoading
            ? const Center(child: CircularProgressIndicator())
            : const EmptyState(
                icon: Icons.music_off,
                title: 'Track not found',
              ),
      );
    }
    _sync(track);
    final lyrics = ref.watch(lyricsProvider(track.id)).asData?.value;
    final source = sourceMapFromJson(track.metadataSourceJson);
    final lyricsText = [
      if (lyrics?.syncedText != null && lyrics!.syncedText!.isNotEmpty)
        lyrics.syncedText!
      else if (lyrics?.plainText != null && lyrics!.plainText!.isNotEmpty)
        lyrics.plainText!
      else
        'No confident lyrics match. Search LRCLIB or paste lyrics.',
    ].first;

    return Scaffold(
      appBar: AppBar(
        title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: 'Re-run metadata',
            onPressed: () => _rerunMetadata(track),
            icon: const Icon(Icons.auto_fix_high),
          ),
          IconButton(
            tooltip: 'Save',
            onPressed: _saving ? null : () => _save(track),
            icon: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 120,
                  height: 120,
                  child: track.artworkPath != null &&
                          File(track.artworkPath!).existsSync()
                      ? Image.file(File(track.artworkPath!), fit: BoxFit.cover)
                      : ColoredBox(
                          color: Theme.of(
                            context,
                          ).colorScheme.surfaceContainerHighest,
                          child: const Icon(Icons.music_note, size: 48),
                        ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      track.artist,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(track.album),
                    const SizedBox(height: 6),
                    Text(
                      '${formatDuration(Duration(milliseconds: track.durationMs))} · ${track.lyricsState}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    if (track.sourceUrl != null)
                      TextButton.icon(
                        onPressed: () {
                          Clipboard.setData(
                            ClipboardData(text: track.sourceUrl!),
                          );
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Source URL copied'),
                            ),
                          );
                        },
                        icon: const Icon(Icons.link),
                        label: const Text('Copy source URL'),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          SectionCard(
            title: 'Fields',
            child: Column(
              children: [
                for (final field in _fields)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: TextField(
                      controller: _controller(field),
                      decoration: InputDecoration(
                        labelText: _label(field),
                        border: const OutlineInputBorder(),
                        isDense: true,
                        suffixIcon: source[field] == 'manual'
                            ? const Tooltip(
                                message: 'Manually edited',
                                child: Icon(Icons.edit, size: 16),
                              )
                            : null,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          SectionCard(
            title: 'Provenance',
            subtitle: 'Where each field came from',
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final entry in source.entries)
                  Chip(
                    label: Text('${entry.key}: ${entry.value}'),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
          ),
          SectionCard(
            title: 'Lyrics',
            subtitle: lyrics == null
                ? 'None stored'
                : 'LRCLIB match ${(lyrics.matchScore * 100).round()}%',
            trailing: PopupMenuButton<String>(
              onSelected: (value) {
                if (value == 'search') _searchLyrics(track);
                if (value == 'paste') _pasteLyrics(track);
              },
              itemBuilder: (context) => const [
                PopupMenuItem(value: 'search', child: Text('Search LRCLIB')),
                PopupMenuItem(value: 'paste', child: Text('Paste lyrics')),
              ],
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: SingleChildScrollView(
                child: SelectableText(lyricsText),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String _label(String field) => switch (field) {
    'trackNo' => 'Track number',
    'discNo' => 'Disc number',
    'albumArtist' => 'Album artist',
    'mbid' => 'MusicBrainz ID',
    'isrc' => 'ISRC',
    _ => field[0].toUpperCase() + field.substring(1),
  };
}
