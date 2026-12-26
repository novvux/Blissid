// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:io';

import 'package:blissid_companion/core/db/app_database.dart';
import 'package:blissid_companion/core/library/sanitizer.dart';
import 'package:blissid_companion/core/yandex/yandex_music_url.dart';
import 'package:blissid_companion/core/youtube/download_orchestrator.dart';
import 'package:path/path.dart' as p;

import 'cli_support.dart';

const _usage = '''
Usage:
  import_cli.dart <youtube-playlist-url | yandex-music-url> [options]

Headless companion import: resolve playlist/album/track/artist -> download
audio -> probe -> metadata/tags -> library tree + M3U. YouTube goes through
yt-dlp/MusicBrainz; Yandex Music keeps the downloader's own tags/cover/lyrics.
Prints one line per event.

Options:
  --library-root <dir>     destination library root (default: saved setting)
  --format <fmt>           opus (default), m4a, mp3 or flac
  --quality <n>            yt-dlp audio quality, 0 (best) .. 10 (default 0)
  --cookies <path>         cookies.txt for YouTube authentication
  --proxy <url>            http:// or socks5:// proxy for yt-dlp and HTTP
  --token <oauth>          Yandex Music token (saved; never printed)
  --limit <n>              only import the first n playlist entries
  --keep-info-json         keep yt-dlp's .info.json next to each track
  --no-lyrics              skip the LRCLIB lyrics lookup
  --album                  treat the playlist as one album (override artist/album)
  --path-template <tpl>    library path template (implies --directory-layout)
  --directory-layout       use path template + full artist/channel discography
  --flat                   dump audio files into the library root (default)
  --support-dir <dir>      database/quarantine/logs directory
                           (default: ~/.local/share/blissid_companion)
  --core-lib <path>        path to libblissid_companion_core.so
  --no-reuse               create a new playlist row even if the URL was
                           already imported (default: reuse, idempotent rerun)
  --help, -h               show this help
''';

class _Options {
  String? libraryRoot;
  String format = 'opus';
  String quality = '0';
  String? cookies;
  String? proxy;
  String? token;
  int? limit;
  bool keepInfoJson = false;
  bool lyrics = true;
  bool album = false;
  String? pathTemplate;
  bool? useDirectoryLayout;
  String? supportDir;
  String? coreLib;
  bool reuseExisting = true;
  String? url;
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
  if (options.url == null) {
    stderr.writeln('Missing playlist URL\n$_usage');
    exitCode = 2;
    return;
  }
  await _run(options);
}

_Options? _parseArgs(List<String> args) {
  final options = _Options();
  String value(int index, String flag) {
    if (index + 1 >= args.length) {
      throw FormatException('Missing value for $flag');
    }
    return args[index + 1];
  }

  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--library-root':
        options.libraryRoot = value(i, args[i]);
        i++;
      case '--format':
        options.format = value(i, args[i]).toLowerCase();
        i++;
      case '--quality':
        options.quality = value(i, args[i]);
        i++;
      case '--cookies':
        options.cookies = value(i, args[i]);
        i++;
      case '--proxy':
        options.proxy = value(i, args[i]);
        i++;
      case '--token':
        options.token = value(i, args[i]);
        i++;
      case '--limit':
        final parsed = int.tryParse(value(i, args[i]));
        if (parsed == null || parsed < 1) {
          throw const FormatException('--limit must be a positive integer');
        }
        options.limit = parsed;
        i++;
      case '--keep-info-json':
        options.keepInfoJson = true;
      case '--no-lyrics':
        options.lyrics = false;
      case '--album':
        options.album = true;
      case '--path-template':
        options.pathTemplate = value(i, args[i]);
        i++;
      case '--directory-layout':
        options.useDirectoryLayout = true;
      case '--flat':
        options.useDirectoryLayout = false;
      case '--support-dir':
        options.supportDir = value(i, args[i]);
        i++;
      case '--core-lib':
        options.coreLib = value(i, args[i]);
        i++;
      case '--no-reuse':
        options.reuseExisting = false;
      case '--help' || '-h':
        return null;
      default:
        if (args[i].startsWith('-')) {
          throw FormatException('Unknown option ${args[i]}');
        }
        if (options.url != null) {
          throw FormatException('Unexpected argument ${args[i]}');
        }
        options.url = args[i];
    }
  }
  if (!const {'opus', 'm4a', 'mp3', 'flac'}.contains(options.format)) {
    throw FormatException(
      'Unsupported --format ${options.format} (use opus, m4a, mp3 or flac)',
    );
  }
  if (int.tryParse(options.quality) == null) {
    throw FormatException('--quality must be an integer 0..10');
  }
  return options;
}

String _oneLine(String? value) =>
    (value ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();

Future<void> _run(_Options options) async {
  final supportDir = resolveSupportDirectory(options.supportDir);
  final db = await openCliDatabase(supportDir);
  CliImportSetup? setup;
  try {
    setup = await CliImportSetup.create(
      db: db,
      supportDir: supportDir,
      coreLib: options.coreLib,
      // Only explicit path/token overrides are persisted so CLI flags such as
      // --format or --no-lyrics do not silently change the GUI's saved settings.
      saveSettings: options.libraryRoot != null ||
          options.pathTemplate != null ||
          options.token != null ||
          options.useDirectoryLayout != null,
      prepareSettings: (settings) {
        var next = settings;
        if (options.libraryRoot != null) {
          next = next.copyWith(libraryRoot: options.libraryRoot!);
        }
        if (options.pathTemplate != null) {
          next = next.copyWith(
            pathTemplate: options.pathTemplate!,
            useDirectoryLayout: options.useDirectoryLayout ?? true,
          );
        } else if (options.useDirectoryLayout != null) {
          next = next.copyWith(
            useDirectoryLayout: options.useDirectoryLayout!,
          );
        }
        if (options.token != null) {
          next = next.copyWith(yandexToken: options.token!);
        }
        return next;
      },
      effectiveSettings: (settings) => settings.copyWith(
        audioFormat: options.format,
        audioQuality: options.quality,
        cookiesFile: options.cookies ?? settings.cookiesFile,
        proxy: options.proxy ?? settings.proxy,
        lyricsEnabled: options.lyrics,
        keepInfoJson: options.keepInfoJson,
      ),
    );
    final settings = setup.settings;
    final service = setup.importService;
    final orchestrator = setup.orchestrator;

    stdout.writeln(
      'db=${databaseFileIn(supportDir).path} core=${setup.coreLibraryPath}',
    );
    final preview = await service.resolve(
      options.url!,
      playlistEnd: options.limit,
      cookiesFile: settings.cookiesFile.isEmpty ? null : settings.cookiesFile,
      proxy: settings.proxy.isEmpty ? null : settings.proxy,
    );
    stdout.writeln(
      'playlist_resolved id=${preview.id} entries=${preview.entries.length} '
      'available=${preview.availableCount} '
      'unavailable=${preview.unavailableCount} '
      'truncated=${preview.truncated} title="${_oneLine(preview.title)}"',
    );
    if (preview.entries.isEmpty) {
      stderr.writeln('No entries resolved from the playlist');
      exitCode = 1;
      return;
    }

    final plan = ImportPlanOptions(
      settings: settings,
      rangeStart: 1,
      rangeEnd: options.limit,
      lyricsEnabled: options.lyrics,
      treatAsAlbum: options.album,
      preserveTags: parseYandexMusicUrl(preview.webpageUrl ?? '') != null,
    );
    final existing = options.reuseExisting
        ? await service.findExisting(preview)
        : null;
    final playlistId = await service.start(
      preview: preview,
      plan: plan,
      reuseExisting: options.reuseExisting,
    );
    stdout.writeln(
      'playlist_started id=$playlistId reused=${existing != null} '
      'library=${settings.libraryRoot}',
    );

    // Emit a line per state change and a few coarse progress milestones.
    final seenStates = <String, String>{};
    final seenErrors = <String, String?>{};
    final progressBucket = <String, int>{};
    void emitEntries(List<PlaylistEntry> rows) {
      for (final row in rows) {
        final state = row.state;
        final errorCode = row.errorCode;
        final previous = seenStates[row.id];
        final changed =
            previous != state ||
            (seenErrors.containsKey(row.id) && seenErrors[row.id] != errorCode);
        if (!changed) continue;
        seenStates[row.id] = state;
        seenErrors[row.id] = errorCode;
        final buffer = StringBuffer(
          'entry id=${row.id} video=${row.videoId} pos=${row.position} '
          'state=$state',
        );
        if (errorCode != null && errorCode.isNotEmpty) {
          buffer.write(' error=$errorCode');
        }
        if (row.errorMessage != null && row.errorMessage!.isNotEmpty) {
          buffer.write(' message="${_oneLine(row.errorMessage)}"');
        }
        stdout.writeln(buffer);
      }
    }

    final stateSub = service.watchEntries(playlistId).listen(
      emitEntries,
      onError: (Object error) {
        stderr.writeln('watch error: $error');
      },
    );
    final progressSub = orchestrator.progress.listen((progress) {
      final bucket = (progress.fraction * 4).floor();
      final last = progressBucket[progress.entryId] ?? -1;
      if (bucket <= last || bucket >= 4) return;
      progressBucket[progress.entryId] = bucket;
      final parts = StringBuffer(
        'entry id=${progress.entryId} state=downloading '
        'progress=${(progress.fraction * 100).round()}%',
      );
      if (progress.speedBytesPerSec != null) {
        parts.write(' speed=${progress.speedBytesPerSec!.round()}');
      }
      if (progress.etaSeconds != null) {
        parts.write(' eta=${progress.etaSeconds}');
      }
      stdout.writeln(parts);
    });

    await service.run(playlistId);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    final finalRows = await service.entries(playlistId);
    emitEntries(finalRows);
    await stateSub.cancel();
    await progressSub.cancel();

    final counts = <String, int>{};
    for (final row in finalRows) {
      counts[row.state] = (counts[row.state] ?? 0) + 1;
    }
    final summary = counts.entries
        .map((e) => '${e.key}=${e.value}')
        .join(' ');
    stdout.writeln(
      'import_finished id=$playlistId total=${finalRows.length} $summary',
    );

    final trackRows = finalRows.where((row) => row.trackId != null).length;
    final m3u = File(
      p.join(
        settings.libraryRoot,
        '${sanitizeComponent(preview.title)}.m3u8',
      ),
    );
    stdout.writeln(
      'track_rows=$trackRows m3u=${m3u.existsSync() ? m3u.path : 'missing'}',
    );

    const tolerated = {
      'private',
      'members_only',
      'live',
      'age_restricted',
      'geo_blocked',
      'unavailable',
    };
    final failed = finalRows.where(
      (row) => row.state != 'done' && !tolerated.contains(row.state),
    );
    if (failed.isNotEmpty) {
      stdout.writeln(
        'failed_entries=${failed.length}: ${failed.map((r) => '${r.videoId}(${r.state})').join(', ')}',
      );
      exitCode = 1;
    }
  } on CliUsageException catch (error) {
    stderr.writeln(error.message);
    exitCode = 2;
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 2;
  } on Object catch (error) {
    stderr.writeln('Import failed: $error');
    exitCode = 1;
  } finally {
    if (setup != null) {
      await setup.dispose();
    } else {
      await db.close();
    }
  }
}
