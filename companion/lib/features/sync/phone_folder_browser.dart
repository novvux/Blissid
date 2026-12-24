// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/sync/adb_bridge.dart';
import '../common/widgets.dart';

/// Modal browser for choosing an absolute folder on an adb-connected phone.
/// Opens [initialPath] and returns the selected path, or null on cancel.
class PhoneFolderBrowser extends StatefulWidget {
  const PhoneFolderBrowser({
    super.key,
    required this.bridge,
    required this.initialPath,
  });

  final AdbBridge bridge;
  final String initialPath;

  @override
  State<PhoneFolderBrowser> createState() => _PhoneFolderBrowserState();
}

class _PhoneFolderBrowserState extends State<PhoneFolderBrowser> {
  static const _shortcuts = [
    '/sdcard',
    '/sdcard/Music',
    '/sdcard/Download',
    '/sdcard/Documents',
    '/storage/emulated/0',
  ];

  final _path = TextEditingController();
  List<String> _directories = const [];
  String _current = '/sdcard';
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    var initial = '/sdcard';
    try {
      initial = AdbBridge.normalizeRemotePath(widget.initialPath);
    } on AdbException {
      // Fall back to shared storage when the saved path is unusable.
    }
    _path.text = initial;
    unawaited(_load(initial));
  }

  @override
  void dispose() {
    _path.dispose();
    super.dispose();
  }

  Future<void> _load(String path) async {
    final String clean;
    try {
      clean = AdbBridge.normalizeRemotePath(path);
    } on AdbException catch (error) {
      setState(() {
        _error = error.message;
        _loading = false;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _path.text = clean;
    });
    try {
      final listing = await widget.bridge.listRemote(clean);
      if (!mounted) return;
      setState(() {
        _current = listing.path;
        _path.text = listing.path;
        _directories = listing.directories;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _current = clean;
        _directories = const [];
        _error = friendlyError(error);
        _loading = false;
      });
    }
  }

  void _goUp() {
    if (_current == '/') return;
    final index = _current.lastIndexOf('/');
    final parent = index <= 0 ? '/' : _current.substring(0, index);
    unawaited(_load(parent));
  }

  void _useTypedPath() {
    try {
      final selected = AdbBridge.normalizeRemotePath(_path.text);
      Navigator.of(context).pop(selected);
    } on AdbException catch (error) {
      setState(() => _error = error.message);
    }
  }

  Future<void> _createFolder() async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => const _NewFolderDialog(),
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    try {
      final target = AdbBridge.joinRemote(_current, name.trim());
      await widget.bridge.createRemoteDirectory(target);
      if (!mounted) return;
      await _load(target);
    } on Object catch (error) {
      if (mounted) setState(() => _error = friendlyError(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final contentHeight = (MediaQuery.sizeOf(context).height - 260)
        .clamp(220.0, 460.0)
        .toDouble();
    return AlertDialog(
      title: const Text('Choose folder on phone'),
      content: SizedBox(
        width: 460,
        height: contentHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _path,
                    decoration: const InputDecoration(
                      labelText: 'Phone folder',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: _load,
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Open path',
                  onPressed: _loading ? null : () => _load(_path.text),
                  icon: const Icon(Icons.arrow_forward),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final shortcut in _shortcuts) ...[
                    ActionChip(
                      label: Text(shortcut),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onPressed: _loading ? null : () => _load(shortcut),
                    ),
                    const SizedBox(width: 6),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                IconButton(
                  tooltip: 'Up',
                  onPressed: _current == '/' || _loading ? null : _goUp,
                  icon: const Icon(Icons.arrow_upward),
                ),
                IconButton(
                  tooltip: 'Refresh',
                  onPressed: _loading ? null : () => _load(_current),
                  icon: const Icon(Icons.refresh),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: _loading ? null : _createFolder,
                  icon: const Icon(Icons.create_new_folder_outlined),
                  label: const Text('New folder'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Expanded(child: _buildBody(context)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _useTypedPath,
          child: const Text('Use this folder'),
        ),
      ],
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ErrorText(_error!),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () => _load(_path.text),
              icon: const Icon(Icons.refresh),
              label: const Text('Try again'),
            ),
          ],
        ),
      );
    }
    if (_directories.isEmpty) {
      return Center(
        child: Text(
          'No subfolders in $_current',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
    }
    return ListView.builder(
      itemCount: _directories.length,
      itemBuilder: (context, index) {
        final name = _directories[index];
        return ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.folder_outlined),
          title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _load(AdbBridge.joinRemote(_current, name)),
        );
      },
    );
  }
}

class _NewFolderDialog extends StatefulWidget {
  const _NewFolderDialog();

  @override
  State<_NewFolderDialog> createState() => _NewFolderDialogState();
}

class _NewFolderDialogState extends State<_NewFolderDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.of(context).pop(_controller.text.trim());

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New folder'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(
          labelText: 'Folder name',
          hintText: 'Blissid',
          border: OutlineInputBorder(),
          isDense: true,
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Create')),
      ],
    );
  }
}
