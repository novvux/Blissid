// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/sync/adb_bridge.dart' show AdbPushException;
import '../../core/sync/sync_client.dart' show SyncTransferUpdate;
import '../../core/sync/sync_protocol.dart';
import '../common/widgets.dart';
import 'phone_folder_browser.dart';
import 'sync_provider.dart';

class SyncScreen extends ConsumerStatefulWidget {
  const SyncScreen({super.key});

  @override
  ConsumerState<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends ConsumerState<SyncScreen> {
  StreamSubscription<SyncTransferProgress>? _sub;
  Timer? _adbTimer;
  SyncTransferProgress? _current;
  SyncTransferUpdate? _sendUpdate;
  final _recent = <String, int>{};
  final _selected = <String>{};
  final _sent = <String>{};
  String? _sentDest;
  final _dest = TextEditingController(text: '/sdcard/Music');
  String? _error;
  String? _adbStatus;
  bool _adbReady = false;
  bool _sending = false;
  bool _autoChecked = false;
  bool _dragging = false;
  String? _addressCache;

  bool get _isDesktop => !Platform.isAndroid;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshAddress());
    final notifier = ref.read(syncProvider.notifier);
    _sub = notifier.progress.listen((progress) {
      if (!mounted) return;
      setState(() {
        _current = progress;
        if (progress.fraction >= 1) {
          _recent[progress.name] = progress.total;
        }
      });
    });
    if (_isDesktop) {
      unawaited(_loadSavedDest());
      unawaited(_checkAdb());
      _adbTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (!_adbReady && mounted) unawaited(_checkAdb());
      });
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _adbTimer?.cancel();
    _dest.dispose();
    super.dispose();
  }

  Future<void> _refreshAddress() async {
    for (final interface in await NetworkInterface.list()) {
      for (final addr in interface.addresses) {
        if (addr.type == InternetAddressType.IPv4 &&
            !addr.isLoopback &&
            !addr.isLinkLocal) {
          if (mounted) setState(() => _addressCache = addr.address);
          return;
        }
      }
    }
  }

  Future<void> _loadSavedDest() async {
    final saved = await ref.read(settingsRepositoryProvider).get('adbDest');
    if (!mounted) return;
    if (saved != null && saved.trim().isNotEmpty) {
      _dest.text = saved.trim();
    }
  }

  Future<void> _checkAdb() async {
    final result = await ref.read(adbBridgeProvider).status();
    if (!mounted) return;
    setState(() {
      _adbReady = result.ok;
      _adbStatus = result.message;
      _autoChecked = true;
    });
  }

  Future<void> _browsePhone() async {
    final selected = await showDialog<String>(
      context: context,
      builder: (_) => PhoneFolderBrowser(
        bridge: ref.read(adbBridgeProvider),
        initialPath: _dest.text.trim().isEmpty ? '/sdcard' : _dest.text.trim(),
      ),
    );
    if (selected == null || !mounted) return;
    setState(() {
      _dest.text = selected;
      _error = null;
    });
    await ref.read(settingsRepositoryProvider).set('adbDest', selected);
  }

  Future<void> _addFiles() async {
    final paths = await ref.read(folderPickerProvider).pickFilesAsLocalPaths();
    if (paths.isEmpty) return;
    setState(() {
      _selected.addAll(paths);
      _sent.clear();
      _sentDest = null;
    });
  }

  Future<void> _addFolders() async {
    final paths = await ref.read(folderPickerProvider).pickDirectories();
    if (paths.isEmpty) return;
    setState(() {
      _selected.addAll(paths);
      _sent.clear();
      _sentDest = null;
    });
  }

  void _onDrop(DropDoneDetails details) {
    if (!mounted) return;
    final paths = [
      for (final item in details.files)
        if (item.path.isNotEmpty &&
            FileSystemEntity.typeSync(item.path) !=
                FileSystemEntityType.notFound)
          item.path,
    ];
    setState(() {
      _dragging = false;
      if (!_sending && paths.isNotEmpty) {
        _selected.addAll(paths);
        _sent.clear();
        _sentDest = null;
      }
    });
  }

  Future<void> _send() async {
    if (_selected.isEmpty) return;
    final target = _dest.text.trim();
    if (_sentDest != target) {
      _sent.clear();
      _sentDest = target;
    }
    setState(() {
      _sending = true;
      _error = null;
      _sendUpdate = null;
    });
    try {
      final summary = await ref
          .read(adbBridgeProvider)
          .pushPaths(
            localPaths: _selected.toList(),
            remoteDir: target,
            skipRelativePaths: _sent,
            onProgress: (update) {
              if (mounted) setState(() => _sendUpdate = update);
            },
          );
      await ref
          .read(settingsRepositoryProvider)
          .set('adbDest', summary.remoteDir);
      if (mounted) {
        final total = _sent.length + summary.files.length;
        setState(() {
          _dest.text = summary.remoteDir;
          _selected.clear();
          _sent.clear();
          _sentDest = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              total == 0
                  ? 'Nothing new to send to ${summary.remoteDir}'
                  : 'Sent $total ${total == 1 ? 'file' : 'files'} '
                        'to ${summary.remoteDir}',
            ),
          ),
        );
      }
    } on AdbPushException catch (error) {
      if (mounted) {
        setState(() {
          _sent.addAll(error.pushed.map((file) => file.relativePath));
          final sent = _sent.isEmpty
              ? ''
              : '\n${_sent.length} ${_sent.length == 1 ? 'file' : 'files'} '
                    'already sent; Send resumes from the failed file.';
          _error = '${friendlyError(error)}$sent';
        });
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = friendlyError(error));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _start() async {
    setState(() => _error = null);
    unawaited(_refreshAddress());
    try {
      await ref.read(syncProvider.notifier).start();
    } on Object catch (error) {
      if (mounted) setState(() => _error = friendlyError(error));
    }
  }

  Future<void> _stop() async {
    await ref.read(syncProvider.notifier).stop();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(syncProvider);
    final server = ref.read(syncProvider.notifier).server;
    final settings = ref.watch(companionSettingsProvider).asData?.value;
    final ready = settings != null && settings.libraryRoot.isNotEmpty;
    final running = server?.isRunning ?? false;
    final address = _addressCache;
    final command = address == null
        ? 'adb forward tcp:47821 tcp:47821\n'
              'fvm dart run tool/sync_cli.dart --host 127.0.0.1 push /path/to/music'
        : 'fvm dart run tool/sync_cli.dart --host $address push /path/to/music';

    return Scaffold(
      appBar: AppBar(title: const Text('Sync')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          if (_isDesktop) ...[
            SectionCard(
              title: 'Destination on phone',
              subtitle: 'Pick any folder on the phone. Nothing has to be opened there.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _dest,
                    enabled: !_sending,
                    decoration: const InputDecoration(
                      labelText: 'Folder on phone',
                      hintText: '/sdcard/Music/Blissid',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: _adbReady && !_sending ? _browsePhone : null,
                        icon: const Icon(Icons.folder_open_outlined),
                        label: const Text('Browse phone'),
                      ),
                      const SizedBox(width: 8),
                      TextButton.icon(
                        onPressed: _checkAdb,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Refresh'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            DropTarget(
              enable: !_sending,
              onDragEntered: (_) => setState(() => _dragging = true),
              onDragExited: (_) => setState(() => _dragging = false),
              onDragDone: _onDrop,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: _dragging
                        ? Theme.of(context).colorScheme.primary
                        : Colors.transparent,
                    width: 2,
                  ),
                ),
                child: SectionCard(
                  title: 'Send files to your phone',
                  subtitle:
                      'Pushes straight over USB with adb. The phone app can stay closed. '
                      'Drag files or folders here, or pick them below.',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(
                            _adbReady ? Icons.usb : Icons.usb_off,
                            color: _adbReady
                                ? Theme.of(context).colorScheme.primary
                                : Theme.of(context).colorScheme.error,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _autoChecked
                                  ? (_adbStatus ?? 'Checking for a phone…')
                                  : 'Checking for a phone…',
                            ),
                          ),
                          IconButton(
                            tooltip: 'Check again',
                            onPressed: _checkAdb,
                            icon: const Icon(Icons.refresh),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: _sending ? null : _addFiles,
                            icon: const Icon(Icons.add),
                            label: const Text('Add files'),
                          ),
                          FilledButton.tonalIcon(
                            onPressed: _sending ? null : _addFolders,
                            icon: const Icon(Icons.folder_open),
                            label: const Text('Add folder'),
                          ),
                          if (_selected.isNotEmpty)
                            OutlinedButton.icon(
                              onPressed: _sending
                                  ? null
                                  : () => setState(() {
                                      _selected.clear();
                                      _sent.clear();
                                      _sentDest = null;
                                    }),
                              icon: const Icon(Icons.clear_all),
                              label: const Text('Clear'),
                            ),
                        ],
                      ),
                      if (_selected.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 220),
                          child: ListView.builder(
                            shrinkWrap: true,
                            itemCount: _selected.length,
                            itemBuilder: (context, index) {
                              final path = _selected.elementAt(index);
                              final name = path
                                  .split(Platform.pathSeparator)
                                  .last;
                              final size = _itemSize(path);
                              return ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(Icons.audio_file_outlined),
                                title: Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(formatBytes(size)),
                                trailing: IconButton(
                                  icon: const Icon(Icons.close, size: 18),
                                  onPressed: _sending
                                      ? null
                                      : () => setState(() {
                                          _selected.remove(path);
                                          _sent.clear();
                                          _sentDest = null;
                                        }),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        onPressed: _selected.isEmpty || _sending || !_adbReady
                            ? null
                            : _send,
                        icon: _sending
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.send),
                        label: Text(
                          _sending
                              ? 'Sending…'
                              : 'Send ${_selected.length} ${_selected.length == 1 ? 'item' : 'items'}',
                        ),
                      ),
                      if (_sendUpdate != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          '${_sendUpdate!.fileIndex}/${_sendUpdate!.fileCount}: '
                          '${_sendUpdate!.name}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        LinearProgressIndicator(
                          value: _sendUpdate!.fraction,
                          minHeight: 8,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          [
                            formatBytes(_sendUpdate!.totalTransferred),
                            '/',
                            formatBytes(_sendUpdate!.totalBytes),
                            if (_sendUpdate!.speedBytesPerSec > 0)
                              formatSpeed(_sendUpdate!.speedBytesPerSec),
                            if (_sendUpdate!.etaSeconds != null)
                              'ETA ${formatEta(_sendUpdate!.etaSeconds)}',
                          ].join(' · '),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            SectionCard(
              title: 'Receive on this PC',
              subtitle: 'Let a phone push files here, or use the CLI.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!ready)
                    const Text('Choose a library folder in Settings first.')
                  else ...[
                    Text(
                      running
                          ? 'Listening on ${address ?? '0.0.0.0'}:${server!.port}'
                          : 'Receiver is stopped',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    SelectableText(
                      command,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: running ? _stop : _start,
                      icon: Icon(running ? Icons.stop : Icons.play_arrow),
                      label: Text(running ? 'Stop receiver' : 'Start receiver'),
                    ),
                  ],
                ],
              ),
            ),
          ] else ...[
            SectionCard(
              title: 'Transfer files from your PC',
              subtitle: 'Direct local transfer. No cloud, no USB cable.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!ready)
                    const Text('Choose a library folder in Settings first.')
                  else ...[
                    Text(
                      running
                          ? address == null
                                ? 'Listening on port ${server!.port} (USB)'
                                : 'Listening on $address:${server!.port}'
                          : 'Server is stopped',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    if (running)
                      SelectableText(
                        command,
                        style: Theme.of(context).textTheme.bodySmall,
                      )
                    else
                      Text(
                        'Start syncing to get the PC command.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    const SizedBox(height: 4),
                    Text(
                      address == null
                          ? 'Connect by USB and run the adb forward command above, or join the same Wi-Fi.'
                          : 'Keep both devices on the same Wi-Fi or USB tether.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        FilledButton.icon(
                          onPressed: running ? _stop : _start,
                          icon: Icon(running ? Icons.stop : Icons.play_arrow),
                          label: Text(running ? 'Stop' : 'Start sync'),
                        ),
                        if (running) ...[
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: () {
                              Clipboard.setData(
                                ClipboardData(
                                  text: address == null
                                      ? 'adb forward tcp:47821 tcp:47821 && '
                                            'fvm dart run tool/sync_cli.dart --host 127.0.0.1 push /path/to/music'
                                      : command,
                                ),
                              );
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('Command copied')),
                              );
                            },
                            icon: const Icon(Icons.copy),
                            label: const Text('Copy command'),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            ErrorText(_error!),
          ],
          if (_current != null)
            SectionCard(
              title: 'Receiving ${_current!.name}',
              subtitle:
                  '${formatBytes(_current!.transferred)} / ${formatBytes(_current!.total)}',
              child: LinearProgressIndicator(
                value: _current!.fraction,
                minHeight: 8,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          SectionCard(
            title: 'Library files',
            subtitle: _recent.isEmpty
                ? 'No files received this session'
                : '${_recent.length} files received',
            child: _recent.isEmpty
                ? const Text('Files pushed from your PC appear here.')
                : Column(
                    children: [
                      for (final entry in _recent.entries.take(50))
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.audio_file_outlined),
                          title: Text(
                            entry.key,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Text(formatBytes(entry.value)),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  static int _itemSize(String path) {
    final entity = FileSystemEntity.typeSync(path);
    if (entity == FileSystemEntityType.file) {
      return File(path).statSync().size;
    }
    if (entity == FileSystemEntityType.directory) {
      var total = 0;
      for (final entry in Directory(path).listSync(recursive: true)) {
        if (entry is File) total += entry.statSync().size;
      }
      return total;
    }
    return 0;
  }
}

String formatBytes(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unit]}';
}
