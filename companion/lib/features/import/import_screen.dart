// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/settings/companion_settings.dart';
import '../../core/youtube/download_orchestrator.dart';
import '../../core/youtube/playlist_models.dart';
import '../../core/yandex/yandex_music_url.dart';
import '../../core/youtube/youtube_url.dart';
import '../common/widgets.dart';

class ImportScreen extends ConsumerStatefulWidget {
  const ImportScreen({super.key});

  @override
  ConsumerState<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends ConsumerState<ImportScreen> {
  final _url = TextEditingController();
  final _rangeStart = TextEditingController();
  final _rangeEnd = TextEditingController();
  final _cookies = TextEditingController();
  final _quality = TextEditingController(text: '0');

  PlaylistPreview? _preview;
  bool _resolving = false;
  bool _starting = false;
  String? _error;
  String _format = Platform.isAndroid ? 'm4a' : 'opus';
  bool _lyrics = true;
  bool _album = false;

  @override
  void dispose() {
    _url.dispose();
    _rangeStart.dispose();
    _rangeEnd.dispose();
    _cookies.dispose();
    _quality.dispose();
    super.dispose();
  }

  CompanionSettings get _settings =>
      ref.read(companionSettingsProvider).asData?.value ??
      const CompanionSettings();

  int? _range(TextEditingController controller) {
    final value = int.tryParse(controller.text.trim());
    return value == null ? null : (value < 1 ? 1 : value);
  }

  String get _cookiesPath =>
      _cookies.text.trim().isEmpty ? _settings.cookiesFile : _cookies.text.trim();

  Future<void> _resolve() async {
    final youtubeUrl = normalizePlaylistUrl(_url.text);
    final yandexRef = parseYandexMusicUrl(_url.text);
    if (youtubeUrl == null && yandexRef == null) {
      setState(() {
        _error =
            'Paste a YouTube playlist URL (list=…) or a Yandex Music '
            'album/track/artist/playlist URL.';
        _preview = null;
      });
      return;
    }
    setState(() {
      _resolving = true;
      _error = null;
    });
    try {
      final settings = _settings;
      final preview = await ref
          .read(importServiceProvider)
          .resolve(
            _url.text,
            playlistEnd: _range(_rangeEnd) ?? settings.playlistEnd,
            cookiesFile: _cookiesPath.isEmpty ? null : _cookiesPath,
            proxy: settings.proxy.isEmpty ? null : settings.proxy,
          );
      if (!mounted) return;
      final uploaders = preview.entries
          .where((e) => e.isAvailable)
          .map((e) => e.uploader)
          .whereType<String>()
          .toSet();
      setState(() {
        _preview = preview;
        _album = uploaders.length <= 1;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = friendlyError(error);
        _preview = null;
      });
    } finally {
      if (mounted) setState(() => _resolving = false);
    }
  }

  Future<int?> _freeBytes(String path) async {
    try {
      var probe = Directory(path);
      while (!probe.existsSync() && probe.parent.path != probe.path) {
        probe = probe.parent;
      }
      final target = probe.path;
      final result = Process.runSync('df', ['-k', target]);
      if (result.exitCode != 0) return null;
      final lines = (result.stdout as String).trim().split('\n');
      if (lines.length < 2) return null;
      final parts = lines.last.trim().split(RegExp(r'\s+'));
      if (parts.length < 4) return null;
      final kilobytes = int.tryParse(parts[3]);
      return kilobytes == null ? null : kilobytes * 1024;
    } on Object {
      return null;
    }
  }

  Future<void> _start() async {
    final preview = _preview;
    if (preview == null) return;
    final settings = _settings;
    if (settings.libraryRoot.isEmpty) {
      setState(
        () => _error = 'Choose a library folder in Settings before importing.',
      );
      return;
    }
    if (!Platform.isAndroid) {
      final free = await _freeBytes(settings.libraryRoot);
      if (free != null && free < 200 * 1024 * 1024) {
        setState(
          () => _error =
              'Less than 200 MB free in the library folder. Free some space and retry.',
        );
        return;
      }
    }
    if (Platform.isAndroid && _format != 'm4a') {
      final status = await ref.read(androidToolsProvider).status();
      if (!status.ffmpegInstalled) {
        setState(
          () => _error =
              '${_format.toUpperCase()} output needs the optional FFmpeg. '
              'Download it in Settings, or choose M4A.',
        );
        return;
      }
    }
    setState(() {
      _starting = true;
      _error = null;
    });
    try {
      final plan = ImportPlanOptions(
        settings: settings.copyWith(
          audioFormat: _format,
          audioQuality: _quality.text.trim().isEmpty
              ? '0'
              : _quality.text.trim(),
          lyricsEnabled: _lyrics,
          cookiesFile: _cookiesPath,
          cookiesFromBrowser: Platform.isAndroid
              ? ''
              : settings.cookiesFromBrowser,
          playlistEnd: _range(_rangeEnd),
        ),
        rangeStart: _range(_rangeStart),
        rangeEnd: _range(_rangeEnd),
        lyricsEnabled: _lyrics,
        treatAsAlbum: _album,
        preserveTags:
            parseYandexMusicUrl(preview.webpageUrl ?? '') != null,
      );
      final imports = ref.read(importServiceProvider);
      final playlistId = await imports.start(preview: preview, plan: plan);
      unawaited(imports.run(playlistId));
      if (mounted) context.go('/queue?playlistId=$playlistId');
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = friendlyError(error));
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(companionSettingsProvider).asData?.value;
    final preview = _preview;
    return Scaffold(
      appBar: AppBar(title: const Text('Import playlist')),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _url,
                    decoration: InputDecoration(
                      labelText: 'YouTube playlist or Yandex Music URL',
                      hintText: 'https://music.youtube.com/playlist?list=…',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        tooltip: 'Paste',
                        icon: const Icon(Icons.content_paste),
                        onPressed: () async {
                          final data = await Clipboard.getData(
                            Clipboard.kTextPlain,
                          );
                          if (data?.text != null) {
                            _url.text = data!.text!;
                          }
                        },
                      ),
                    ),
                    onSubmitted: (_) => _resolve(),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _resolving ? null : _resolve,
                          icon: _resolving
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.search),
                          label: Text(_resolving ? 'Resolving…' : 'Resolve'),
                        ),
                      ),
                      if (preview != null) ...[
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: () => setState(() {
                            _preview = null;
                            _error = null;
                          }),
                          child: const Text('Clear'),
                        ),
                      ],
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    ErrorText(_error!),
                  ],
                  if (settings != null && settings.libraryRoot.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        'No library folder configured yet.',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: preview == null
                  ? const EmptyState(
                      icon: Icons.playlist_add,
                      title: 'Paste a playlist to begin',
                      message:
                          'Resolve shows the item count and marks unavailable videos before anything downloads.',
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                      itemCount: preview.entries.length + 1,
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return _PreviewSummary(
                            preview: preview,
                            format: _format,
                            onFormat: (value) =>
                                setState(() => _format = value),
                            lyrics: _lyrics,
                            onLyrics: (value) =>
                                setState(() => _lyrics = value),
                            album: _album,
                            onAlbum: (value) => setState(() => _album = value),
                            quality: _quality,
                            rangeStart: _rangeStart,
                            rangeEnd: _rangeEnd,
                            cookies: _cookies,
                            starting: _starting,
                            onStart: _start,
                            pickCookies: () async {
                              final path = await ref
                                  .read(folderPickerProvider)
                                  .pickFileAsLocalPath(
                                    cacheDirectory: Directory(
                                      '${ref.read(supportDirectoryProvider).path}/cache',
                                    ),
                                  );
                              if (path != null) {
                                setState(() => _cookies.text = path);
                              }
                            },
                          );
                        }
                        final entry = preview.entries[index - 1];
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: CircleAvatar(
                            radius: 14,
                            child: Text('$index'),
                          ),
                          title: Text(
                            entry.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [
                              if (entry.uploader != null) entry.uploader!,
                              formatSeconds(entry.durationSec),
                              if (!entry.isAvailable)
                                'Unavailable: ${entry.availability}',
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: entry.isAvailable
                              ? const Icon(Icons.check_circle_outline, size: 18)
                              : Icon(
                                  Icons.error_outline,
                                  size: 18,
                                  color: Theme.of(context).colorScheme.error,
                                ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PreviewSummary extends StatelessWidget {
  const _PreviewSummary({
    required this.preview,
    required this.format,
    required this.onFormat,
    required this.lyrics,
    required this.onLyrics,
    required this.album,
    required this.onAlbum,
    required this.quality,
    required this.rangeStart,
    required this.rangeEnd,
    required this.cookies,
    required this.starting,
    required this.onStart,
    required this.pickCookies,
  });

  final PlaylistPreview preview;
  final String format;
  final ValueChanged<String> onFormat;
  final bool lyrics;
  final ValueChanged<bool> onLyrics;
  final bool album;
  final ValueChanged<bool> onAlbum;
  final TextEditingController quality;
  final TextEditingController rangeStart;
  final TextEditingController rangeEnd;
  final TextEditingController cookies;
  final bool starting;
  final VoidCallback onStart;
  final VoidCallback pickCookies;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      title: preview.title,
      subtitle: [
        if (preview.uploader != null) preview.uploader!,
        '${preview.entries.length} items',
        '${preview.unavailableCount} unavailable',
      ].join(' · '),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (preview.truncated)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'The playlist looks truncated. Use the range below or re-resolve with a higher limit.',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: rangeStart,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'From',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: rangeEnd,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'To',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: format,
                  decoration: const InputDecoration(
                    labelText: 'Audio format',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: const [
                    DropdownMenuItem(value: 'opus', child: Text('Opus')),
                    DropdownMenuItem(value: 'm4a', child: Text('M4A / AAC')),
                    DropdownMenuItem(value: 'mp3', child: Text('MP3')),
                    DropdownMenuItem(value: 'flac', child: Text('FLAC')),
                  ],
                  onChanged: (value) {
                    if (value != null) onFormat(value);
                  },
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 110,
                child: TextField(
                  controller: quality,
                  decoration: const InputDecoration(
                    labelText: 'Quality',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
          if (Platform.isAndroid)
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 4),
              child: Text(
                'M4A works out of the box. Opus, MP3 and FLAC need the '
                'optional FFmpeg from Settings.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Fetch lyrics'),
            subtitle: const Text('Only above the confidence threshold'),
            value: lyrics,
            onChanged: onLyrics,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Treat as an album'),
            subtitle: const Text('Use the playlist title as the album name'),
            value: album,
            onChanged: onAlbum,
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Cookies'),
            subtitle: Text(
              cookies.text.isEmpty ? 'None selected' : cookies.text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: cookies,
                      decoration: const InputDecoration(
                        labelText: 'Cookies file path',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    onPressed: pickCookies,
                    icon: const Icon(Icons.folder_open),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: starting || preview.availableCount == 0 ? null : onStart,
            icon: starting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.download),
            label: Text(
              starting
                  ? 'Starting…'
                  : 'Start import (${preview.availableCount} available)',
            ),
          ),
        ],
      ),
    );
  }
}
