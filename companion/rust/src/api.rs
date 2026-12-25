// SPDX-License-Identifier: GPL-3.0-or-later
//! flutter_rust_bridge surface. Keep this module deliberately small and flat:
//! plain structs, strings and vectors only.

use crate::analysis;
use crate::hashing;
use crate::media;
use crate::tagging::{self, TagSet};
use crate::youtube;

#[derive(Debug, Clone, Default, PartialEq)]
pub struct TagSetDto {
    pub title: Option<String>,
    pub artists: Option<Vec<String>>,
    pub album: Option<String>,
    pub album_artists: Option<Vec<String>>,
    pub genres: Option<Vec<String>>,
    pub year: Option<i32>,
    pub track_number: Option<u32>,
    pub track_total: Option<u32>,
    pub disc_number: Option<u32>,
    pub disc_total: Option<u32>,
    pub lyrics: Option<String>,
    pub comment: Option<String>,
    pub composer: Option<String>,
}

impl From<TagSetDto> for TagSet {
    fn from(value: TagSetDto) -> Self {
        Self {
            title: value.title,
            artists: value.artists,
            album: value.album,
            album_artists: value.album_artists,
            genres: value.genres,
            year: value.year,
            track_number: value.track_number,
            track_total: value.track_total,
            disc_number: value.disc_number,
            disc_total: value.disc_total,
            lyrics: value.lyrics,
            comment: value.comment,
            composer: value.composer,
        }
    }
}

impl From<TagSet> for TagSetDto {
    fn from(value: TagSet) -> Self {
        Self {
            title: value.title,
            artists: value.artists,
            album: value.album,
            album_artists: value.album_artists,
            genres: value.genres,
            year: value.year,
            track_number: value.track_number,
            track_total: value.track_total,
            disc_number: value.disc_number,
            disc_total: value.disc_total,
            lyrics: value.lyrics,
            comment: value.comment,
            composer: value.composer,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct TagSnapshotDto {
    pub tags: TagSetDto,
    pub duration_ms: u64,
    pub format: String,
    pub has_embedded_artwork: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct StreamInfoDto {
    pub index: u32,
    pub codec_type: String,
    pub codec_name: Option<String>,
    pub sample_rate: Option<u32>,
    pub channels: Option<u32>,
    pub bit_rate: Option<i64>,
    pub duration_ms: Option<u64>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct MediaInfoDto {
    pub path: String,
    pub format_name: Option<String>,
    pub duration_ms: u64,
    pub size_bytes: u64,
    pub bit_rate: Option<i64>,
    pub streams: Vec<StreamInfoDto>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct TranscodeResultDto {
    pub output_path: String,
    pub duration_ms: u64,
    pub size_bytes: u64,
    pub codec: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct PlaylistEntryDto {
    pub video_id: String,
    pub title: String,
    pub uploader: Option<String>,
    pub duration_ms: Option<u64>,
    pub url: String,
    pub thumbnail: Option<String>,
    pub availability: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct PlaylistInfoDto {
    pub id: String,
    pub title: String,
    pub uploader: Option<String>,
    pub thumbnail: Option<String>,
    pub webpage_url: Option<String>,
    pub entries: Vec<PlaylistEntryDto>,
    pub reported_count: Option<u32>,
    pub truncated: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct DownloadOutcomeDto {
    pub output_path: String,
    pub info_json_path: Option<String>,
    pub thumbnail_path: Option<String>,
    pub title: Option<String>,
    pub duration_ms: Option<u64>,
    pub log_tail: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct InfoFieldDto {
    pub key: String,
    pub value: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ToolVersionsDto {
    pub ffmpeg: String,
    pub ffprobe: String,
    pub yt_dlp: String,
}

pub fn resolve_playlist(
    url: String,
    cookies_file: Option<String>,
    proxy: Option<String>,
    playlist_end: Option<u32>,
) -> Result<PlaylistInfoDto, String> {
    let info = youtube::resolve_playlist(
        &url,
        cookies_file.as_deref(),
        proxy.as_deref(),
        playlist_end,
    )
    .map_err(String::from)?;
    Ok(PlaylistInfoDto {
        id: info.id,
        title: info.title,
        uploader: info.uploader,
        thumbnail: info.thumbnail,
        webpage_url: info.webpage_url,
        entries: info
            .entries
            .into_iter()
            .map(|entry| PlaylistEntryDto {
                video_id: entry.video_id,
                title: entry.title,
                uploader: entry.uploader,
                duration_ms: entry.duration_ms,
                url: entry.url,
                thumbnail: entry.thumbnail,
                availability: entry.availability,
            })
            .collect(),
        reported_count: info.reported_count,
        truncated: info.truncated,
    })
}

pub fn download_entry(
    video_url: String,
    output_dir: String,
    audio_format: String,
    audio_quality: Option<String>,
    cookies_file: Option<String>,
    cookies_from_browser: Option<String>,
    proxy: Option<String>,
) -> Result<DownloadOutcomeDto, String> {
    let outcome = youtube::download_entry(
        &video_url,
        &output_dir,
        &audio_format,
        audio_quality.as_deref(),
        cookies_file.as_deref(),
        cookies_from_browser.as_deref(),
        proxy.as_deref(),
    )
    .map_err(String::from)?;
    Ok(DownloadOutcomeDto {
        output_path: outcome.output_path,
        info_json_path: outcome.info_json_path,
        thumbnail_path: outcome.thumbnail_path,
        title: outcome.title,
        duration_ms: outcome.duration_ms,
        log_tail: outcome.log_tail,
    })
}

/// Creates the cancel marker watched by a running `download_entry`.
pub fn request_download_cancel(output_dir: String) -> bool {
    youtube::request_cancel(&output_dir)
}

pub fn read_info_json(path: String) -> Result<Vec<InfoFieldDto>, String> {
    let fields = youtube::read_info_json(&path).map_err(String::from)?;
    Ok(fields
        .into_iter()
        .map(|(key, value)| InfoFieldDto { key, value })
        .collect())
}

pub fn read_audio_tags(path: String) -> Result<TagSnapshotDto, String> {
    let snapshot = tagging::read_tags(&path).map_err(String::from)?;
    Ok(TagSnapshotDto {
        tags: snapshot.tags.into(),
        duration_ms: snapshot.duration_ms,
        format: snapshot.format,
        has_embedded_artwork: snapshot.has_embedded_artwork,
    })
}

pub fn write_audio_tags(
    path: String,
    tags: TagSetDto,
    cover_path: Option<String>,
) -> Result<TagSnapshotDto, String> {
    let snapshot =
        tagging::write_tags(&path, &tags.into(), cover_path.as_deref()).map_err(String::from)?;
    Ok(TagSnapshotDto {
        tags: snapshot.tags.into(),
        duration_ms: snapshot.duration_ms,
        format: snapshot.format,
        has_embedded_artwork: snapshot.has_embedded_artwork,
    })
}

pub fn extract_audio_artwork(path: String, out_path: String) -> Result<bool, String> {
    tagging::extract_artwork(&path, &out_path).map_err(Into::into)
}

pub fn sha256_of_file(path: String) -> Result<String, String> {
    hashing::sha256_file(&path).map_err(Into::into)
}

pub fn probe_media_file(path: String) -> Result<MediaInfoDto, String> {
    let info = media::probe_media(&path).map_err(String::from)?;
    Ok(MediaInfoDto {
        path: info.path,
        format_name: info.format_name,
        duration_ms: info.duration_ms,
        size_bytes: info.size_bytes,
        bit_rate: info.bit_rate,
        streams: info
            .streams
            .into_iter()
            .map(|s| StreamInfoDto {
                index: s.index,
                codec_type: s.codec_type,
                codec_name: s.codec_name,
                sample_rate: s.sample_rate,
                channels: s.channels,
                bit_rate: s.bit_rate,
                duration_ms: s.duration_ms,
            })
            .collect(),
    })
}

pub fn transcode_audio(
    input: String,
    output: String,
    codec: String,
    bitrate_kbps: Option<u32>,
    sample_rate: Option<u32>,
    audio_only: bool,
) -> Result<TranscodeResultDto, String> {
    let result = media::transcode(
        &input,
        &output,
        &codec,
        bitrate_kbps,
        sample_rate,
        audio_only,
    )
    .map_err(String::from)?;
    Ok(TranscodeResultDto {
        output_path: result.output_path,
        duration_ms: result.duration_ms,
        size_bytes: result.size_bytes,
        codec: result.codec,
    })
}

pub fn external_tool_versions() -> ToolVersionsDto {
    let versions = media::tool_versions();
    let get = |prefix: &str| {
        versions
            .iter()
            .find(|v| v.starts_with(prefix))
            .cloned()
            .unwrap_or_else(|| format!("{prefix} not found"))
    };
    ToolVersionsDto {
        ffmpeg: get("ffmpeg:"),
        ffprobe: get("ffprobe:"),
        yt_dlp: get("yt-dlp:"),
    }
}


/// Decodes an audio file and returns its Blissid feature vector (23 floats).
/// `is_opus` selects the built-in Opus path on Android; on desktop the
/// wrapper transparently decodes Opus through ffmpeg first.
pub fn analyze_audio_file(path: String, is_opus: bool) -> Result<Vec<f32>, String> {
    analysis::analyze_file(&path, is_opus).map_err(String::from)
}
