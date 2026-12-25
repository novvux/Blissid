// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider/path_provider.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/library/path_template.dart';
import '../../core/settings/companion_settings.dart';
import '../../core/yandex/yandex_config.dart';
import '../../core/youtube/android_tools.dart';
import '../sync/sync_provider.dart';
import '../common/widgets.dart';
import '../sync/sync_screen.dart' show formatBytes;

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _template = TextEditingController();
  final _quality = TextEditingController();
  final _proxy = TextEditingController();
  final _cookies = TextEditingController();
  final _cookiesFromBrowser = TextEditingController();
  final _userAgent = TextEditingController();
  final _yandexToken = TextEditingController();
  final _yandexDownloader = TextEditingController();
  String _root = '';
  bool _useDirectoryLayout = false;
  String _format = 'opus';
  int _concurrency = 1;
  bool _lyrics = true;
  bool _keepInfoJson = true;
  bool _loaded = false;
  bool _dirty = false;
  Timer? _autosave;
  AndroidToolStatus? _toolStatus;
  String? _toolBusy;
  double? _toolProgress;
  String? _toolError;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) {
      unawaited(_refreshTools());
    }
  }

  Future<void> _refreshTools() async {
    try {
      final status = await ref.read(androidToolsProvider).status();
      if (mounted) {
        setState(() {
          _toolStatus = status;
          _toolError = null;
        });
      }
    } on Object catch (error) {
      if (mounted) setState(() => _toolError = friendlyError(error));
    }
  }

  Future<void> _downloadTool(ToolKind kind) async {
    if (_toolBusy != null) return;
    setState(() {
      _toolBusy = kind.name;
      _toolProgress = 0;
      _toolError = null;
    });
    try {
      final status = await ref
          .read(androidToolsProvider)
          .download(
            kind,
            proxy: _proxy.text.trim(),
            onProgress: (fraction) {
              if (mounted) setState(() => _toolProgress = fraction);
            },
          );
      if (!mounted) return;
      setState(() {
        _toolStatus = status;
        _toolBusy = null;
        _toolProgress = null;
      });
      ref.invalidate(storageInfoProvider);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _toolError = friendlyError(error);
        _toolBusy = null;
        _toolProgress = null;
      });
    }
  }

  Future<void> _removeTool(ToolKind kind) async {
    if (_toolBusy != null) return;
    setState(() {
      _toolBusy = kind.name;
      _toolProgress = null;
      _toolError = null;
    });
    try {
      final status = await ref.read(androidToolsProvider).remove(kind);
      if (!mounted) return;
      setState(() {
        _toolStatus = status;
        _toolBusy = null;
      });
      ref.invalidate(storageInfoProvider);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _toolError = friendlyError(error);
        _toolBusy = null;
      });
    }
  }

  Widget _toolRow(
    BuildContext context,
    ToolKind kind, {
    required bool installed,
    required int bytes,
    String? version,
  }) {
    final busy = _toolBusy == kind.name;
    final anyBusy = _toolBusy != null;
    final canAct = _toolStatus != null && !anyBusy;
    final title = kind == ToolKind.python ? 'yt-dlp engine' : 'FFmpeg';
    final description = kind == ToolKind.python
        ? 'Required for YouTube and other supported sites on Android. '
              'Includes runtime updates.'
        : 'Needed for Opus, MP3 and FLAC output. M4A downloads work without it.';
    final details = installed
        ? 'Installed${version == null || version.isEmpty ? '' : ' · $version'}'
              ' · ${formatBytes(bytes)}'
        : kind.downloadSizeLabel;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(
              installed
                  ? Icons.check_circle_outline
                  : Icons.download_outlined,
              color: installed ? Theme.of(context).colorScheme.primary : null,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Theme.of(context).textTheme.titleSmall),
                  Text(details, style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
            if (installed)
              TextButton(
                onPressed: canAct ? () => _removeTool(kind) : null,
                child: const Text('Remove'),
              )
            else
              FilledButton.tonal(
                onPressed: canAct ? () => _downloadTool(kind) : null,
                child: Text(
                  busy
                      ? 'Downloading…'
                      : kind == ToolKind.python
                      ? 'Download yt-dlp'
                      : 'Download FFmpeg',
                ),
              ),
          ],
        ),
        if (busy && _toolProgress != null) ...[
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: _toolProgress,
            minHeight: 6,
            borderRadius: BorderRadius.circular(3),
          ),
          const SizedBox(height: 2),
          Text(
            '${((_toolProgress ?? 0) * 100).toStringAsFixed(0)}%',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(description, style: Theme.of(context).textTheme.bodySmall),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _autosave?.cancel();
    if (_dirty) {
      // Leaving the screen must not drop an edit the user just made.
      unawaited(_save());
    }
    _template.dispose();
    _quality.dispose();
    _proxy.dispose();
    _cookies.dispose();
    _cookiesFromBrowser.dispose();
    _userAgent.dispose();
    _yandexToken.dispose();
    _yandexDownloader.dispose();
    super.dispose();
  }

  void _load(CompanionSettings settings) {
    if (_loaded) return;
    _loaded = true;
    _root = settings.libraryRoot;
    _useDirectoryLayout = settings.useDirectoryLayout;
    _template.text = settings.pathTemplate;
    _quality.text = settings.audioQuality;
    _proxy.text = settings.proxy;
    _cookies.text = settings.cookiesFile;
    _cookiesFromBrowser.text = settings.cookiesFromBrowser;
    _userAgent.text = settings.musicBrainzUserAgent;
    _yandexToken.text = settings.yandexToken;
    _yandexDownloader.text = settings.yandexDownloaderPath;
    _format = settings.audioFormat;
    _concurrency = settings.concurrency.clamp(1, 3);
    _lyrics = settings.lyricsEnabled;
    _keepInfoJson = settings.keepInfoJson;
  }

  void _markDirty() {
    _dirty = true;
    _autosave?.cancel();
    _autosave = Timer(const Duration(milliseconds: 350), () {
      unawaited(_save());
    });
  }

  Future<void> _save() async {
    final repository = ref.read(settingsRepositoryProvider);
    final current = await repository.load();
    final updated = current.copyWith(
      libraryRoot: _root,
      useDirectoryLayout: _useDirectoryLayout,
      pathTemplate: _template.text.trim().isEmpty
          ? PathTemplate.defaultTemplate
          : _template.text.trim(),
      audioFormat: _format,
      audioQuality: _quality.text.trim().isEmpty ? '0' : _quality.text.trim(),
      concurrency: _concurrency,
      proxy: _proxy.text.trim(),
      cookiesFile: _cookies.text.trim(),
      cookiesFromBrowser: _cookiesFromBrowser.text.trim(),
      musicBrainzUserAgent: _userAgent.text.trim().isEmpty
          ? const CompanionSettings().musicBrainzUserAgent
          : _userAgent.text.trim(),
      yandexToken: _yandexToken.text.trim(),
      yandexDownloaderPath: _yandexDownloader.text.trim(),
      lyricsEnabled: _lyrics,
      keepInfoJson: _keepInfoJson,
    );
    await repository.save(updated);
    _dirty = false;
    if (mounted) {
      ref.invalidate(companionSettingsProvider);
    }
  }

  Future<void> _clearCache() async {
    final support = ref.read(supportDirectoryProvider);
    for (final name in ['quarantine', 'artwork', 'cache']) {
      final directory = Directory('${support.path}/$name');
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    }
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Cache cleared')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final settingsAsync = ref.watch(companionSettingsProvider);
    final loaded = settingsAsync.asData?.value;
    // Wait for the real settings before filling the controllers: marking the
    // form loaded from the empty fallback would discard the saved values.
    if (loaded != null) _load(loaded);
    final toolVersions = ref.watch(toolVersionsProvider);
    final storage = ref.watch(storageInfoProvider).asData?.value;
    final templateError =
        PathTemplate(_template.text).unknownFields().isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        actions: [
          TextButton.icon(
            onPressed: () => context.go('/sync'),
            icon: const Icon(Icons.swap_horiz),
            label: const Text('Sync'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          SectionCard(
            title: 'Library location',
            subtitle: _root.isEmpty ? 'Not set' : _root,
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _root.isEmpty
                            ? 'Choose where finished tracks and synced files are written.'
                            : _root,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (_root.startsWith('/storage/emulated/0/Android/data/') ||
                          _root.startsWith('/sdcard/Android/data/'))
                        Text(
                          'App-private folder (hidden from other music apps). Pick a SAF folder like Music for a visible library.',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () async {
                        final path = await ref
                            .read(folderPickerProvider)
                            .pickDirectory(
                              initialDirectory: _root.isEmpty ? null : _root,
                            );
                        if (path != null) {
                          setState(() => _root = path);
                          _markDirty();
                        }
                      },
                      icon: const Icon(Icons.folder_open),
                      label: const Text('Choose'),
                    ),
                    if (Platform.isAndroid)
                      TextButton(
                        onPressed: () async {
                          final dir = await getExternalStorageDirectory();
                          if (dir == null) return;
                          final music = Directory('${dir.path}/Music')
                            ..createSync(recursive: true);
                          if (mounted) {
                            setState(() => _root = music.path);
                            _markDirty();
                          }
                        },
                        child: const Text('Use app folder'),
                      ),
                  ],
                ),
              ],
            ),
          ),
          SectionCard(
            title: 'Directory layout',
            subtitle: _useDirectoryLayout
                ? 'Subfolders by path template; subscriptions pull full '
                    'artist/channel discography.'
                : 'Audio files are dumped directly into the library folder; '
                    'subscriptions pull recent uploads only.',
            child: Column(
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Use directory layout & full discography'),
                  subtitle: const Text(
                    'Off: flat audio files. On: path template + full discography.',
                  ),
                  value: _useDirectoryLayout,
                  onChanged: (value) {
                    setState(() => _useDirectoryLayout = value);
                    _markDirty();
                  },
                ),
                TextField(
                  controller: _template,
                  enabled: _useDirectoryLayout,
                  onChanged: (_) {
                    setState(() {});
                    _markDirty();
                  },
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    errorText: _useDirectoryLayout && templateError
                        ? 'Unknown template field'
                        : null,
                    helperText:
                        'Fields: ${PathTemplate.knownFields.join(', ')}',
                  ),
                ),
              ],
            ),
          ),
          SectionCard(
            title: 'Download',
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: _format,
                        decoration: const InputDecoration(
                          labelText: 'Audio format',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: const [
                          DropdownMenuItem(value: 'opus', child: Text('Opus')),
                          DropdownMenuItem(value: 'm4a', child: Text('M4A')),
                          DropdownMenuItem(value: 'mp3', child: Text('MP3')),
                          DropdownMenuItem(value: 'flac', child: Text('FLAC')),
                        ],
                        onChanged: (value) {
                          if (value != null) {
                            setState(() => _format = value);
                            _markDirty();
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 120,
                      child: TextField(
                        controller: _quality,
                  onChanged: (_) => _markDirty(),
                        decoration: const InputDecoration(
                          labelText: 'Quality',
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
                    const Text('Concurrent downloads'),
                    Expanded(
                      child: Slider(
                        value: _concurrency.toDouble(),
                        min: 1,
                        max: 3,
                        divisions: 2,
                        label: '$_concurrency',
                        onChanged: (value) {
                          setState(() => _concurrency = value.round());
                          _markDirty();
                        },
                      ),
                    ),
                    Text('$_concurrency'),
                  ],
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Fetch lyrics by default'),
                  value: _lyrics,
                  onChanged: (value) {
                    setState(() => _lyrics = value);
                    _markDirty();
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Keep yt-dlp info JSON sidecars'),
                  value: _keepInfoJson,
                  onChanged: (value) {
                    setState(() => _keepInfoJson = value);
                    _markDirty();
                  },
                ),
              ],
            ),
          ),
          SectionCard(
            title: 'Network',
            child: Column(
              children: [
                TextField(
                  controller: _proxy,
                  onChanged: (_) => _markDirty(),
                  decoration: const InputDecoration(
                    labelText: 'Proxy (e.g. http://127.0.0.1:8080)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _cookies,
                  onChanged: (_) => _markDirty(),
                  decoration: const InputDecoration(
                    labelText: 'Cookies file',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                if (!Platform.isAndroid) ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: _cookiesFromBrowser,
                  onChanged: (_) => _markDirty(),
                    decoration: const InputDecoration(
                      labelText: 'Cookies from browser (desktop only)',
                      hintText: 'firefox, chrome, chromium…',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                TextField(
                  controller: _userAgent,
                  onChanged: (_) => _markDirty(),
                  decoration: const InputDecoration(
                    labelText: 'MusicBrainz User-Agent',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ],
            ),
          ),
          if (yandexMusicSupported)
            SectionCard(
              title: 'Yandex Music',
              subtitle:
                  'Requires the external yandex_music_downloader binary on '
                  'Linux. Token stays in the local database and is never printed. '
                  'Used for Yandex Music links and artist subscriptions.',
              child: Column(
                children: [
                  TextField(
                    controller: _yandexToken,
                    obscureText: true,
                    onChanged: (_) => _markDirty(),
                    decoration: const InputDecoration(
                      labelText: 'Yandex Music OAuth token',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _yandexDownloader,
                    onChanged: (_) => _markDirty(),
                    decoration: const InputDecoration(
                      labelText: 'yandex_music_downloader path (optional)',
                      hintText: 'empty = PATH or ~/.local/bin',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
          if (Platform.isAndroid)
            SectionCard(
              title: 'Optional engines',
              subtitle:
                  'Not bundled in the APK to keep the app small. '
                  'Download only what you need.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_toolStatus == null && _toolBusy == null)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 8),
                      child: LinearProgressIndicator(minHeight: 4),
                    ),
                  _toolRow(
                    context,
                    ToolKind.python,
                    installed: _toolStatus?.pythonInstalled ?? false,
                    bytes: _toolStatus?.pythonBytes ?? 0,
                    version: _toolStatus?.ytdlpVersion,
                  ),
                  const Divider(height: 20),
                  _toolRow(
                    context,
                    ToolKind.ffmpeg,
                    installed: _toolStatus?.ffmpegInstalled ?? false,
                    bytes: _toolStatus?.ffmpegBytes ?? 0,
                  ),
                  if (_toolError != null) ...[
                    const SizedBox(height: 10),
                    ErrorText(_toolError!),
                  ],
                ],
              ),
            ),
          SectionCard(
            title: 'Diagnostics',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  Platform.isAndroid
                      ? _toolStatus == null
                            ? 'Checking optional engines…'
                            : 'yt-dlp: ${_toolStatus!.pythonInstalled ? (_toolStatus!.ytdlpVersion ?? 'installed') : 'not installed'}\nffmpeg: ${_toolStatus!.ffmpegInstalled ? 'installed' : 'not installed'}'
                      : toolVersions.asData?.value == null
                      ? 'Checking external tools…'
                      : [
                          toolVersions.asData!.value.ytDlp,
                          toolVersions.asData!.value.ffmpeg,
                        ].join('\n'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (storage != null) ...[
                  const SizedBox(height: 8),
                  Text('Storage used by companion:', style: Theme.of(context).textTheme.titleSmall),
                  Text(
                    [
                      'App APK: ${formatBytes(storage['apkBytes'] ?? 0)}',
                      if ((storage['engineBytes'] ?? 0) > 0)
                        'Optional engines on disk: ${formatBytes(storage['engineBytes']!)}',
                      if ((storage['libraryBytes'] ?? 0) > 0)
                        'Files in app folder: ${formatBytes(storage['libraryBytes']!)}',
                    ].join('\n'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 4),
                Text(
                  'Diagnostics are written to the rotating log automatically.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _clearCache,
                      icon: const Icon(Icons.delete_sweep_outlined),
                      label: const Text('Clear cache'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
