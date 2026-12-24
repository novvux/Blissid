// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/app/app.dart';
import 'package:blissid_companion/app/providers.dart';
import 'package:blissid_companion/core/db/app_database.dart';
import 'package:blissid_companion/core/library/library_writer.dart';
import 'package:blissid_companion/core/settings/companion_settings.dart';
import 'package:blissid_companion/core/util/http_client.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';

void main() {
  testWidgets('import → preview → queue drives entries to done', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    // The in-memory database is released with the test isolate.
    final support = Directory(
      '${Directory.systemTemp.path}/blissid_widget_${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    addTearDown(() => support.deleteSync(recursive: true));
    final library = Directory('${support.path}/library')
      ..createSync(recursive: true);

    final backend = FakeDownloadBackend(fixturePreview);
    final rust = FakeRustCore();
    final libraryFs = MemoryLibraryFileSystem();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          supportDirectoryProvider.overrideWithValue(support),
          rustCoreProvider.overrideWithValue(rust),
          appLogProvider.overrideWithValue(SilentAppLog(support)),
          downloadBackendProvider.overrideWithValue(backend),
          libraryWriterProvider.overrideWithValue(
            LibraryWriter(fs: libraryFs),
          ),
          companionSettingsProvider.overrideWith(
            (ref) async => CompanionSettings(
              libraryRoot: library.path,
              lyricsEnabled: false,
              concurrency: 1,
            ),
          ),
          httpClientProvider.overrideWithValue(ImmediateHttpClient()),
        ],
        child: const BlissidCompanionApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byType(TextField).first,
      'https://www.youtube.com/playlist?list=PLFIXTURE',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Resolve'));
    await tester.pumpAndSettle();

    expect(find.text('Fixture Playlist'), findsOneWidget);
    expect(find.textContaining('3 items'), findsOneWidget);
    expect(find.textContaining('1 unavailable'), findsOneWidget);

    await tester.ensureVisible(find.textContaining('Start import'));
    await tester.pump();
    await tester.tap(find.textContaining('Start import'));
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    await tester.pumpAndSettle();

    expect(backend.downloads, 2);
    final entries = await db.select(db.playlistEntries).get();
    expect(entries.where((e) => e.state == 'done'), hasLength(2));
    expect(entries.where((e) => e.state == 'private'), hasLength(1));
    final tracks = await db.select(db.tracks).get();
    expect(tracks, hasLength(2));
    expect(
      tracks.every((t) => libraryFs.files.containsKey(t.filePath)),
      isTrue,
    );

    // Dispose the provider container inside the test so drift can flush the
    // zero-duration timer it schedules when stream queries close.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  });
}

/// Answers every request immediately with a 404. This keeps the pipeline
/// (metadata and lyrics become "no match") deterministic without scheduling
/// timeout timers that outlive the widget test.
class ImmediateHttpClient extends ResilientHttpClient {
  ImmediateHttpClient() : super(_NeverUsedClient());

  @override
  Future<http.Response> get(
    Uri uri, {
    Map<String, String> headers = const {},
    int? attempts,
    bool allowNotFound = false,
  }) async => http.Response('not found', 404);
}

class _NeverUsedClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      throw UnimplementedError();
}
