// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/app/app.dart';
import 'package:blissid_companion/app/providers.dart';
import 'package:blissid_companion/core/db/app_database.dart';
import 'package:blissid_companion/core/util/http_client.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';

void main() {
  late AppDatabase db;
  late Directory support;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    support = Directory(
      '${Directory.systemTemp.path}/blissid_subs_ui_${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
  });

  tearDown(() async {
    await db.close();
    try {
      support.deleteSync(recursive: true);
    } on FileSystemException {
      // Best effort.
    }
  });

  testWidgets('adds, pauses and removes a subscribed channel', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          supportDirectoryProvider.overrideWithValue(support),
          rustCoreProvider.overrideWithValue(FakeRustCore()),
          appLogProvider.overrideWithValue(SilentAppLog(support)),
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
    await tester.tap(find.text('Subscriptions').last);
    await tester.pumpAndSettle();

    expect(find.text('No subscriptions yet'), findsOneWidget);

    await tester.enterText(
      find.byType(TextField).first,
      'https://www.youtube.com/@FixtureArtist',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();

    final rows = await db.select(db.subscriptions).get();
    expect(rows, hasLength(1));
    expect(rows.single.source, 'youtube');
    expect(rows.single.ref, 'https://www.youtube.com/@FixtureArtist');
    expect(rows.single.displayName, '@FixtureArtist');
    expect(find.text('Check now'), findsOneWidget);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect((await db.select(db.subscriptions).get()).single.enabled, isFalse);

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    expect(await db.select(db.subscriptions).get(), isEmpty);
    expect(find.text('No subscriptions yet'), findsOneWidget);

    // Dispose the app (and its drift stream queries) while fake async can
    // still fire their zero-duration cleanup timer.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  });
}
