// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/app/app.dart';
import 'package:blissid_companion/app/providers.dart';
import 'package:blissid_companion/core/db/app_database.dart';
import 'package:blissid_companion/core/settings/companion_settings.dart';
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
      '${Directory.systemTemp.path}/blissid_settings_${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
  });

  tearDown(() {
    try {
      support.deleteSync(recursive: true);
    } on FileSystemException {
      // Best effort: the engine may still hold a log file open.
    }
  });

  Future<void> pumpApp(WidgetTester tester) async {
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
    await tester.tap(find.text('Settings').last);
    await tester.pumpAndSettle();
  }

  Finder proxyField() => find.widgetWithText(
    TextField,
    'Proxy (e.g. http://127.0.0.1:8080)',
  );

  testWidgets('proxy is not lost when leaving Settings without tapping Save', (
    tester,
  ) async {
    await pumpApp(tester);
    await tester.scrollUntilVisible(
      proxyField(),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.enterText(proxyField(), 'socks5://127.0.0.1:1080');

    // Leave immediately: no Save tap.
    await tester.tap(find.text('Import'));
    await tester.pumpAndSettle();
    expect(
      (await SettingsRepository(db).load()).proxy,
      'socks5://127.0.0.1:1080',
    );

    // Re-open and check that the field shows the saved value.
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      proxyField(),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      tester.widget<TextField>(proxyField()).controller?.text,
      'socks5://127.0.0.1:1080',
    );
  });
}
