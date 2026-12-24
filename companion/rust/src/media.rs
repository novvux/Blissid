// SPDX-License-Identifier: GPL-3.0-or-later
//! ffmpeg/ffprobe orchestration. Every function is a thin, testable wrapper
//! around an external process: no shell interpolation, arguments are passed as
//! a vector.

use std::path::{Path, PathBuf};
use std::process::{Command, Output};

use serde::{Deserialize, Serialize};

use crate::error::{CoreError, CoreResult};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct StreamInfo {
    pub index: u32,
    pub codec_type: String,
    pub codec_name: Option<String>,
    pub sample_rate: Option<u32>,
    pub channels: Option<u32>,
    pub bit_rate: Option<i64>,
    pub duration_ms: Option<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct MediaInfo {
    pub path: String,
    pub format_name: Option<String>,
    pub duration_ms: u64,
    pub size_bytes: u64,
    pub bit_rate: Option<i64>,
    pub streams: Vec<StreamInfo>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct TranscodeResult {
    pub output_path: String,
    pub duration_ms: u64,
    pub size_bytes: u64,
    pub codec: Option<String>,
}

/// Runs a program and maps a non-zero exit to a tool error with a stderr tail.
pub(crate) fn run(program: &str, args: &[String]) -> CoreResult<Output> {
    let output = Command::new(program).args(args).output().map_err(|e| {
        CoreError::Tool(format!(
            "cannot run {program}: {e} (is it installed and on PATH?)"
        ))
    })?;
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        let tail: String = stderr
            .chars()
            .rev()
            .take(4000)
            .collect::<String>()
            .chars()
            .rev()
            .collect();
        return Err(CoreError::Tool(format!(
            "{program} exited with {}: {}",
            output.status,
            tail.trim()
        )));
    }
    Ok(output)
}

fn ffprobe_json(path: &str) -> CoreResult<serde_json::Value> {
    let args = vec![
        "-v".into(),
        "error".into(),
        "-print_format".into(),
        "json".into(),
        "-show_format".into(),
        "-show_streams".into(),
        path.into(),
    ];
    let output = run("ffprobe", &args)?;
    serde_json::from_slice(&output.stdout)
        .map_err(|e| CoreError::Tool(format!("invalid ffprobe json: {e}")))
}

fn parse_duration_ms(value: Option<&serde_json::Value>) -> u64 {
    value
        .and_then(|v| v.as_str())
        .and_then(|s| s.parse::<f64>().ok())
        .map(|seconds| (seconds * 1000.0).round().max(0.0) as u64)
        .unwrap_or(0)
}

/// Probes a media file with ffprobe.
pub fn probe_media(path: &str) -> CoreResult<MediaInfo> {
    if !Path::new(path).is_file() {
        return Err(CoreError::InvalidArgument(format!("not a file: {path}")));
    }
    let json = ffprobe_json(path)?;
    let format = json.get("format");
    let duration_ms = parse_duration_ms(format.and_then(|f| f.get("duration")));
    let size_bytes = format
        .and_then(|f| f.get("size"))
        .and_then(|v| v.as_str())
        .and_then(|s| s.parse::<u64>().ok())
        .unwrap_or_else(|| std::fs::metadata(path).map(|m| m.len()).unwrap_or(0));
    let format_name = format
        .and_then(|f| f.get("format_name"))
        .and_then(|v| v.as_str())
        .map(str::to_owned);
    let bit_rate = format
        .and_then(|f| f.get("bit_rate"))
        .and_then(|v| v.as_str())
        .and_then(|s| s.parse::<i64>().ok());
    let mut streams = Vec::new();
    if let Some(items) = json.get("streams").and_then(|s| s.as_array()) {
        for (index, stream) in items.iter().enumerate() {
            let get_str = |key: &str| stream.get(key).and_then(|v| v.as_str()).map(str::to_owned);
            let get_u32 = |key: &str| {
                stream
                    .get(key)
                    .and_then(|v| v.as_str())
                    .and_then(|s| s.parse::<u32>().ok())
            };
            streams.push(StreamInfo {
                index: index as u32,
                codec_type: get_str("codec_type").unwrap_or_default(),
                codec_name: get_str("codec_name"),
                sample_rate: get_u32("sample_rate"),
                channels: get_u32("channels"),
                bit_rate: get_str("bit_rate").and_then(|s| s.parse::<i64>().ok()),
                duration_ms: Some(parse_duration_ms(stream.get("duration"))).filter(|d| *d > 0),
            });
        }
    }
    if !streams.iter().any(|s| s.codec_type == "audio") {
        return Err(CoreError::Media(format!(
            "no audio stream found in {path}"
        )));
    }
    Ok(MediaInfo {
        path: path.to_owned(),
        format_name,
        duration_ms,
        size_bytes,
        bit_rate,
        streams,
    })
}

fn default_extension(codec: &str) -> &'static str {
    match codec {
        "mp3" | "libmp3lame" => ".mp3",
        "aac" => ".m4a",
        "opus" | "libopus" => ".opus",
        "vorbis" | "libvorbis" => ".ogg",
        "flac" => ".flac",
        "alac" => ".m4a",
        "wav" => ".wav",
        _ => ".mka",
    }
}

/// Transcodes a file with ffmpeg and verifies the output with ffprobe.
pub fn transcode(
    input: &str,
    output: &str,
    codec: &str,
    bitrate_kbps: Option<u32>,
    sample_rate: Option<u32>,
    audio_only: bool,
) -> CoreResult<TranscodeResult> {
    if !Path::new(input).is_file() {
        return Err(CoreError::InvalidArgument(format!("not a file: {input}")));
    }
    let source = probe_media(input)?;
    let mut out_path = PathBuf::from(output);
    if out_path.extension().is_none() {
        out_path.set_extension(&default_extension(codec)[1..]);
    }
    if let Some(parent) = out_path.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)?;
        }
    }
    if out_path.exists() {
        std::fs::remove_file(&out_path)?;
    }
    let mut args: Vec<String> = vec!["-hide_banner".into(), "-nostdin".into(), "-y".into()];
    args.push("-i".into());
    args.push(input.into());
    if audio_only {
        args.push("-vn".into());
    }
    args.push("-c:a".into());
    args.push(codec.into());
    if let Some(kbps) = bitrate_kbps {
        args.push("-b:a".into());
        args.push(format!("{kbps}k"));
    }
    if let Some(rate) = sample_rate {
        args.push("-ar".into());
        args.push(rate.to_string());
    }
    args.push(out_path.to_string_lossy().into_owned());
    run("ffmpeg", &args)?;

    let out_str = out_path.to_string_lossy().into_owned();
    let result = probe_media(&out_str)?;
    if result.size_bytes == 0 {
        return Err(CoreError::Tool("ffmpeg produced an empty file".to_owned()));
    }
    if source.duration_ms > 0 && result.duration_ms > 0 {
        let diff = source.duration_ms.abs_diff(result.duration_ms);
        let tolerance = (source.duration_ms / 50).max(1500);
        if diff > tolerance {
            return Err(CoreError::Tool(format!(
                "transcoded duration {}ms differs from source {}ms by more than {tolerance}ms",
                result.duration_ms, source.duration_ms
            )));
        }
    }
    let codec = result
        .streams
        .iter()
        .find(|s| s.codec_type == "audio")
        .and_then(|s| s.codec_name.clone());
    Ok(TranscodeResult {
        output_path: out_str,
        duration_ms: result.duration_ms,
        size_bytes: result.size_bytes,
        codec,
    })
}

/// Returns the installed versions of the external tools the companion uses.
pub fn tool_versions() -> Vec<String> {
    let mut out = Vec::new();
    for (program, args) in [
        ("ffmpeg", vec!["-version"]),
        ("ffprobe", vec!["-version"]),
        ("yt-dlp", vec!["--version"]),
    ] {
        let version = Command::new(program)
            .args(args)
            .output()
            .ok()
            .filter(|o| o.status.success())
            .map(|o| {
                String::from_utf8_lossy(&o.stdout)
                    .lines()
                    .next()
                    .unwrap_or("")
                    .to_owned()
            })
            .unwrap_or_else(|| "not found".to_owned());
        out.push(format!("{program}: {version}"));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn probe_rejects_missing_file() {
        let err = probe_media("/definitely/not/here.mp3").unwrap_err();
        assert!(matches!(err, CoreError::InvalidArgument(_)));
    }
}
