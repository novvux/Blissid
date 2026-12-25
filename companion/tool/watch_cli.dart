// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/db/app_database.dart';
import 'package:blissid_companion/core/settings/companion_settings.dart';
import 'package:blissid_companion/core/subscriptions/subscription_service.dart';
import 'package:blissid_companion/core/subscriptions/yandex_subscription_source.dart';
import 'package:blissid_companion/core/subscriptions/youtube_subscription_source.dart';
import 'package:blissid_companion/core/util/app_log.dart';
import 'package:blissid_companion/core/youtube/download_backend.dart';
import 'package:blissid_companion/core/youtube/import_service.dart';
import 'package:blissid_companion/core/yandex/yandex_music_client.dart';
import 'package:blissid_companion/core/youtube/playlist_models.dart';
import 'package:path/path.dart' as p;

import 'cli_support.dart';

const _usage = '''
Usage:
  watch_cli.dart add <channel-url> [--name <name>] [--limit N] [--min-duration SEC]
  watch_cli.dart list
  watch_cli.dart remove <id-or-prefix>
  watch_cli.dart toggle <id-or-prefix>
  watch_cli.dart check [--id <id-or-prefix>] [--max-new N] [--dry-run]

Tracks YouTube channels and Yandex Music artists (artist URL or numeric id)
and pulls newly published tracks through the same import pipeline as a manual
import. Checking is idempotent: items already seen are never queued again.

Options:
  --support-dir <dir>    shared data directory
                         (default: ~/.local/share/blissid_companion)
  --library-root <dir>   override/save the library root (check)
  --token <oauth>        override/save the Yandex Music token (check; never
                         printed)
  --core-lib <path>      path to libblissid_companion_core.so (check)
  --help, -h             show this help
''';

class _Options {
  String? command;
  String? target;
  String? name;
  int? limit;
  int? minDuration;
  int? maxNew;
  String? id;
  String? supportDir;
  String? libraryRoot;
  String? token;
  String? coreLib;
  bool dryRun = false;
}

class _NoopBackend implements DownloadBackend {
  @override
  Future<PlaylistPreview> resolve(
    String url, {
    int? playlistEnd,
    String? cookiesFile,
    String? proxy,
  }) => throw UnsupportedError('resolve is not available in this command');

  @override
  Future<DownloadedEntry> download(
    PlaylistEntryPreview entry, {
    required String workDir,
    required String audioFormat,
    required String audioQuality,
    String? cookiesFile,
    String? cookiesFromBrowser,
    String? proxy,
  }) => throw UnsupportedError('download is not available in this command');

  @override
  Future<void> cancel(String workDir) async {}
}

Future<void> main(List<String> args) async {
  _Options? options;
  try {
    options = _parseArgs(args);
  } on FormatException catch (error) {
    stderr.writeln('${error.message}\n$_usage');
    exitCode = 2;
    return;
  }
  if (options == null) {
    stdout.write(_usage);
    return;
  }
  if (options.command == null) {
    stderr.writeln('Missing command\n$_usage');
    exitCode = 2;
    return;
  }
  await _run(options);
}

_Options? _parseArgs(List<String> args) {
  final options = _Options();
  final positional = <String>[];
  String value(int index, String flag) {
    if (index + 1 >= args.length) {
      throw FormatException('Missing value for $flag');
    }
    return args[index + 1];
  }

  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--name':
        options.name = value(i, args[i]);
        i++;
      case '--limit':
        final parsed = int.tryParse(value(i, args[i]));
        if (parsed == null || parsed < 1) {
          throw const FormatException('--limit must be a positive integer');
        }
        options.limit = parsed;
        i++;
      case '--min-duration':
        final parsed = int.tryParse(value(i, args[i]));
        if (parsed == null || parsed < 0) {
          throw const FormatException('--min-duration must be >= 0 seconds');
        }
        options.minDuration = parsed;
        i++;
      case '--max-new':
        final parsed = int.tryParse(value(i, args[i]));
        if (parsed == null || parsed < 0) {
          throw const FormatException('--max-new must be >= 0');
        }
        options.maxNew = parsed;
        i++;
      case '--id':
        options.id = value(i, args[i]);
        i++;
      case '--support-dir':
        options.supportDir = value(i, args[i]);
        i++;
      case '--library-root':
        options.libraryRoot = value(i, args[i]);
        i++;
      case '--token':
        options.token = value(i, args[i]);
        i++;
      case '--core-lib':
        options.coreLib = value(i, args[i]);
        i++;
      case '--dry-run':
        options.dryRun = true;
      case '--help' || '-h':
        return null;
      default:
        if (args[i].startsWith('-')) {
          throw FormatException('Unknown option ${args[i]}');
        }
        positional.add(args[i]);
    }
  }
  if (positional.isEmpty) return options;
  options.command = positional.first;
  const commands = {'add', 'list', 'remove', 'toggle', 'check'};
  if (!commands.contains(options.command)) {
    throw FormatException('Unknown command ${options.command}');
  }
  if (positional.length > 1) options.target = positional[1];
  if (positional.length > 2) {
    throw FormatException('Unexpected argument ${positional[2]}');
  }
  return options;
}

SubscriptionService _service(
  AppDatabase db, {
  required DownloadBackend backend,
  ImportService? importService,
  SettingsRepository? settingsRepository,
  AppLog? log,
  YandexMusicClient? yandexClient,
  Future<String?> Function()? yandexTokenProvider,
}) => SubscriptionService(
  db: db,
  importService: importService,
  settingsRepository: settingsRepository,
  sources: {
    'youtube': YouTubeSubscriptionSource(backend: backend),
    'yandex': YandexSubscriptionSource(
      client: yandexClient,
      tokenProvider: yandexTokenProvider ?? () async => null,
    ),
  },
  log: log,
);

String _oneLine(String? value) =>
    (value ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();

Future<void> _run(_Options options) async {
  final supportDir = resolveSupportDirectory(options.supportDir);
  final db = await openCliDatabase(supportDir);
  CliImportSetup? setup;
  try {
    if (options.command == 'check') {
      setup = await CliImportSetup.create(
        db: db,
        supportDir: supportDir,
        coreLib: options.coreLib,
        saveSettings: options.libraryRoot != null || options.token != null,
        prepareSettings: (settings) {
          var next = settings;
          if (options.libraryRoot != null) {
            next = next.copyWith(libraryRoot: options.libraryRoot);
          }
          if (options.token != null) {
            next = next.copyWith(yandexToken: options.token);
          }
          return next;
        },
      );
      final preparedSettings = setup.settings;
      final service = _service(
        db,
        backend: setup.backend,
        importService: setup.importService,
        settingsRepository: setup.settingsRepository,
        log: AppLog(Directory(p.join(supportDir.path, 'logs'))),
        yandexClient: setup.yandexClient,
        yandexTokenProvider: () async {
          final token = preparedSettings.yandexToken.trim();
          return token.isEmpty ? null : token;
        },
      );
      await _check(service, options);
      return;
    }

    final service = _service(db, backend: _NoopBackend());
    switch (options.command) {
      case 'list':
        await _list(service);
      case 'add':
        final url = options.target;
        if (url == null || url.trim().isEmpty) {
          throw const CliUsageException('Missing channel URL for add');
        }
        final subscription = await service.add(
          url,
          name: options.name,
          sourceLimit: options.limit ?? defaultSubscriptionSourceLimit,
          minDurationSec: options.minDuration ?? 0,
        );
        stdout.writeln(
          'added id=${subscription.id} source=${subscription.source} '
          'name="${_oneLine(subscription.displayName)}" ref=${subscription.ref} '
          'source_limit=${subscription.sourceLimit} '
          'min_duration=${subscription.minDurationSec}',
        );
      case 'remove':
        final target = options.target;
        if (target == null || target.isEmpty) {
          throw const CliUsageException('Missing subscription id for remove');
        }
        final subscription = await service.findByIdOrPrefix(target);
        if (subscription == null) {
          throw CliUsageException('No subscription matches "$target"');
        }
        await service.remove(subscription.id);
        stdout.writeln(
          'removed id=${subscription.id} name="${_oneLine(subscription.displayName)}"',
        );
      case 'toggle':
        final target = options.target;
        if (target == null || target.isEmpty) {
          throw const CliUsageException('Missing subscription id for toggle');
        }
        final subscription = await service.findByIdOrPrefix(target);
        if (subscription == null) {
          throw CliUsageException('No subscription matches "$target"');
        }
        final updated = await service.toggle(subscription.id);
        stdout.writeln(
          'toggled id=${subscription.id} enabled=${updated?.enabled ?? false}',
        );
      default:
        throw CliUsageException('Unknown command ${options.command}\n$_usage');
    }
  } on CliUsageException catch (error) {
    stderr.writeln(error.message);
    exitCode = 2;
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 2;
  } on StateError catch (error) {
    stderr.writeln(error.message);
    exitCode = 2;
  } on Object catch (error) {
    stderr.writeln('watch_cli failed: $error');
    exitCode = 1;
  } finally {
    if (setup != null) {
      await setup.dispose();
    } else {
      await db.close();
    }
  }
}

Future<void> _list(SubscriptionService service) async {
  final rows = await service.list();
  if (rows.isEmpty) {
    stdout.writeln('(no subscriptions)');
    return;
  }
  for (final row in rows) {
    final counts = await service.itemStateCounts(row.id);
    final summary = counts.isEmpty
        ? 'none'
        : (counts.entries.toList()
                ..sort((a, b) => a.key.compareTo(b.key)))
              .map((e) => '${e.key}=${e.value}')
              .join(',');
    stdout.writeln(
      'id=${row.id} source=${row.source} enabled=${row.enabled} '
      'name="${_oneLine(row.displayName)}" ref=${row.ref} '
      'source_limit=${row.sourceLimit} min_duration=${row.minDurationSec} '
      'last_checked=${row.lastCheckedAt?.toIso8601String() ?? 'never'} '
      'items[$summary]',
    );
  }
}

Future<void> _check(SubscriptionService service, _Options options) async {
  String? targetId;
  if (options.id != null) {
    final subscription = await service.findByIdOrPrefix(options.id!);
    if (subscription == null) {
      throw CliUsageException('No subscription matches "${options.id}"');
    }
    targetId = subscription.id;
  }
  if (targetId == null && (await service.list()).isEmpty) {
    stdout.writeln('(no subscriptions)');
    return;
  }

  final progressBuckets = <String, int>{};
  void onEvent(SubscriptionCheckEvent event) {
    final sub = event.subscriptionId;
    switch (event.type) {
      case SubscriptionEventType.subscriptionStarted:
        stdout.writeln(
          'check_start sub=$sub name="${_oneLine(event.title)}"',
        );
      case SubscriptionEventType.fetched:
        stdout.writeln('fetched sub=$sub ${event.message ?? ''}');
      case SubscriptionEventType.skipped:
        stdout.writeln(
          'skipped sub=$sub item=${event.itemKey} '
          'title="${_oneLine(event.title)}" reason="${_oneLine(event.message)}"',
        );
      case SubscriptionEventType.queued:
        stdout.writeln(
          'new sub=$sub item=${event.itemKey} entry=${event.entryId ?? '-'} '
          'title="${_oneLine(event.title)}"'
          '${event.message == 'dry-run' ? ' dry_run=true' : ''}',
        );
      case SubscriptionEventType.progress:
        final fraction = event.fraction ?? 0;
        final bucket = (fraction * 4).floor();
        final last = progressBuckets[sub] ?? -1;
        if (bucket <= last) return;
        progressBuckets[sub] = bucket;
        stdout.writeln(
          'progress sub=$sub pct=${(fraction * 100).round()}%',
        );
      case SubscriptionEventType.itemDone:
        stdout.writeln(
          'done sub=$sub item=${event.itemKey} entry=${event.entryId ?? '-'} '
          'title="${_oneLine(event.title)}"',
        );
      case SubscriptionEventType.itemFailed:
        stdout.writeln(
          'failed sub=$sub item=${event.itemKey} entry=${event.entryId ?? '-'} '
          'error="${_oneLine(event.message)}"',
        );
      case SubscriptionEventType.subscriptionError:
        stderr.writeln(
          'error sub=$sub message="${_oneLine(event.message)}"',
        );
      case SubscriptionEventType.subscriptionFinished:
        stdout.writeln(
          'check_finished sub=$sub ${event.message ?? ''}',
        );
    }
  }

  final reports = await service.checkAll(
    subscriptionId: targetId,
    maxNew: options.maxNew,
    dryRun: options.dryRun,
    onEvent: onEvent,
  );
  var failures = 0;
  for (final report in reports) {
    final dry = report.dryRun ? ' dry_run=true' : '';
    final disabled = report.disabled ? ' disabled=true' : '';
    final error = report.error == null
        ? ''
        : ' error="${_oneLine(report.error)}"';
    stdout.writeln(
      'summary sub=${report.subscriptionId} '
      'name="${_oneLine(report.displayName)}" fetched=${report.fetched} '
      'known=${report.known} skipped=${report.skipped} '
      'new=${report.newTracks.length} enqueued=${report.enqueued} '
      'done=${report.done} failed=${report.failed}$dry$disabled$error',
    );
    if (report.error != null || report.failed > 0) failures++;
  }
  if (failures > 0) exitCode = 1;
}
