// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/sync/adb_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('normalizes absolute phone paths and rejects traversal', () {
    expect(AdbBridge.normalizeRemotePath(' /sdcard//Music/ '), '/sdcard/Music');
    expect(AdbBridge.normalizeRemotePath('/'), '/');
    expect(
      AdbBridge.normalizeRemotePath('/sdcard/My Music'),
      '/sdcard/My Music',
    );
    expect(
      () => AdbBridge.normalizeRemotePath('sdcard/Music'),
      throwsA(isA<AdbException>()),
    );
    expect(
      () => AdbBridge.normalizeRemotePath('/sdcard/../data'),
      throwsA(isA<AdbException>()),
    );
    expect(
      () => AdbBridge.normalizeRemotePath(''),
      throwsA(isA<AdbException>()),
    );
  });

  test('joins remote paths and shell-quotes them safely', () {
    expect(
      AdbBridge.joinRemote('/sdcard', 'Music/Blissid'),
      '/sdcard/Music/Blissid',
    );
    expect(AdbBridge.joinRemote('/', 'foo'), '/foo');
    expect(AdbBridge.joinRemote('/sdcard', 'a b/c'), '/sdcard/a b/c');
    expect(
      () => AdbBridge.joinRemote('/sdcard', '../escape'),
      throwsA(isA<AdbException>()),
    );
    expect(AdbBridge.shellQuote('/sdcard/My Music'), "'/sdcard/My Music'");
    expect(AdbBridge.shellQuote("/sdcard/It's"), "'/sdcard/It'\\''s'");
  });

  test('lists phone folders through adb shell with quoting', () async {
    final runner = _FakeAdbRunner();
    final bridge = AdbBridge(run: runner.call);
    final listing = await bridge.listRemote('/sdcard/My Music');
    expect(listing.path, '/sdcard/My Music');
    expect(listing.directories, ['Download', 'Music']);
    expect(listing.files, ['notes.txt']);
    expect(runner.calls.last, [
      'adb',
      '-s',
      'SERIAL1',
      'shell',
      "ls -1p -- '/sdcard/My Music'",
    ]);
  });

  test('pushes files and folders with adb push and reports progress', () async {
    final source = Directory.systemTemp.createTempSync('blissid_adb_push');
    addTearDown(() => source.deleteSync(recursive: true));
    final song = File('${source.path}/song.opus')
      ..writeAsBytesSync(List<int>.generate(100, (i) => i));
    final album = Directory('${source.path}/album')..createSync();
    final cover = File('${album.path}/cover.jpg')..writeAsBytesSync([1, 2, 3]);

    final runner = _FakeAdbRunner();
    final bridge = AdbBridge(run: runner.call);
    final updates = <int>[];
    final summary = await bridge.pushPaths(
      localPaths: [song.path, album.path],
      remoteDir: '/sdcard/My Music/New',
      onProgress: (update) => updates.add(update.totalTransferred),
    );

    final mkdir = runner.calls.firstWhere(
      (call) => call.length > 4 && call[4].startsWith('mkdir '),
    );
    expect(mkdir, [
      'adb',
      '-s',
      'SERIAL1',
      'shell',
      "mkdir -p '/sdcard/My Music/New' '/sdcard/My Music/New/album'",
    ]);
    final pushes = runner.calls
        .where((call) => call.length > 3 && call[3] == 'push')
        .toList();
    expect(pushes, [
      [
        'adb',
        '-s',
        'SERIAL1',
        'push',
        song.path,
        '/sdcard/My Music/New/song.opus',
      ],
      [
        'adb',
        '-s',
        'SERIAL1',
        'push',
        cover.path,
        '/sdcard/My Music/New/album/cover.jpg',
      ],
    ]);
    expect(summary.remoteDir, '/sdcard/My Music/New');
    expect(summary.files.length, 2);
    expect(summary.totalBytes, 103);
    expect(updates.last, 103);
  });

  test('sanitizes phone-hostile characters in folder names', () async {
    final source = Directory.systemTemp.createTempSync('blissid_adb_sanitize');
    addTearDown(() => source.deleteSync(recursive: true));
    final album = Directory('${source.path}/2018 - источник - когда?')
      ..createSync();
    final cover = File('${album.path}/folder.jpg')..writeAsBytesSync([1, 2, 3]);

    final runner = _FakeAdbRunner();
    final bridge = AdbBridge(run: runner.call);
    final summary = await bridge.pushPaths(
      localPaths: [album.path],
      remoteDir: '/sdcard/Music/источник',
    );

    const expectedDir = '/sdcard/Music/источник/2018 - источник - когда_';
    final mkdir = runner.calls.firstWhere(
      (call) => call.length > 4 && call[4].startsWith('mkdir '),
    );
    expect(mkdir[4], contains(AdbBridge.shellQuote(expectedDir)));
    expect(runner.pushCalls, hasLength(1));
    expect(runner.pushCalls.single[3], cover.path);
    expect(runner.pushCalls.single[4], '$expectedDir/folder.jpg');
    expect(summary.files.map((file) => file.relativePath), [
      '2018 - источник - когда_/folder.jpg',
    ]);
  });

  test('surfaces adb push failures with the file name', () async {
    final source = Directory.systemTemp.createTempSync('blissid_adb_fail');
    addTearDown(() => source.deleteSync(recursive: true));
    final song = File('${source.path}/song.opus')..writeAsBytesSync([1, 2, 3]);

    final runner = _FakeAdbRunner(failPush: true);
    final bridge = AdbBridge(run: runner.call);
    await expectLater(
      bridge.pushPaths(localPaths: [song.path], remoteDir: '/sdcard/Music'),
      throwsA(
        isA<AdbException>().having(
          (error) => error.message,
          'message',
          contains('song.opus'),
        ),
      ),
    );
  });

  test('reports pushed files on failure and skips them on retry', () async {
    final source = Directory.systemTemp.createTempSync('blissid_adb_resume');
    addTearDown(() => source.deleteSync(recursive: true));
    final first = File('${source.path}/first.opus')..writeAsBytesSync([1, 2]);
    final second = File('${source.path}/second.opus')..writeAsBytesSync([3, 4]);

    final runner = _FakeAdbRunner(failPushMatching: 'second.opus');
    final bridge = AdbBridge(run: runner.call);
    AdbPushException? failure;
    try {
      await bridge.pushPaths(
        localPaths: [first.path, second.path],
        remoteDir: '/sdcard/Music',
      );
    } on AdbPushException catch (error) {
      failure = error;
    }
    expect(failure, isNotNull);
    expect(failure!.failedPath, 'second.opus');
    expect(failure.pushed.map((file) => file.relativePath), ['first.opus']);
    expect(failure.message, contains('second.opus'));
    expect(failure.message, contains('Operation not permitted'));

    runner.failPushMatching = null;
    final pushesBefore = runner.pushCalls.length;
    final summary = await bridge.pushPaths(
      localPaths: [first.path, second.path],
      remoteDir: '/sdcard/Music',
      skipRelativePaths: const {'first.opus'},
    );
    expect(summary.files.map((file) => file.relativePath), ['second.opus']);
    final retryPushes = runner.pushCalls.skip(pushesBefore).toList();
    expect(retryPushes, hasLength(1));
    expect(retryPushes.single[4], '/sdcard/Music/second.opus');
  });
}

class _FakeAdbRunner {
  _FakeAdbRunner({this.failPush = false, this.failPushMatching});

  final bool failPush;
  String? failPushMatching;
  final calls = <List<String>>[];
  final pushCalls = <List<String>>[];

  Future<ProcessResult> call(
    String executable,
    List<String> arguments, {
    Duration? timeout,
  }) async {
    calls.add([executable, ...arguments]);
    if (arguments.contains('version')) {
      return ProcessResult(0, 0, 'Android Debug Bridge version 1.0.41', '');
    }
    if (arguments.contains('devices')) {
      return ProcessResult(
        0,
        0,
        'List of devices attached\nSERIAL1\tdevice\n\n',
        '',
      );
    }
    if (arguments.length >= 4 && arguments[2] == 'shell') {
      final command = arguments[3];
      if (command.startsWith('ls ')) {
        return ProcessResult(0, 0, 'Download/\nMusic/\nnotes.txt\n', '');
      }
      if (command.startsWith('mkdir ')) {
        return ProcessResult(0, 0, '', '');
      }
    }
    if (arguments.length >= 3 && arguments[2] == 'push') {
      pushCalls.add(arguments);
      final matching =
          failPushMatching != null && arguments[4].contains(failPushMatching!);
      if (failPush || matching) {
        return ProcessResult(
          1,
          1,
          '',
          "adb: error: failed to copy: remote couldn't create file: Operation not permitted",
        );
      }
      return ProcessResult(0, 0, '1 file pushed', '');
    }
    return ProcessResult(0, 0, '', '');
  }
}
