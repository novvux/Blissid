// SPDX-License-Identifier: GPL-3.0-or-later
//! Blissid engine wrapper: decodes audio and returns the bliss feature vector
//! shared with the Android player via `blissid-core`.
//!
//! `blissid-core` includes its vendored-libopus Opus decoder only on Android.
//! On desktop hosts Opus files are first expanded by `ffmpeg` into a float PCM
//! WAV (same libopus decoding, no integer quantisation) and then analysed by
//! the same Symphonia path as FLAC/MP3/AAC/WAV.

use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use crate::error::{CoreError, CoreResult};

/// Dimension of the bliss feature vector produced by blissid-core.
pub const FEATURE_DIMENSIONS: usize = 23;

static TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

/// True when the file extension selects the Opus decoder path.
pub fn is_opus_path(path: &str) -> bool {
    Path::new(path)
        .extension()
        .and_then(|ext| ext.to_str())
        .map(|ext| ext.eq_ignore_ascii_case("opus"))
        .unwrap_or(false)
}

fn analyze_direct(path: &str, is_opus: bool) -> CoreResult<Vec<f32>> {
    blissid_core::analysis::analyze_audio_file(path, is_opus)
        .map_err(|error| CoreError::Analysis(error.to_string()))
}

fn validate(features: Vec<f32>) -> CoreResult<Vec<f32>> {
    if features.len() != FEATURE_DIMENSIONS {
        return Err(CoreError::Analysis(format!(
            "unexpected feature vector length {} (expected {FEATURE_DIMENSIONS})",
            features.len()
        )));
    }
    if features.iter().any(|value| !value.is_finite()) {
        return Err(CoreError::Analysis(
            "feature vector contains non-finite values".to_owned(),
        ));
    }
    Ok(features)
}

fn temp_wav_path() -> PathBuf {
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_nanos())
        .unwrap_or(0);
    let seq = TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    std::env::temp_dir().join(format!(
        "blissid-analysis-{}-{stamp}-{seq}.wav",
        std::process::id()
    ))
}

#[cfg(not(target_os = "android"))]
fn analyze_opus_with_ffmpeg(path: &str) -> CoreResult<Vec<f32>> {
    if !Path::new(path).is_file() {
        return Err(CoreError::InvalidArgument(format!(
            "not a file: {path}"
        )));
    }
    let wav = temp_wav_path();
    let output = Command::new("ffmpeg")
        .args([
            "-hide_banner",
            "-loglevel",
            "error",
            "-nostdin",
            "-y",
            "-i",
            path,
            "-map",
            "0:a:0",
            "-vn",
            "-sn",
            "-dn",
            "-map_metadata",
            "-1",
            "-c:a",
            "pcm_f32le",
        ])
        .arg(&wav)
        .output()
        .map_err(|error| {
            CoreError::Tool(format!(
                "cannot run ffmpeg for Opus analysis: {error} (is it installed and on PATH?)"
            ))
        })?;
    if !output.status.success() {
        let _ = std::fs::remove_file(&wav);
        let stderr = String::from_utf8_lossy(&output.stderr);
        let tail: String = stderr
            .chars()
            .rev()
            .take(2000)
            .collect::<String>()
            .chars()
            .rev()
            .collect();
        return Err(CoreError::Tool(format!(
            "ffmpeg could not decode Opus for analysis ({}): {}",
            output.status,
            tail.trim()
        )));
    }
    let result = analyze_direct(wav.to_string_lossy().as_ref(), false);
    let _ = std::fs::remove_file(&wav);
    result
}

/// Analyses an audio file through blissid-core and validates the vector.
pub fn analyze_file(path: &str, is_opus: bool) -> CoreResult<Vec<f32>> {
    if !Path::new(path).is_file() {
        return Err(CoreError::InvalidArgument(format!(
            "not a file: {path}"
        )));
    }
    let opus = is_opus || is_opus_path(path);
    #[cfg(target_os = "android")]
    {
        return validate(analyze_direct(path, opus)?);
    }
    #[cfg(not(target_os = "android"))]
    {
        if opus {
            return validate(analyze_opus_with_ffmpeg(path)?);
        }
        validate(analyze_direct(path, false)?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn write_sine_wav(path: &Path, frequency: f32, seconds: u32) {
        let spec = hound::WavSpec {
            channels: 1,
            sample_rate: 44_100,
            bits_per_sample: 16,
            sample_format: hound::SampleFormat::Int,
        };
        let mut writer = hound::WavWriter::create(path, spec).unwrap();
        let total = 44_100u32 * seconds;
        for i in 0..total {
            let value =
                ((i as f32 * frequency * 2.0 * std::f32::consts::PI / 44_100.0).sin() * 12000.0)
                    as i16;
            writer.write_sample(value).unwrap();
        }
        writer.finalize().unwrap();
    }

    #[test]
    fn analyzes_wav_with_23_finite_deterministic_features() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("tone.wav");
        write_sine_wav(&path, 440.0, 2);
        let path_str = path.to_str().unwrap();

        let first = analyze_file(path_str, false).expect("analysis");
        let second = analyze_file(path_str, false).expect("analysis");
        assert_eq!(first.len(), FEATURE_DIMENSIONS);
        assert!(first.iter().all(|value| value.is_finite()));
        assert_eq!(first, second, "analysis must be deterministic");

        let other_path = dir.path().join("other.wav");
        write_sine_wav(&other_path, 1320.0, 2);
        let other = analyze_file(other_path.to_str().unwrap(), false).expect("analysis");
        assert_eq!(other.len(), FEATURE_DIMENSIONS);
        assert_ne!(first, other, "different audio should yield different vectors");
    }

    #[test]
    fn rejects_missing_and_non_audio_files() {
        let missing = analyze_file("/definitely/not/here.wav", false).unwrap_err();
        assert!(matches!(missing, CoreError::InvalidArgument(_)));
        let dir = tempfile::tempdir().unwrap();
        let junk = dir.path().join("junk.flac");
        let mut file = std::fs::File::create(&junk).unwrap();
        file.write_all(b"not really audio").unwrap();
        let error = analyze_file(junk.to_str().unwrap(), false).unwrap_err();
        assert!(matches!(error, CoreError::Analysis(_)), "{error}");
    }

    #[test]
    fn detects_opus_by_extension() {
        assert!(is_opus_path("/music/song.opus"));
        assert!(is_opus_path("/music/song.OPUS"));
        assert!(!is_opus_path("/music/song.flac"));
        assert!(!is_opus_path("/music/opus"));
    }

    #[test]
    fn analyzes_opus_via_ffmpeg_fallback_when_available() {
        let dir = tempfile::tempdir().unwrap();
        let wav = dir.path().join("tone.wav");
        write_sine_wav(&wav, 440.0, 2);
        let opus = dir.path().join("tone.opus");
        let generated = Command::new("ffmpeg")
            .args([
                "-hide_banner",
                "-loglevel",
                "error",
                "-y",
                "-i",
                wav.to_str().unwrap(),
                "-c:a",
                "libopus",
                "-b:a",
                "64k",
                opus.to_str().unwrap(),
            ])
            .status();
        let Ok(status) = generated else {
            eprintln!("ffmpeg not available; skipping opus fallback test");
            return;
        };
        if !status.success() {
            eprintln!("ffmpeg cannot encode libopus; skipping opus fallback test");
            return;
        }
        let features = analyze_file(opus.to_str().unwrap(), true).expect("opus analysis");
        assert_eq!(features.len(), FEATURE_DIMENSIONS);
        assert!(features.iter().all(|value| value.is_finite()));
        let second = analyze_file(opus.to_str().unwrap(), true).expect("opus analysis");
        assert_eq!(features, second);
    }
}
