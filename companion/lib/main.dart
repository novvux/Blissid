// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'app/app.dart';
import 'app/providers.dart';
import 'core/db/app_database.dart';
import 'core/rust/rust_core.dart';
import 'core/settings/companion_settings.dart';
import 'core/util/app_log.dart';
import 'core/youtube/queue_recovery.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final supportDirectory = await getApplicationSupportDirectory();
  final database = AppDatabase(driftDatabase(name: 'blissid_companion'));
  await QueueRecovery.recover(database);

  final settingsRepository = SettingsRepository(database);
  final settings = await settingsRepository.load();
  if (settings.libraryRoot.isEmpty && !Platform.isAndroid) {
    final home = Platform.environment['HOME'] ?? supportDirectory.path;
    await settingsRepository.save(
      settings.copyWith(libraryRoot: '$home/Music/Blissid'),
    );
  }

  final rust = FrbRustCore();
  try {
    await rust.initialize();
  } on Object catch (error) {
    debugPrint('Rust core unavailable: $error');
  }
  final log = AppLog(Directory('${supportDirectory.path}/logs'));
  await log.write('App started');

  runApp(
    ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(database),
        supportDirectoryProvider.overrideWithValue(supportDirectory),
        rustCoreProvider.overrideWithValue(rust),
        appLogProvider.overrideWithValue(log),
      ],
      child: const BlissidCompanionApp(),
    ),
  );
}
