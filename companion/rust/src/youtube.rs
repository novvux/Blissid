// SPDX-License-Identifier: GPL-3.0-or-later
//! yt-dlp acquisition: playlist resolution, per-entry download and the
//! progress/error parsers. Filesystem policy stays in Dart; this module only
//! runs the tool in the directory it is handed.

use std::collections::BTreeMap;
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::time::Duration;

use serde_json::Value;

use crate::error::{CoreError, CoreResult};

/// Progress and cancel markers shared with the Dart side. The FRB download call
/// has no streaming surface, so Rust writes progress here and watches the
/// cancel marker while the Dart app polls it.
pub const DOWNLOAD_PROGRESS_FILE: &str = ".blissid-download-progress";
pub const DOWNLOAD_CANCEL_FILE: &str = ".blissid-download-cancel";
pub const DOWNLOAD_LOG_FILE: &str = ".blissid-download-log";

/// Default yt-dlp YouTube player clients, in fallback order. These work
/// without cookies or a JS runtime when default web clients hit YouTube's
/// "Sign in to confirm you're not a bot" wall from datacenter IPs.
pub const YOUTUBE_PLAYER_CLIENTS: &str = "visionos,android_vr";

/// Environment override for [YOUTUBE_PLAYER_CLIENTS]. Set it to a comma-separated
/// client list to adapt to yt-dlp/YouTube changes, or to an empty string to
/// disable the override entirely (e.g. for cookie-authenticated runs).
pub const YOUTUBE_PLAYER_CLIENTS_ENV: &str = "BLISSID_YOUTUBE_PLAYER_CLIENTS";

fn youtube_player_clients(env_value: Option<&str>) -> Option<String> {
    match env_value {
        Some(value) => {
            let trimmed = value.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_owned())
            }
        }
        None => Some(YOUTUBE_PLAYER_CLIENTS.to_owned()),
    }
}

fn is_youtube_url(url: &str) -> bool {
    let lower = url.to_ascii_lowercase();
    lower.contains("youtube.com") || lower.contains("youtu.be")
}

/// Adds the YouTube extractor options only for YouTube URLs and only when no
/// cookies are supplied, so cookie-authenticated runs keep yt-dlp's default
/// client selection and other extractors are untouched.
fn push_youtube_extractor_args(
    args: &mut Vec<String>,
    url: &str,
    has_cookies: bool,
) {
    if has_cookies || !is_youtube_url(url) {
        return;
    }
    let env_value = std::env::var(YOUTUBE_PLAYER_CLIENTS_ENV).ok();
    if let Some(clients) = youtube_player_clients(env_value.as_deref()) {
        args.push("--extractor-args".into());
        args.push(format!("youtube:player_client={clients}"));
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct PlaylistEntry {
    pub video_id: String,
    pub title: String,
    pub uploader: Option<String>,
    pub duration_ms: Option<u64>,
    pub url: String,
    pub thumbnail: Option<String>,
    /// `available`, `unavailable`, `private`, `members_only`, `age_restricted`,
    /// `geo_blocked` or `live`.
    pub availability: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct PlaylistInfo {
    pub id: String,
    pub title: String,
    pub uploader: Option<String>,
    pub thumbnail: Option<String>,
    pub webpage_url: Option<String>,
    pub entries: Vec<PlaylistEntry>,
    pub reported_count: Option<u32>,
    pub truncated: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct DownloadOutcome {
    pub output_path: String,
    pub info_json_path: Option<String>,
    pub thumbnail_path: Option<String>,
    pub title: Option<String>,
    pub duration_ms: Option<u64>,
    pub log_tail: String,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ProgressLine {
    pub fraction: f64,
    pub downloaded_bytes: Option<u64>,
    pub total_bytes: Option<u64>,
    pub speed: Option<f64>,
    pub eta_secs: Option<u64>,
}

fn parse_optional_u64(value: Option<&str>) -> Option<u64> {
    value
        .filter(|v| *v != "NA" && !v.is_empty())
        .and_then(|v| v.parse::<f64>().ok())
        .filter(|v| v.is_finite() && *v >= 0.0)
        .map(|v| v as u64)
}

fn parse_optional_f64(value: Option<&str>) -> Option<f64> {
    value
        .filter(|v| *v != "NA" && !v.is_empty())
        .and_then(|v| v.parse::<f64>().ok())
        .filter(|v| v.is_finite() && *v >= 0.0)
}

/// Parses one `--progress-template` line:
/// `BLISSID_PROGRESS <downloaded> <total> <estimate> <speed> <eta>`.
pub fn parse_progress_line(line: &str) -> Option<ProgressLine> {
    let rest = line.trim().strip_prefix("BLISSID_PROGRESS ")?;
    let mut fields = rest.split_whitespace();
    let downloaded = parse_optional_u64(fields.next())?;
    let total_field = fields.next();
    let estimate_field = fields.next();
    let total = parse_optional_u64(total_field)
        .or_else(|| parse_optional_u64(estimate_field))
        .filter(|total| *total > 0)?;
    let speed = parse_optional_f64(fields.next());
    let eta_secs = parse_optional_u64(fields.next());
    let fraction = (downloaded as f64 / total as f64).clamp(0.0, 1.0);
    Some(ProgressLine {
        fraction,
        downloaded_bytes: Some(downloaded),
        total_bytes: Some(total),
        speed,
        eta_secs,
    })
}

/// A downloaded duration that drifts more than five seconds from YouTube's
/// reported duration is suspicious and must be flagged for review.
pub fn duration_matches(expected_ms: u64, actual_ms: u64, tolerance_ms: u64) -> bool {
    expected_ms.abs_diff(actual_ms) <= tolerance_ms
}

/// Maps yt-dlp's failure text onto the entry error codes used by the app.
pub fn classify_download_error(text: &str) -> &'static str {
    let lower = text.to_ascii_lowercase();
    let has = |needle: &str| lower.contains(needle);
    if has("private video") || has("this video is private") {
        "private"
    } else if has("members-only")
        || has("members only")
        || has("join this channel")
        || has("subscriber")
    {
        "members_only"
    } else if has("confirm your age")
        || has("age-restricted")
        || has("age restricted")
        || has("inappropriate for some users")
    {
        "age_restricted"
    } else if has("not available in your country")
        || has("available in your country")
        || has("geo restricted")
        || has("geo-restricted")
        || has("blocked it in your country")
    {
        "geo_blocked"
    } else if has("is live") || has("live event") || has("premieres in") {
        "live"
    } else if has("requested format is not available")
        || has("no audio")
        || has("does not have any audio")
    {
        "no_audio"
    } else if has("video unavailable")
        || has("has been removed")
        || has("does not exist")
        || has("is not available")
        || has("deleted video")
    {
        "unavailable"
    } else {
        "download_failed"
    }
}

fn entry_availability(entry: &Value) -> String {
    let title = entry
        .get("title")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_ascii_lowercase();
    if title.contains("private video") {
        return "private".to_owned();
    }
    if title.contains("deleted video") {
        return "unavailable".to_owned();
    }
    if let Some(live) = entry.get("live_status").and_then(Value::as_str) {
        if live == "is_live" || live == "is_upcoming" {
            return "live".to_owned();
        }
    }
    match entry
        .get("availability")
        .and_then(Value::as_str)
        .unwrap_or("public")
    {
        "private" => "private".to_owned(),
        "premium" | "subscriber_only" => "members_only".to_owned(),
        "needs_auth" => "private".to_owned(),
        _ => "available".to_owned(),
    }
}

fn entry_duration_ms(entry: &Value) -> Option<u64> {
    entry
        .get("duration")
        .and_then(Value::as_f64)
        .filter(|d| *d > 0.0)
        .map(|seconds| (seconds * 1000.0).round() as u64)
}

fn playlist_entry(entry: &Value, index: u32) -> Option<PlaylistEntry> {
    let video_id = entry
        .get("id")
        .and_then(Value::as_str)
        .filter(|id| !id.is_empty())?
        .to_owned();
    let url = entry
        .get("url")
        .and_then(Value::as_str)
        .filter(|url| url.starts_with("http"))
        .map(str::to_owned)
        .unwrap_or_else(|| format!("https://www.youtube.com/watch?v={video_id}"));
    let _ = index;
    Some(PlaylistEntry {
        title: entry
            .get("title")
            .and_then(Value::as_str)
            .unwrap_or("Untitled")
            .to_owned(),
        uploader: entry
            .get("uploader")
            .and_then(Value::as_str)
            .map(str::to_owned),
        duration_ms: entry_duration_ms(entry),
        thumbnail: entry
            .get("thumbnails")
            .and_then(Value::as_array)
            .and_then(|list| list.last())
            .and_then(|t| t.get("url"))
            .and_then(Value::as_str)
            .or_else(|| entry.get("thumbnail").and_then(Value::as_str))
            .map(str::to_owned),
        availability: entry_availability(entry),
        video_id,
        url,
    })
}

/// Parses `yt-dlp --flat-playlist -J` output.
pub fn parse_playlist_json(json: &str, playlist_end: Option<u32>) -> CoreResult<PlaylistInfo> {
    let root: Value = serde_json::from_str(json)
        .map_err(|e| CoreError::Tool(format!("invalid yt-dlp playlist json: {e}")))?;
    let id = root
        .get("id")
        .and_then(Value::as_str)
        .unwrap_or("playlist")
        .to_owned();
    let title = root
        .get("title")
        .and_then(Value::as_str)
        .unwrap_or("YouTube playlist")
        .to_owned();
    let mut entries = Vec::new();
    if let Some(items) = root.get("entries").and_then(Value::as_array) {
        for (index, item) in items.iter().enumerate() {
            if item.is_null() {
                continue;
            }
            if let Some(entry) = playlist_entry(item, index as u32) {
                entries.push(entry);
            }
        }
    }
    let reported_count = root
        .get("playlist_count")
        .and_then(Value::as_u64)
        .map(|c| c as u32)
        .or_else(|| {
            root.get("entries")
                .and_then(Value::as_array)
                .map(|list| list.len() as u32)
        });
    let truncated = matches!((reported_count, playlist_end), (Some(count), Some(end)) if end < count)
        || matches!((reported_count, root.get("entries").and_then(Value::as_array)), (Some(count), Some(list)) if (count as usize) > list.len());
    Ok(PlaylistInfo {
        id,
        title,
        uploader: root
            .get("uploader")
            .or_else(|| root.get("channel"))
            .and_then(Value::as_str)
            .map(str::to_owned),
        thumbnail: root
            .get("thumbnails")
            .and_then(Value::as_array)
            .and_then(|list| list.last())
            .and_then(|t| t.get("url"))
            .and_then(Value::as_str)
            .map(str::to_owned),
        webpage_url: root
            .get("webpage_url")
            .and_then(Value::as_str)
            .map(str::to_owned),
        entries,
        reported_count,
        truncated,
    })
}

fn push_network_args(
    args: &mut Vec<String>,
    cookies_file: Option<&str>,
    proxy: Option<&str>,
) {
    if let Some(cookies) = cookies_file.filter(|c| !c.is_empty()) {
        args.push("--cookies".into());
        args.push(cookies.into());
    }
    if let Some(proxy) = proxy.filter(|p| !p.is_empty()) {
        args.push("--proxy".into());
        args.push(proxy.into());
    }
}

fn validate_http_url(url: &str) -> CoreResult<()> {
    if url.starts_with("https://") || url.starts_with("http://") {
        Ok(())
    } else {
        Err(CoreError::InvalidArgument(
            "only http(s) URLs are accepted".to_owned(),
        ))
    }
}

/// Resolves a playlist with a flat listing: no per-video extraction, so a
/// 500-track playlist is one cheap request.
pub fn resolve_playlist(
    url: &str,
    cookies_file: Option<&str>,
    proxy: Option<&str>,
    playlist_end: Option<u32>,
) -> CoreResult<PlaylistInfo> {
    validate_http_url(url)?;
    let mut args: Vec<String> = vec![
        "--flat-playlist".into(),
        "-J".into(),
        "--ignore-errors".into(),
        "--no-warnings".into(),
    ];
    if let Some(end) = playlist_end.filter(|end| *end > 0) {
        args.push("--playlist-end".into());
        args.push(end.to_string());
    }
    push_youtube_extractor_args(
        &mut args,
        url,
        cookies_file.is_some_and(|c| !c.trim().is_empty()),
    );
    push_network_args(&mut args, cookies_file, proxy);
    args.push(url.into());
    let output = crate::media::run("yt-dlp", &args)?;
    let stdout = String::from_utf8_lossy(&output.stdout);
    parse_playlist_json(&stdout, playlist_end)
}

fn control_paths(output_dir: &str) -> (PathBuf, PathBuf, PathBuf) {
    let dir = Path::new(output_dir);
    (
        dir.join(DOWNLOAD_PROGRESS_FILE),
        dir.join(DOWNLOAD_CANCEL_FILE),
        dir.join(DOWNLOAD_LOG_FILE),
    )
}

fn append_log(path: &Path, line: &str) {
    if let Ok(mut file) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
    {
        let _ = writeln!(file, "{line}");
    }
}

fn write_progress(path: &Path, fields: &BTreeMap<&str, String>) {
    let payload = serde_json::to_vec(fields).unwrap_or_default();
    let tmp = path.with_extension("tmp");
    if std::fs::write(&tmp, payload).is_ok() {
        let _ = std::fs::rename(&tmp, path);
    }
}

fn clean_control_files(progress: &Path, cancel: &Path) {
    let _ = std::fs::remove_file(progress);
    let _ = std::fs::remove_file(cancel);
    let _ = std::fs::remove_file(progress.with_extension("tmp"));
}

fn remove_partial_files(dir: &Path) {
    let Ok(read_dir) = std::fs::read_dir(dir) else {
        return;
    };
    for entry in read_dir.flatten() {
        let path = entry.path();
        let name = path.file_name().and_then(|n| n.to_str()).unwrap_or("");
        if name.ends_with(".part") || name.ends_with(".ytdl") {
            let _ = std::fs::remove_file(&path);
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
struct ProgressItem {
    fraction: f64,
    title: Option<String>,
}

/// Downloads one entry as audio. The caller owns the quarantine directory; the
/// returned paths point at the raw yt-dlp output plus its info JSON and
/// thumbnail. Cancellation is requested by creating the cancel marker.
#[allow(clippy::too_many_arguments)]
pub fn download_entry(
    video_url: &str,
    output_dir: &str,
    audio_format: &str,
    audio_quality: Option<&str>,
    cookies_file: Option<&str>,
    cookies_from_browser: Option<&str>,
    proxy: Option<&str>,
) -> CoreResult<DownloadOutcome> {
    download_with_program(
        "yt-dlp",
        video_url,
        output_dir,
        audio_format,
        audio_quality,
        cookies_file,
        cookies_from_browser,
        proxy,
    )
}

#[allow(clippy::too_many_arguments)]
fn download_with_program(
    program: &str,
    video_url: &str,
    output_dir: &str,
    audio_format: &str,
    audio_quality: Option<&str>,
    cookies_file: Option<&str>,
    cookies_from_browser: Option<&str>,
    proxy: Option<&str>,
) -> CoreResult<DownloadOutcome> {
    validate_http_url(video_url)?;
    if !matches!(audio_format, "opus" | "m4a" | "mp3" | "flac") {
        return Err(CoreError::InvalidArgument(format!(
            "unsupported audio format: {audio_format}"
        )));
    }
    std::fs::create_dir_all(output_dir)?;
    let (progress_path, cancel_path, log_path) = control_paths(output_dir);
    clean_control_files(&progress_path, &cancel_path);
    let _ = std::fs::remove_file(&log_path);
    append_log(&log_path, &format!("Downloading {video_url}"));

    let template = Path::new(output_dir).join("%(id)s.%(ext)s");
    let mut args: Vec<String> = vec![
        "--no-playlist".into(),
        "-x".into(),
        "--audio-format".into(),
        audio_format.into(),
        "--audio-quality".into(),
        audio_quality.unwrap_or("0").into(),
        "--write-info-json".into(),
        "--write-thumbnail".into(),
        "--convert-thumbnails".into(),
        "jpg".into(),
        "--newline".into(),
        "--no-part".into(),
        "--retries".into(),
        "5".into(),
        "--fragment-retries".into(),
        "10".into(),
        "--socket-timeout".into(),
        "30".into(),
        "--sleep-requests".into(),
        "1".into(),
        "--progress".into(),
        "--progress-template".into(),
        "download:BLISSID_PROGRESS %(progress.downloaded_bytes)s \
         %(progress.total_bytes)s %(progress.total_bytes_estimate)s \
         %(progress.speed)s %(progress.eta)s"
            .into(),
        "--print".into(),
        "after_move:filepath".into(),
        "-o".into(),
        template.to_string_lossy().into_owned(),
    ];
    push_youtube_extractor_args(
        &mut args,
        video_url,
        cookies_file.is_some_and(|c| !c.trim().is_empty())
            || cookies_from_browser.is_some_and(|b| !b.trim().is_empty()),
    );
    push_network_args(&mut args, cookies_file, proxy);
    if let Some(browser) = cookies_from_browser.filter(|b| !b.is_empty()) {
        args.push("--cookies-from-browser".into());
        args.push(browser.into());
    }
    args.push(video_url.into());

    let mut child = Command::new(program)
        .args(&args)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| {
            CoreError::Tool(format!(
                "cannot run yt-dlp: {e} (is it installed and on PATH?)"
            ))
        })?;
    let stdout = child
        .stdout
        .take()
        .ok_or_else(|| CoreError::Tool("cannot capture yt-dlp stdout".to_owned()))?;
    let stderr = child
        .stderr
        .take()
        .ok_or_else(|| CoreError::Tool("cannot capture yt-dlp stderr".to_owned()))?;

    let (sender, receiver) = mpsc::channel::<(bool, String)>();
    let stdout_sender = sender.clone();
    std::thread::spawn(move || {
        for line in BufReader::new(stdout).lines().map_while(Result::ok) {
            if stdout_sender.send((false, line)).is_err() {
                break;
            }
        }
    });
    std::thread::spawn(move || {
        for line in BufReader::new(stderr).lines().map_while(Result::ok) {
            if sender.send((true, line)).is_err() {
                break;
            }
        }
    });

    let mut output_path: Option<String> = None;
    let mut title: Option<String> = None;
    let mut stderr_tail: Vec<String> = Vec::new();
    let mut stdout_tail: Vec<String> = Vec::new();
    let mut cancelled = false;
    let mut latest = ProgressItem {
        fraction: 0.0,
        title: None,
    };
    loop {
        match receiver.recv_timeout(Duration::from_millis(200)) {
            Ok((from_stderr, line)) => {
                let trimmed = line.trim();
                if let Some(parsed) = parse_progress_line(trimmed) {
                    latest.fraction = parsed.fraction;
                    let mut fields = BTreeMap::new();
                    fields.insert("fraction", format!("{:.4}", parsed.fraction));
                    if let Some(value) = parsed.downloaded_bytes {
                        fields.insert("downloaded_bytes", value.to_string());
                    }
                    if let Some(value) = parsed.total_bytes {
                        fields.insert("total_bytes", value.to_string());
                    }
                    if let Some(value) = parsed.speed {
                        fields.insert("speed", format!("{value:.0}"));
                    }
                    if let Some(value) = parsed.eta_secs {
                        fields.insert("eta", value.to_string());
                    }
                    if let Some(value) = &latest.title {
                        fields.insert("title", value.clone());
                    }
                    write_progress(&progress_path, &fields);
                } else if let Some(rest) = trimmed.strip_prefix("[download] Destination: ") {
                    let name = Path::new(rest).file_name().and_then(|n| n.to_str());
                    if let Some(name) = name {
                        title = Some(name.to_owned());
                        latest.title = title.clone();
                    }
                    append_log(&log_path, trimmed);
                } else if !trimmed.is_empty() {
                    append_log(&log_path, trimmed);
                    if !from_stderr && Path::new(trimmed).is_file() {
                        output_path = Some(trimmed.to_owned());
                    }
                    let tail = if from_stderr {
                        &mut stderr_tail
                    } else {
                        &mut stdout_tail
                    };
                    tail.push(trimmed.to_owned());
                    if tail.len() > 60 {
                        tail.remove(0);
                    }
                }
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => break,
        }
        if !cancelled && cancel_path.exists() {
            cancelled = true;
            let _ = child.kill();
            break;
        }
    }

    let status = child.wait()?;
    if cancelled {
        remove_partial_files(Path::new(output_dir));
    }
    clean_control_files(&progress_path, &cancel_path);

    if cancelled {
        return Err(CoreError::Tool("download cancelled".to_owned()));
    }
    if !status.success() {
        let message = stderr_tail.join("\n");
        return Err(CoreError::Tool(format!(
            "{}: {}",
            classify_download_error(&message),
            message.trim()
        )));
    }
    let output_path = output_path
        .or_else(|| {
            stdout_tail
                .iter()
                .rev()
                .find(|line| Path::new(line.as_str()).is_file())
                .cloned()
        })
        .ok_or_else(|| {
            CoreError::Tool(format!(
                "yt-dlp did not report an output file; log tail: {}",
                stdout_tail.join("\n")
            ))
        })?;

    let stem = Path::new(&output_path)
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    let info_json = find_sidecar(output_dir, &stem, ".info.json");
    let thumbnail = find_thumbnail(output_dir, &stem);
    let title = title
        .map(|t| t.trim_end_matches(".webm").to_owned())
        .or_else(|| Some(stem.clone()));
    Ok(DownloadOutcome {
        output_path,
        info_json_path: info_json,
        thumbnail_path: thumbnail,
        title,
        duration_ms: None,
        log_tail: stdout_tail.iter().rev().take(20).rev().cloned().collect::<Vec<_>>().join("\n"),
    })
}

fn find_sidecar(dir: &str, stem: &str, suffix: &str) -> Option<String> {
    let expected = format!("{stem}{suffix}");
    std::fs::read_dir(dir)
        .ok()?
        .flatten()
        .map(|entry| entry.path())
        .find(|path| {
            path.file_name()
                .and_then(|n| n.to_str())
                .map(|name| name == expected)
                .unwrap_or(false)
        })
        .map(|path| path.to_string_lossy().into_owned())
}

fn find_thumbnail(dir: &str, stem: &str) -> Option<String> {
    std::fs::read_dir(dir)
        .ok()?
        .flatten()
        .map(|entry| entry.path())
        .find(|path| {
            let name = path.file_name().and_then(|n| n.to_str()).unwrap_or("");
            name.starts_with(stem)
                && (name.ends_with(".jpg")
                    || name.ends_with(".jpeg")
                    || name.ends_with(".png")
                    || name.ends_with(".webp"))
        })
        .map(|path| path.to_string_lossy().into_owned())
}

/// Creates the cancel marker watched by [`download_entry`].
pub fn request_cancel(output_dir: &str) -> bool {
    let (_, cancel, _) = control_paths(output_dir);
    if let Some(parent) = cancel.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    std::fs::write(cancel, b"cancel").is_ok()
}

/// Reads the info JSON written by yt-dlp into a flat map of strings the Dart
/// side can consume without another dependency.
pub fn read_info_json(path: &str) -> CoreResult<BTreeMap<String, String>> {
    let text = std::fs::read_to_string(path)?;
    let value: Value = serde_json::from_str(&text)
        .map_err(|e| CoreError::Tool(format!("invalid info json: {e}")))?;
    let mut map = BTreeMap::new();
    if let Some(object) = value.as_object() {
        for (key, value) in object {
            let rendered = match value {
                Value::String(s) => s.clone(),
                Value::Null => continue,
                other => other.to_string(),
            };
            map.insert(key.clone(), rendered);
        }
    }
    Ok(map)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_progress_with_total_and_estimate() {
        let parsed = parse_progress_line("BLISSID_PROGRESS 250 1000 NA 1200.5 4").unwrap();
        assert!((parsed.fraction - 0.25).abs() < 1e-9);
        assert_eq!(parsed.total_bytes, Some(1000));
        assert_eq!(parsed.speed, Some(1200.5));
        assert_eq!(parsed.eta_secs, Some(4));
        let estimate = parse_progress_line("BLISSID_PROGRESS 500 NA 2000 NA NA").unwrap();
        assert!((estimate.fraction - 0.25).abs() < 1e-9);
        assert!(parse_progress_line("BLISSID_PROGRESS 500 NA NA").is_none());
        assert!(parse_progress_line("[download] 12.3% of 1MiB").is_none());
    }

    #[test]
    fn progress_is_clamped() {
        let parsed = parse_progress_line("BLISSID_PROGRESS 2000 1000 NA NA NA").unwrap();
        assert_eq!(parsed.fraction, 1.0);
    }

    #[test]
    fn duration_matching_uses_a_tolerance() {
        assert!(duration_matches(180_000, 184_000, 5_000));
        assert!(!duration_matches(180_000, 186_000, 5_000));
        assert!(duration_matches(0, 0, 5_000));
    }

    #[test]
    fn classifies_expected_failures() {
        assert_eq!(classify_download_error("ERROR: Private video"), "private");
        assert_eq!(
            classify_download_error("This video is members-only"),
            "members_only"
        );
        assert_eq!(
            classify_download_error("Sign in to confirm your age"),
            "age_restricted"
        );
        assert_eq!(
            classify_download_error("The uploader has not made this video available in your country"),
            "geo_blocked"
        );
        assert_eq!(classify_download_error("This is a live event"), "live");
        assert_eq!(
            classify_download_error("Video unavailable"),
            "unavailable"
        );
        assert_eq!(
            classify_download_error("Requested format is not available"),
            "no_audio"
        );
        assert_eq!(classify_download_error("HTTP Error 500"), "download_failed");
    }

    #[test]
    fn parses_a_flat_playlist_with_unavailable_items() {
        let json = r#"{
          "id": "PL1",
          "title": "Fixture Album",
          "uploader": "Fixture Artist",
          "playlist_count": 3,
          "entries": [
            {"id": "aaa", "title": "One", "uploader": "Fixture Artist", "duration": 180},
            {"id": "bbb", "title": "Private video", "availability": "private"},
            {"id": "ccc", "title": "Live", "live_status": "is_live", "duration": 60}
          ]
        }"#;
        let playlist = parse_playlist_json(json, None).unwrap();
        assert_eq!(playlist.title, "Fixture Album");
        assert_eq!(playlist.entries.len(), 3);
        assert_eq!(playlist.entries[0].availability, "available");
        assert_eq!(playlist.entries[0].duration_ms, Some(180_000));
        assert_eq!(playlist.entries[1].availability, "private");
        assert_eq!(playlist.entries[2].availability, "live");
        assert!(!playlist.truncated);
    }

    #[test]
    fn detects_truncated_playlists() {
        let json = r#"{"id":"PL2","title":"Long","playlist_count":100,
          "entries":[{"id":"a","title":"A"},{"id":"b","title":"B"}]}"#;
        assert!(parse_playlist_json(json, None).unwrap().truncated);
        assert!(parse_playlist_json(json, Some(1)).unwrap().truncated);
    }

    #[test]
    fn requests_forgiving_youtube_clients() {
        let env_value = std::env::var(YOUTUBE_PLAYER_CLIENTS_ENV).ok();
        let expected_clients = youtube_player_clients(env_value.as_deref());
        let mut args = Vec::new();
        push_youtube_extractor_args(
            &mut args,
            "https://www.youtube.com/watch?v=abc",
            false,
        );
        match expected_clients {
            Some(clients) => assert_eq!(
                args,
                vec![
                    "--extractor-args".to_owned(),
                    format!("youtube:player_client={clients}"),
                ]
            ),
            None => assert!(args.is_empty()),
        }
        assert!(YOUTUBE_PLAYER_CLIENTS.contains("visionos"));
        assert_eq!(
            youtube_player_clients(Some("web_creator")),
            Some("web_creator".to_owned())
        );
        assert_eq!(youtube_player_clients(Some("  ")), None);
    }

    #[test]
    fn skips_youtube_client_override_for_cookies_and_other_extractors() {
        let mut args = Vec::new();
        push_youtube_extractor_args(
            &mut args,
            "https://www.youtube.com/watch?v=abc",
            true,
        );
        assert!(args.is_empty());
        push_youtube_extractor_args(
            &mut args,
            "https://soundcloud.com/artist/track",
            false,
        );
        assert!(args.is_empty());
        assert!(is_youtube_url("https://music.youtube.com/@channel/videos"));
    }

    #[test]
    fn rejects_non_http_urls() {
        assert!(resolve_playlist("file:///etc/passwd", None, None, None).is_err());
        assert!(download_entry("ftp://x/y", "/tmp", "opus", None, None, None, None).is_err());
    }

    #[cfg(unix)]
    fn write_script(dir: &Path, name: &str, body: &str) -> PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let path = dir.join(name);
        std::fs::write(&path, format!("#!/bin/sh\n{body}\n")).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        path
    }

    #[cfg(unix)]
    #[test]
    fn a_cancel_marker_kills_the_child() {
        let temp = tempfile::tempdir().unwrap();
        let out = temp.path().join("music");
        std::fs::create_dir_all(&out).unwrap();
        let script = write_script(temp.path(), "slow-yt-dlp.sh", "sleep 5");
        let script = script.to_str().unwrap().to_owned();
        let out_dir = out.to_str().unwrap().to_owned();
        let handle = std::thread::spawn(move || {
            download_with_program(
                &script,
                "https://example.com/audio",
                &out_dir,
                "opus",
                None,
                None,
                None,
                None,
            )
        });
        std::thread::sleep(Duration::from_millis(400));
        std::fs::write(out.join(DOWNLOAD_CANCEL_FILE), b"cancel").unwrap();
        let error = handle.join().unwrap().unwrap_err();
        assert!(error.to_string().contains("cancelled"), "{error}");
        assert!(!out.join(DOWNLOAD_CANCEL_FILE).exists());
    }
}
