# Blissid Companion

The companion turns a YouTube playlist into a clean local music library. It is
a separate cross-platform app: the Android player in `../app` stays fully
offline and this project never writes to it.

```
paste a YouTube playlist URL
  → download every available track (yt-dlp, including its thumbnail)
  → enrich metadata (MusicBrainz + Cover Art Archive) and embed a square cover
  → match lyrics when confident (LRCLIB)
  → dump flat audio files into the library folder (or use a directory layout)
  → show per-track status and retry failures
```

## Stack

- Flutter + Material 3, pinned by `.fvmrc` (use `fvm flutter` / `fvm dart`).
- Rust core through `flutter_rust_bridge` (`rust/`, `rust_builder/`).
- drift/SQLite for playlists, entries, tracks, lyrics and settings.
- yt-dlp for acquisition, FFmpeg/ffprobe for probing and transcoding.

## Screens

1. **Import** – playlist URL, paste, resolve preview (item count, unavailable
   items, truncation warning), item range, format/quality, album mode, lyrics
   toggle, cookies, start.
2. **Queue** – overall progress with live speed/ETA, per-item status chip,
   error reason, retry, cancel, pause/resume, cancel all, retry all failed,
   filter by state, M3U export.
3. **Library** – downloaded tracks, search, open containing folder, re-run
   metadata or lyrics, export M3U.
4. **Track** – editable fields, cover preview, lyrics, per-field provenance,
   source URL, LRCLIB search, paste lyrics, re-tag on save.
5. **Subscriptions** – followed YouTube channels, add by channel URL, enable /
   pause, remove, "Check now" with live progress; new uploads are queued
   through the import pipeline.
6. **Settings** – library root, directory layout & full discography toggle,
   path template, format/quality, concurrency, proxy, cookies, MusicBrainz
   User-Agent, diagnostics, clear cache.

## Pipeline

Each playlist entry moves through:

```
resolved → queued → downloading → downloaded → probed
  → metadata_matched → tagged → lyrics_matched → done
```

Terminal failures are recorded per entry (`unavailable`, `private`,
`age_restricted`, `geo_blocked`, `live`, `no_audio`, `download_failed`,
`tag_failed`, plus `failed`/`interrupted`). A failure never aborts the
playlist. Every transition runs in a database transaction.

- One download at a time by default; 1–3 in settings.
- Re-running is idempotent: a `done` entry is never downloaded again and later
  stages resume from the last completed one.
- On launch, rows left in `downloading` become `failed`/`interrupted`.
- Cancelling kills the yt-dlp child and removes partial files; the entry stays
  retryable.
- A probed duration that differs from YouTube by more than 5 seconds still
  completes but is flagged for review.

## Library output

**Directory layout is off by default**: finished audio files are dumped flat
into the library root as `{title}.{ext}` (with ` (2)` suffixes on collisions).
Embedded tags, a square cover (both embedded in the audio and written as
`<track>.jpg` next to it), `.lrc` lyrics and `.info.json` sidecars, and a
per-import M3U playlist are still produced.

Enable **Use directory layout & full discography** in Settings to organize
files with the path template:

```
{albumArtist}/{year} - {album}/{track:02} - {title}.{ext}
```

Turning it on also makes subscription checks pull the full discography from
the corresponding service (all YouTube channel uploads; all Yandex artist
direct albums and their tracks) instead of only recent items.

Each component is sanitized (forbidden characters, reserved Windows names,
trailing dots/spaces, 120-char cap) and collisions get ` (2)`. Files are
downloaded and tagged in a quarantine directory, then moved into the library.
Covers prefer the thumbnail yt-dlp already downloaded next to the audio (centre-
cropped to a square JPEG), falling back to Cover Art Archive or the YouTube
thumbnail URL.

## PC ↔ phone sync

On the **desktop app**, the Sync tab detects an adb-connected phone and pushes
files straight over USB with `adb push`. Nothing has to be opened or started on
the phone. Pick local files/folders (or drag and drop them onto the send card),
then choose any destination folder on the phone either by typing its path or
with the **Browse phone** folder picker;
the last destination is remembered. Progress, speed and ETA are shown while
files copy. If a push fails partway, retrying resumes from the failed file
instead of re-sending files that already reached the phone. The same works from
the terminal:

```bash
# Browse folders on the phone to pick a destination
fvm dart run tool/sync_cli.dart --adb ls /sdcard

# Direct USB push to any phone folder (no app needed on the phone)
fvm dart run tool/sync_cli.dart --adb --dest /sdcard/Music/Blissid push /path/to/music

# Multiple phones connected: select one by serial
fvm dart run tool/sync_cli.dart --adb --device <serial> --dest /sdcard/Download push track.opus
```

The Sync tab on Android also starts a local TCP receiver (port 47821 by
default) that writes files into the configured library root for Wi-Fi or
phone-to-PC transfers. The equivalent CLI commands are:

```bash
# Same Wi-Fi (use the IP shown in the Sync tab)
fvm dart run tool/sync_cli.dart --host <phone-ip> push /path/to/music

# USB-only phone with the phone's Sync tab running
adb forward tcp:47821 tcp:47821
fvm dart run tool/sync_cli.dart --host 127.0.0.1 push /path/to/music

# List files already received
fvm dart run tool/sync_cli.dart --host <host> list
```

The TCP protocol is a length-prefixed JSON header followed by raw bytes; `adb
forward` gives USB transfer speeds with no cloud hop. On Android you can pick
either a SAF tree or the app's own Music folder in Settings.

## Proxy

The proxy setting accepts `http://` and `socks5://` URLs. It is passed to yt-dlp
and used by the Dart HTTP clients (MusicBrainz, Cover Art Archive, LRCLIB);
SOCKS5 is tunnelled by the companion itself because dart:io has no native SOCKS
support.

## Requirements

- Flutter 3.50.4 through FVM, Rust toolchain.
- `yt-dlp`, `ffmpeg` and `ffprobe` on `PATH` on desktop.
- Android: NDK for arm64 builds; library access uses a SAF tree. The APK
  bundles yt-dlp (Python engine) and FFmpeg through the vendored
  `packages/ytdlp_flutter` plugin, so nothing has to be installed on the phone.
- Linux desktop: a normal GTK toolchain.

## Commands

```bash
fvm flutter pub get
fvm dart run build_runner build
fvm flutter analyze
fvm flutter test
cargo test --manifest-path rust/Cargo.toml
fvm flutter build linux --debug
fvm flutter build apk --release --target-platform android-arm64
```

Regenerate the bridge after changing `rust/src/api.rs`:

```bash
flutter_rust_bridge_codegen generate
```

## Yandex Music

Yandex Music import and artist subscriptions are **Linux desktop only** and
require the external, user-supplied `yandex_music_downloader` binary (it is not
bundled with the companion; place it in `~/.local/bin` or set its path in
Settings → Yandex Music). The binary locates `config.toml` via
`/proc/self/exe`, so the companion writes a private per-entry config next to a
hardlink of the binary and removes it after the download. It is not shipped
here, and live downloads have not been verified against Yandex Music — only the
API parsing and fixture-based error handling are covered by tests.

`music.yandex.ru` album, track, artist and user-playlist links are accepted by
the import screen and the CLIs. An OAuth token is required for downloads
(Settings → Yandex Music, or `--token` on the CLI; the token is never printed,
but note that CLI arguments are visible in the local process list, so prefer
the Settings field on shared machines). The downloader writes tags, cover art
and synced lyrics itself, so those files are not re-tagged through
MusicBrainz/LRCLIB. Format mapping: `flac` → 4 (FLAC), `opus`/`m4a`/`mp3` → 3
(best lossy: AAC 256 / MP3 320; the downloader has no Opus).

```bash
fvm dart run tool/import_cli.dart https://music.yandex.ru/album/<id> --token <oauth>
fvm dart run tool/watch_cli.dart add https://music.yandex.ru/artist/<id>
fvm dart run tool/watch_cli.dart check --token <oauth>
```

## Headless YouTube import

`import_cli.dart` runs the same pipeline as the GUI without launching Flutter:

```bash
fvm dart run tool/import_cli.dart 'https://www.youtube.com/playlist?list=…' \
  --format opus --limit 10 --no-lyrics
```

Use `--directory-layout` (or `--path-template`, which implies it) for templated
subfolders and full-discography subscription checks; `--flat` forces the
default flat dump into the library root.

Options passed on the command line apply only to that run; saved GUI settings
are not overwritten unless `--library-root`, `--path-template`,
`--directory-layout`, `--flat` or `--token` is given. For datacenter IPs where yt-dlp's default YouTube clients hit a bot
check, the Rust core requests `player_client=visionos,android_vr` when no
cookies are supplied. Override this with
`BLISSID_YOUTUBE_PLAYER_CLIENTS=<clients>` (empty disables it); when cookies
are configured, yt-dlp's own client selection is left untouched.

## Bliss vectors and phone export

The **Library** screen has an **Analyze & export for Blissid** action and the
same flow is available headless:

```bash
fvm dart run tool/vectors_cli.dart analyze   # fill missing track_features
fvm dart run tool/vectors_cli.dart analyze --force
fvm dart run tool/vectors_cli.dart export --out portable_recommendations.json
fvm dart run tool/vectors_cli.dart export --adb-push /sdcard/Download
```

Analysis uses the same `blissid-core` engine and git revision as the Android
player (`features = ["analysis"]`) through a flutter_rust_bridge call, so the
vectors match the phone's. Opus files are decoded through `ffmpeg` into float
PCM on desktop (blissid-core's Opus path is Android-only), then analysed by the
same Symphonia/bliss path. Results are stored in `track_features` (JSON vector,
engine version, timestamp); every finished import is analysed automatically and
an analysis failure never fails the import. The export is a version 1
`PortableRecommendations` JSON with `title`, `artists`, `album` (omitted when
unknown/null), `durationMs` and the 23 `features`, ready for the player's
Preferences → Data → Import portable recommendations. Default output path is
`~/Download/blissid-recommendations.json`.

## Automatic subscription checks (systemd user timer)

Follow YouTube channels (or Yandex Music artists on Linux) from the
**Subscriptions** screen or the headless `watch_cli`:

```bash
fvm dart run tool/watch_cli.dart add https://www.youtube.com/@somechannel
fvm dart run tool/watch_cli.dart list
fvm dart run tool/watch_cli.dart check            # idempotent; new uploads only
fvm dart run tool/watch_cli.dart check --dry-run  # show what would be queued
```

By default `check` fetches each channel's recent `/videos` listing (last 30 by
default, configurable with `--limit` on `add`). With **Use directory layout &
full discography** enabled, it pulls all channel uploads (YouTube) or all
direct albums and their tracks (Yandex Music) with no per-check `maxNew` cap.
It skips already seen ids and queues new tracks through the same pipeline as a
manual import. Items that failed to download are retried on the next check;
successful and intentionally skipped items are never re-queued. All items for
a subscription accumulate in a single playlist. Sheets/Shorts can be ignored
with `--min-duration 60` on `add`.

The repository ships user units for a check every 6 hours:

```bash
mkdir -p ~/.config/systemd/user
cp tool/systemd/blissid-watch.service tool/systemd/blissid-watch.timer ~/.config/systemd/user/
# if the repo is not at ~/work/Blissid, edit WorkingDirectory in the service first
systemctl --user daemon-reload
systemctl --user enable --now blissid-watch.timer
journalctl --user -u blissid-watch.service -f
```

The timer uses the same on-disk database as the desktop app
(`~/.local/share/blissid_companion/blissid_companion.sqlite`), so subscriptions
added in the GUI are checked by the timer and results show up in the GUI.

## Scope and removed features

The companion is deliberately small. The following were removed from the UI,
routes, providers and services:

- bliss analysis, recommendations, daily/mood mixes and insight screens;
- CBOR document viewer/editor, player bridge, journal repair and undo store;
- LAN/WebDAV server, mDNS discovery, player-data sync and transfer screens;
- metadata editing of player files and anything that writes to `com.novvux.blissid`;
- unimplemented SMB/SFTP source models.

Spotify/Apple Music are not used for acquisition. Only yt-dlp downloads audio;
there is no DRM bypass and no paid-service audio.

## Notes and limits

- Cookies are referenced by file path only; cookie contents are never stored in
  the database. `--cookies-from-browser` is offered on desktop only.
- Lyrics are attached only above the confidence threshold. Synced LRC is
  written as a `.lrc` sidecar; plain lyrics are also embedded in tags.
- On Android, file re-tagging from the Track screen needs a local path, so
  field edits are saved to the database and the SAF file is left untouched;
  the import pipeline tags in quarantine before the SAF move.
- Progress is written to a control file and polled by Dart, because the
  native download call has no streaming surface.
- On Android, playlist resolution and downloading run through the bundled
  yt-dlp engine instead of spawning a CLI binary; on desktop the Rust core
  spawns yt-dlp directly.
