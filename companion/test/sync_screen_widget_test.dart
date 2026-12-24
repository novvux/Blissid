// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/app/app.dart';
import 'package:blissid_companion/app/providers.dart';
import 'package:blissid_companion/core/db/app_database.dart';
import 'package:blissid_companion/core/settings/companion_settings.dart';
import 'package:blissid_companion/core/sync/adb_bridge.dart';
import 'package:blissid_companion/core/sync/sync_client.dart';
import 'package:blissid_companion/core/sync/sync_protocol.dart';
import 'package:blissid_companion/core/util/http_client.dart';
import 'package:blissid_companion/features/sync/sync_provider.dart';
import 'package:blissid_companion/platform/folder_picker.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fakes.dart';

void main() {
  testWidgets('desktop Sync tab shows automatic adb status and send controls', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final support = Directory(
      '${Directory.systemTemp.path}/blissid_sync_ui_${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    addTearDown(() {
      try {
        support.deleteSync(recursive: true);
      } on FileSystemException {
        // Best effort.
      }
    });
    final settingsRepo = SettingsRepository(db);
    await settingsRepo.save(const CompanionSettings(libraryRoot: 'unused'));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          supportDirectoryProvider.overrideWithValue(support),
          rustCoreProvider.overrideWithValue(FakeRustCore()),
          appLogProvider.overrideWithValue(SilentAppLog(support)),
          syncProvider.overrideWith(FakeSyncNotifier.new),
          adbBridgeProvider.overrideWithValue(FakeAdbBridge()),
          httpClientProvider.overrideWithValue(
            ResilientHttpClient(
              MockClient((request) async => http.Response('no', 404)),
              maxAttempts: 1,
            ),
          ),
        ],
        child: const BlissidCompanionApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sync'));
    await tester.pumpAndSettle();

    expect(find.text('Send files to your phone'), findsOneWidget);
    expect(find.text('Add files'), findsOneWidget);
    expect(find.text('Add folder'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Send 0 items'), findsOneWidget);
    expect(find.text('Receive on this PC'), findsOneWidget);
    await tester.ensureVisible(find.text('Start receiver'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start receiver'));
    await tester.pumpAndSettle();
    expect(find.text('Stop receiver'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('desktop Sync tab picks a phone folder and pushes files via adb', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final support = Directory(
      '${Directory.systemTemp.path}/blissid_sync_ui_${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    final source = Directory(
      '${Directory.systemTemp.path}/blissid_sync_src_${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    addTearDown(() {
      for (final dir in [support, source]) {
        try {
          dir.deleteSync(recursive: true);
        } on FileSystemException {
          // Best effort.
        }
      }
    });
    final song = File('${source.path}/song.opus')
      ..writeAsBytesSync([1, 2, 3, 4]);
    final settingsRepo = SettingsRepository(db);
    await settingsRepo.save(const CompanionSettings(libraryRoot: 'unused'));
    await settingsRepo.set('adbDest', '/sdcard');

    final bridge = FakeAdbBridge();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          supportDirectoryProvider.overrideWithValue(support),
          rustCoreProvider.overrideWithValue(FakeRustCore()),
          appLogProvider.overrideWithValue(SilentAppLog(support)),
          syncProvider.overrideWith(FakeSyncNotifier.new),
          adbBridgeProvider.overrideWithValue(bridge),
          folderPickerProvider.overrideWithValue(FakeFolderPicker([song.path])),
          httpClientProvider.overrideWithValue(
            ResilientHttpClient(
              MockClient((request) async => http.Response('no', 404)),
              maxAttempts: 1,
            ),
          ),
        ],
        child: const BlissidCompanionApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sync'));
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '/sdcard',
    );

    await tester.tap(find.text('Browse phone'));
    await tester.pumpAndSettle();
    expect(find.text('Choose folder on phone'), findsOneWidget);
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Music'), findsOneWidget);

    await tester.tap(find.text('Music'));
    await tester.pumpAndSettle();
    expect(find.text('Blissid'), findsOneWidget);

    await tester.tap(find.text('Use this folder'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '/sdcard/Music',
    );
    expect(await settingsRepo.get('adbDest'), '/sdcard/Music');

    await tester.tap(find.text('Add files'));
    await tester.pumpAndSettle();
    expect(find.text('song.opus'), findsOneWidget);

    await tester.ensureVisible(find.text('Send 1 item'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send 1 item'));
    await tester.pumpAndSettle();
    expect(bridge.lastRemoteDir, '/sdcard/Music');
    expect(bridge.lastPushedPaths, [song.path]);
    expect(find.text('Sent 1 file to /sdcard/Music'), findsOneWidget);
    expect(find.text('song.opus'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Send 0 items'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets(
    'desktop Sync tab adds multiple picked folders and dropped folders',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final temp = Directory(
        '${Directory.systemTemp.path}/blissid_sync_drop_${DateTime.now().microsecondsSinceEpoch}',
      )..createSync(recursive: true);
      addTearDown(() {
        try {
          temp.deleteSync(recursive: true);
        } on FileSystemException {
          // Best effort.
        }
      });
      Directory first = Directory('${temp.path}/first')..createSync();
      Directory second = Directory('${temp.path}/second')..createSync();
      Directory dropped = Directory('${temp.path}/dropped')..createSync();
      File('${first.path}/a.opus').writeAsBytesSync([1]);
      File('${second.path}/b.opus').writeAsBytesSync([2, 3]);
      File('${dropped.path}/c.opus').writeAsBytesSync([4, 5, 6]);
      final support = Directory('${temp.path}/support')..createSync();
      final settingsRepo = SettingsRepository(db);
      await settingsRepo.save(const CompanionSettings(libraryRoot: 'unused'));

      final bridge = FakeAdbBridge();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            supportDirectoryProvider.overrideWithValue(support),
            rustCoreProvider.overrideWithValue(FakeRustCore()),
            appLogProvider.overrideWithValue(SilentAppLog(support)),
            syncProvider.overrideWith(FakeSyncNotifier.new),
            adbBridgeProvider.overrideWithValue(bridge),
            folderPickerProvider.overrideWithValue(
              FakeFolderPicker([], folders: [first.path, second.path]),
            ),
            httpClientProvider.overrideWithValue(
              ResilientHttpClient(
                MockClient((request) async => http.Response('no', 404)),
                maxAttempts: 1,
              ),
            ),
          ],
          child: const BlissidCompanionApp(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sync'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Add folder'));
      await tester.pumpAndSettle();
      expect(find.text('first'), findsOneWidget);
      expect(find.text('second'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Send 2 items'), findsOneWidget);

      final dropTarget = find.byType(DropTarget);
      await tester.ensureVisible(dropTarget);
      await tester.pumpAndSettle();
      final center = tester.getCenter(dropTarget);
      final uriList = Uri.file(dropped.path).toString();
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'desktop_drop',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('performOperation_linux', [
            uriList,
            [center.dx, center.dy],
          ]),
        ),
        (_) {},
      );
      await tester.pumpAndSettle();
      expect(find.text('dropped'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Send 3 items'), findsOneWidget);

      await tester.ensureVisible(find.text('Send 3 items'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send 3 items'));
      await tester.pumpAndSettle();
      expect(bridge.lastPushedPaths, [first.path, second.path, dropped.path]);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 1));
    },
  );

  testWidgets('desktop Sync tab resumes from the failed file on retry', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final temp = Directory(
      '${Directory.systemTemp.path}/blissid_sync_resume_${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    addTearDown(() {
      try {
        temp.deleteSync(recursive: true);
      } on FileSystemException {
        // Best effort.
      }
    });
    final first = File('${temp.path}/first.opus')..writeAsBytesSync([1, 2]);
    final second = File('${temp.path}/second.opus')..writeAsBytesSync([3, 4]);
    final support = Directory('${temp.path}/support')..createSync();
    final settingsRepo = SettingsRepository(db);
    await settingsRepo.save(const CompanionSettings(libraryRoot: 'unused'));

    final bridge = FakeAdbBridge()..failAfterFirst = true;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          supportDirectoryProvider.overrideWithValue(support),
          rustCoreProvider.overrideWithValue(FakeRustCore()),
          appLogProvider.overrideWithValue(SilentAppLog(support)),
          syncProvider.overrideWith(FakeSyncNotifier.new),
          adbBridgeProvider.overrideWithValue(bridge),
          folderPickerProvider.overrideWithValue(
            FakeFolderPicker([first.path, second.path]),
          ),
          httpClientProvider.overrideWithValue(
            ResilientHttpClient(
              MockClient((request) async => http.Response('no', 404)),
              maxAttempts: 1,
            ),
          ),
        ],
        child: const BlissidCompanionApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sync'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add files'));
    await tester.pumpAndSettle();
    expect(find.text('first.opus'), findsOneWidget);
    expect(find.text('second.opus'), findsOneWidget);

    await tester.ensureVisible(find.text('Send 2 items'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send 2 items'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('adb push failed for second.opus'),
      findsOneWidget,
    );
    expect(
      find.textContaining('1 file already sent; Send resumes'),
      findsOneWidget,
    );
    expect(find.text('first.opus'), findsOneWidget);
    expect(find.text('second.opus'), findsOneWidget);

    await tester.ensureVisible(find.text('Send 2 items'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send 2 items'));
    await tester.pumpAndSettle();
    expect(bridge.lastSkipRelativePaths, {'first.opus'});
    expect(find.text('Sent 2 files to /sdcard/Music'), findsOneWidget);
    expect(find.text('first.opus'), findsNothing);
    expect(find.text('second.opus'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  });
}

class FakeSyncNotifier extends SyncNotifier {
  final _fake = FakeSyncServer();

  @override
  SyncServer createServer() => _fake;
}

class FakeSyncServer extends SyncServer {
  FakeSyncServer() : super(fs: _NoopSink(), onProgress: null);

  bool _running = false;
  @override
  bool get isRunning => _running;
  @override
  int get port => 47821;
  @override
  Future<void> start({int port = SyncProtocol.defaultPort}) async {
    _running = true;
  }

  @override
  Future<void> stop() async {
    _running = false;
  }
}

class _NoopSink implements SyncFileSink {
  @override
  Future<bool> fileExists(String relativePath) async => false;
  @override
  Future<void> importFile(String localPath, String relativePath) async {}
}

class FakeFolderPicker extends FolderPicker {
  const FakeFolderPicker(this.files, {this.folders = const []});

  final List<String> files;
  final List<String> folders;

  @override
  Future<List<String>> pickFilesAsLocalPaths({
    List<XTypeGroup> groups = const [],
  }) async => files;

  @override
  Future<String?> pickDirectory({String? initialDirectory}) async =>
      folders.isEmpty ? (files.isEmpty ? null : files.first) : folders.first;

  @override
  Future<List<String>> pickDirectories({String? initialDirectory}) async =>
      folders;
}

class FakeAdbBridge extends AdbBridge {
  List<String>? lastPushedPaths;
  String? lastRemoteDir;
  Set<String>? lastSkipRelativePaths;
  bool failAfterFirst = false;
  bool _failed = false;

  @override
  Future<AdbDeviceStatus> status() async => const AdbDeviceStatus(
    ok: true,
    device: 'test-device',
    message: 'Connected via USB',
  );

  @override
  Future<AdbRemoteListing> listRemote(String path, {String? serial}) async {
    if (path == '/sdcard') {
      return const AdbRemoteListing(
        path: '/sdcard',
        directories: ['Download', 'Music'],
        files: [],
      );
    }
    if (path == '/sdcard/Music') {
      return const AdbRemoteListing(
        path: '/sdcard/Music',
        directories: ['Blissid'],
        files: [],
      );
    }
    return AdbRemoteListing(path: path, directories: const [], files: const []);
  }

  @override
  Future<AdbPushSummary> pushPaths({
    required List<String> localPaths,
    required String remoteDir,
    String? serial,
    Set<String> skipRelativePaths = const {},
    void Function(SyncTransferUpdate update)? onProgress,
  }) async {
    lastPushedPaths = localPaths;
    lastRemoteDir = remoteDir;
    lastSkipRelativePaths = Set.of(skipRelativePaths);
    final pending = [
      for (final path in localPaths)
        if (!skipRelativePaths.contains(path.split('/').last)) path,
    ];
    final files = <AdbPushedFile>[];
    var total = 0;
    var index = 0;
    for (final path in pending) {
      final name = path.split('/').last;
      final size = File(path).statSync().size;
      if (failAfterFirst && !_failed && index > 0) {
        _failed = true;
        throw AdbPushException(
          'adb push failed for $name: remote couldn\'t create file: '
          'Operation not permitted',
          pushed: files,
          failedPath: name,
        );
      }
      index++;
      total += size;
      files.add(AdbPushedFile(relativePath: name, bytes: size));
      onProgress?.call(
        SyncTransferUpdate(
          name: name,
          fileIndex: index,
          fileCount: pending.length,
          fileTransferred: size,
          fileTotal: size,
          totalTransferred: total,
          totalBytes: total,
          speedBytesPerSec: 0,
          etaSeconds: 0,
        ),
      );
    }
    return AdbPushSummary(
      remoteDir: remoteDir,
      files: files,
      totalBytes: total,
    );
  }
}
