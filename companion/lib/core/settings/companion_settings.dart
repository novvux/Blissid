// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:convert';

import '../db/app_database.dart';

/// User-visible companion settings. Everything that affects an import is
/// stored here so a run can be reproduced.
class CompanionSettings {
  const CompanionSettings({
    this.libraryRoot = '',
    this.useDirectoryLayout = false,
    this.pathTemplate =
        '{albumArtist}/{year} - {album}/{track:02} - {title}.{ext}',
    this.audioFormat = 'opus',
    this.audioQuality = '0',
    this.concurrency = 1,
    this.proxy = '',
    this.cookiesFile = '',
    this.cookiesFromBrowser = '',
    this.musicBrainzUserAgent =
        'BlissidCompanion/1.0 ( https://github.com/novvux/blissid )',
    this.lyricsEnabled = true,
    this.keepInfoJson = true,
    this.yandexToken = '',
    this.yandexDownloaderPath = '',
    this.playlistEnd,
  });

  final String libraryRoot;

  /// When false (default) audio files are dumped flat into [libraryRoot] and
  /// subscriptions only pull recent uploads. When true, [pathTemplate] creates
  /// subfolders and subscriptions attempt to pull the full discography.
  final bool useDirectoryLayout;
  final String pathTemplate;
  final String audioFormat;
  final String audioQuality;
  final int concurrency;
  final String proxy;
  final String cookiesFile;
  final String cookiesFromBrowser;
  final String musicBrainzUserAgent;
  final bool lyricsEnabled;
  final bool keepInfoJson;

  /// OAuth token for api.music.yandex.net. Never print or log it.
  final String yandexToken;

  /// Explicit path to `yandex_music_downloader`; empty means PATH or
  /// `~/.local/bin/yandex_music_downloader`.
  final String yandexDownloaderPath;
  final int? playlistEnd;

  CompanionSettings copyWith({
    String? libraryRoot,
    bool? useDirectoryLayout,
    String? pathTemplate,
    String? audioFormat,
    String? audioQuality,
    int? concurrency,
    String? proxy,
    String? cookiesFile,
    String? cookiesFromBrowser,
    String? musicBrainzUserAgent,
    bool? lyricsEnabled,
    bool? keepInfoJson,
    String? yandexToken,
    String? yandexDownloaderPath,
    int? playlistEnd,
  }) {
    return CompanionSettings(
      libraryRoot: libraryRoot ?? this.libraryRoot,
      useDirectoryLayout: useDirectoryLayout ?? this.useDirectoryLayout,
      pathTemplate: pathTemplate ?? this.pathTemplate,
      audioFormat: audioFormat ?? this.audioFormat,
      audioQuality: audioQuality ?? this.audioQuality,
      concurrency: concurrency ?? this.concurrency,
      proxy: proxy ?? this.proxy,
      cookiesFile: cookiesFile ?? this.cookiesFile,
      cookiesFromBrowser: cookiesFromBrowser ?? this.cookiesFromBrowser,
      musicBrainzUserAgent:
          musicBrainzUserAgent ?? this.musicBrainzUserAgent,
      lyricsEnabled: lyricsEnabled ?? this.lyricsEnabled,
      keepInfoJson: keepInfoJson ?? this.keepInfoJson,
      yandexToken: yandexToken ?? this.yandexToken,
      yandexDownloaderPath:
          yandexDownloaderPath ?? this.yandexDownloaderPath,
      playlistEnd: playlistEnd ?? this.playlistEnd,
    );
  }

  Map<String, String> toMap() => {
    'libraryRoot': libraryRoot,
    'useDirectoryLayout': '$useDirectoryLayout',
    'pathTemplate': pathTemplate,
    'audioFormat': audioFormat,
    'audioQuality': audioQuality,
    'concurrency': '$concurrency',
    'proxy': proxy,
    'cookiesFile': cookiesFile,
    'cookiesFromBrowser': cookiesFromBrowser,
    'musicBrainzUserAgent': musicBrainzUserAgent,
    'lyricsEnabled': '$lyricsEnabled',
    'keepInfoJson': '$keepInfoJson',
    'yandexToken': yandexToken,
    'yandexDownloaderPath': yandexDownloaderPath,
    if (playlistEnd != null) 'playlistEnd': '$playlistEnd',
  };

  static CompanionSettings fromMap(Map<String, String> map) {
    const defaults = CompanionSettings();
    bool flag(String key, bool fallback) =>
        map[key] == null ? fallback : map[key] == 'true';
    int? number(String key) => map[key] == null ? null : int.tryParse(map[key]!);
    return CompanionSettings(
      libraryRoot: map['libraryRoot'] ?? defaults.libraryRoot,
      useDirectoryLayout: flag('useDirectoryLayout', defaults.useDirectoryLayout),
      pathTemplate: map['pathTemplate'] ?? defaults.pathTemplate,
      audioFormat: map['audioFormat'] ?? defaults.audioFormat,
      audioQuality: map['audioQuality'] ?? defaults.audioQuality,
      concurrency: (number('concurrency') ?? defaults.concurrency).clamp(1, 3),
      proxy: map['proxy'] ?? defaults.proxy,
      cookiesFile: map['cookiesFile'] ?? defaults.cookiesFile,
      cookiesFromBrowser:
          map['cookiesFromBrowser'] ?? defaults.cookiesFromBrowser,
      musicBrainzUserAgent:
          map['musicBrainzUserAgent'] ?? defaults.musicBrainzUserAgent,
      lyricsEnabled: flag('lyricsEnabled', defaults.lyricsEnabled),
      keepInfoJson: flag('keepInfoJson', defaults.keepInfoJson),
      yandexToken: map['yandexToken'] ?? defaults.yandexToken,
      yandexDownloaderPath:
          map['yandexDownloaderPath'] ?? defaults.yandexDownloaderPath,
      playlistEnd: number('playlistEnd'),
    );
  }

  String toJson() => jsonEncode(toMap());

  static CompanionSettings fromJson(String value) {
    final decoded = jsonDecode(value);
    if (decoded is! Map) return const CompanionSettings();
    return fromMap(
      decoded.map((key, value) => MapEntry('$key', value?.toString() ?? '')),
    );
  }
}

class SettingsRepository {
  SettingsRepository(this.db);

  final AppDatabase db;

  Future<CompanionSettings> load() async {
    final rows = await db.select(db.settingsEntries).get();
    return CompanionSettings.fromMap({
      for (final row in rows) row.key: row.value,
    });
  }

  Future<void> save(CompanionSettings settings) async {
    await db.transaction(() async {
      for (final entry in settings.toMap().entries) {
        await db.into(db.settingsEntries).insertOnConflictUpdate(
          SettingsEntriesCompanion.insert(
            key: entry.key,
            value: entry.value,
          ),
        );
      }
    });
  }

  Future<void> set(String key, String value) async {
    await db.into(db.settingsEntries).insertOnConflictUpdate(
      SettingsEntriesCompanion.insert(key: key, value: value),
    );
  }

  Future<String?> get(String key) async {
    final row = await (db.select(
      db.settingsEntries,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value;
  }
}
