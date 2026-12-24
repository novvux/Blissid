# Blissid Companion

The companion turns a YouTube playlist into a clean local music library. It is
a separate cross-platform app: the Android player in `../app` stays fully
offline and this project never writes to it.

```
paste a YouTube playlist URL
  → download every available track (yt-dlp)
  → enrich metadata (MusicBrainz + Cover Art Archive)
  → match lyrics when confident (LRCLIB)
  → write a clean library tree + M3U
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
5. **Settings** – library root, path template, format/quality, concurrency,
   proxy, cookies, MusicBrainz User-Agent, diagnostics, clear cache.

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

Default template:

```
{albumArtist}/{year} - {album}/{track:02} - {title}.{ext}
```

Each component is sanitized (forbidden characters, reserved Windows names,
trailing dots/spaces, 120-char cap) and collisions get ` (2)`. Files are
downloaded and tagged in a quarantine directory, then moved into the library.
An M3U playlist is written per import, and the yt-dlp info JSON can be kept as
a sidecar.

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

## Scope and removed features

The companion is deliberately small. The following were removed from the UI,
routes, providers and services:

- bliss analysis, recommendations, daily/mood mixes and insight screens;
- CBOR document viewer/editor, player bridge, journal repair and undo store;
- LAN/WebDAV server, mDNS discovery, player-data sync and transfer screens;
- metadata editing of player files and anything that writes to `com.blissid`;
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
