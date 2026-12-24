// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/sync/adb_bridge.dart';
import '../../core/sync/sync_protocol.dart';

/// Holds the sync server and its live progress events.
class SyncNotifier extends Notifier<int> {
  final _controller = StreamController<SyncTransferProgress>.broadcast();
  SyncServer? _server;

  SyncServer createServer() {
    final settings =
        ref.read(companionSettingsProvider).asData?.value;
    final root = settings?.libraryRoot ?? '';
    String label;
    if (root.startsWith('content://')) {
      final decoded = Uri.decodeComponent(root.split('/').last);
      label = decoded.contains(':') ? decoded.split(':').last : decoded;
    } else if (root.isEmpty) {
      label = 'Library';
    } else {
      label = root.split(Platform.pathSeparator).where((s) => s.isNotEmpty).last;
    }
    return SyncServer(
      fs: ref.watch(libraryFileSystemProvider),
      onProgress: _controller.add,
      onLog: (message) => ref.read(appLogProvider).write(message),
      rootLabel: label,
      onDestChanged: (dest) =>
          ref.read(settingsRepositoryProvider).set('syncDest', dest),
    );
  }

  Stream<SyncTransferProgress> get progress => _controller.stream;
  SyncServer? get server => _server;

  @override
  int build() {
    _server = createServer();
    // Restore the destination picked from the PC across restarts.
    ref.read(settingsRepositoryProvider).get('syncDest').then((dest) {
      if (dest != null && _server != null) {
        _server!.setDestination(dest);
      }
    });
    ref.onDispose(() {
      _controller.close();
      _server?.stop();
    });
    return 0;
  }

  Future<void> start() async {
    await _server?.start();
    state = state + 1;
  }

  Future<void> stop() async {
    await _server?.stop();
    state = state + 1;
  }
}

final adbBridgeProvider = Provider<AdbBridge>((ref) => AdbBridge());

final syncProvider = NotifierProvider<SyncNotifier, int>(SyncNotifier.new);

/// Storage breakdown shown in Settings diagnostics.
final storageInfoProvider = FutureProvider<Map<String, int>?>((ref) async {
  if (!Platform.isAndroid) {
    final executable = File(Platform.resolvedExecutable);
    return {
      'apkBytes': executable.existsSync() ? executable.lengthSync() : 0,
    };
  }
  return ref.read(safFolderProvider).storageInfo();
});
