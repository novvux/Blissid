// SPDX-License-Identifier: GPL-3.0-or-later
//! Tag reading and writing through lofty, with artwork support.

use std::fs::File;
use std::io::BufReader;
use std::path::Path;

use lofty::config::WriteOptions;
use lofty::file::{FileType, TaggedFile};
use lofty::picture::Picture;
use lofty::prelude::*;
use lofty::probe::Probe;
use lofty::tag::{Tag, TagType};

use crate::error::{CoreError, CoreResult};

/// A format-neutral tag payload. Fields are optional so a batch edit can mean
/// "leave this alone"; empty strings clear a field instead.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct TagSet {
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

#[derive(Debug, Clone, PartialEq)]
pub struct TagSnapshot {
    pub tags: TagSet,
    pub duration_ms: u64,
    pub format: String,
    pub has_embedded_artwork: bool,
}

fn tag_error(e: impl std::fmt::Display) -> CoreError {
    CoreError::Tag(e.to_string())
}

fn open(path: &str) -> CoreResult<TaggedFile> {
    Probe::open(Path::new(path))
        .map_err(tag_error)?
        .read()
        .map_err(tag_error)
}

fn primary(tagged: &TaggedFile) -> Option<&Tag> {
    tagged.primary_tag().or_else(|| tagged.first_tag())
}

fn split_people(value: Option<&str>) -> Vec<String> {
    value
        .unwrap_or_default()
        .split([';', '\0'])
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect()
}

fn split_genres(value: Option<&str>) -> Vec<String> {
    value
        .unwrap_or_default()
        .split([';', '\0'])
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect()
}

pub fn read_tags(path: &str) -> CoreResult<TagSnapshot> {
    let tagged = open(path)?;
    let tag = primary(&tagged);
    let duration_ms = tagged.properties().duration().as_millis() as u64;
    let format = format!("{:?}", tagged.file_type());
    let track_number = tag.and_then(|t| t.track());
    let track_total = tag.and_then(|t| t.track_total());
    let disc_number = tag.and_then(|t| t.disk());
    let disc_total = tag.and_then(|t| t.disk_total());
    let tags = TagSet {
        title: tag.and_then(|t| t.title()).map(|s| s.to_string()),
        artists: tag.map(|t| split_people(t.artist().as_deref())),
        album: tag.and_then(|t| t.album()).map(|s| s.to_string()),
        album_artists: tag.map(|t| split_people(t.get_string(ItemKey::AlbumArtist))),
        genres: tag.map(|t| split_genres(t.genre().as_deref())),
        year: tag.and_then(|t| t.date()).map(|t| t.year as i32),
        track_number,
        track_total,
        disc_number,
        disc_total,
        lyrics: tag
            .and_then(|t| t.get_string(ItemKey::UnsyncLyrics).or_else(|| t.get_string(ItemKey::Lyrics)))
            .map(str::to_owned),
        comment: tag.and_then(|t| t.comment()).map(|s| s.to_string()),
        composer: tag
            .and_then(|t| t.get_string(ItemKey::Composer))
            .map(str::to_owned),
    };
    let has_embedded_artwork = tag.map(|t| !t.pictures().is_empty()).unwrap_or(false);
    Ok(TagSnapshot {
        tags,
        duration_ms,
        format,
        has_embedded_artwork,
    })
}

fn default_tag_type(file_type: FileType) -> TagType {
    match file_type {
        FileType::Flac | FileType::Vorbis | FileType::Opus | FileType::Speex => {
            TagType::VorbisComments
        }
        FileType::Mp4 | FileType::Aac => TagType::Mp4Ilst,
        FileType::Ape => TagType::Ape,
        _ => TagType::Id3v2,
    }
}

fn apply(tag: &mut Tag, set: &TagSet) {
    if let Some(value) = &set.title {
        if value.is_empty() {
            tag.remove_title();
        } else {
            tag.set_title(value.clone());
        }
    }
    if let Some(values) = &set.artists {
        if values.is_empty() {
            tag.remove_artist();
        } else {
            tag.set_artist(values.join("; "));
        }
    }
    if let Some(value) = &set.album {
        if value.is_empty() {
            tag.remove_album();
        } else {
            tag.set_album(value.clone());
        }
    }
    if let Some(values) = &set.album_artists {
        if values.is_empty() {
            tag.remove_key(ItemKey::AlbumArtist);
        } else {
            tag.insert_text(ItemKey::AlbumArtist, values.join("; "));
        }
    }
    if let Some(values) = &set.genres {
        if values.is_empty() {
            tag.remove_genre();
        } else {
            tag.set_genre(values.join("; "));
        }
    }
    if let Some(year) = set.year {
        if year <= 0 {
            tag.remove_date();
        } else {
            let mut timestamp = tag.date().unwrap_or_default();
            timestamp.year = year as u16;
            tag.set_date(timestamp);
        }
    }
    if let Some(number) = set.track_number {
        if number == 0 {
            tag.remove_track();
        } else {
            tag.set_track(number);
        }
    }
    if let Some(total) = set.track_total {
        if total == 0 {
            tag.remove_track_total();
        } else {
            tag.set_track_total(total);
        }
    }
    if let Some(number) = set.disc_number {
        if number == 0 {
            tag.remove_disk();
        } else {
            tag.set_disk(number);
        }
    }
    if let Some(total) = set.disc_total {
        if total == 0 {
            tag.remove_disk_total();
        } else {
            tag.set_disk_total(total);
        }
    }
    if let Some(value) = &set.lyrics {
        if value.is_empty() {
            tag.remove_key(ItemKey::UnsyncLyrics);
            tag.remove_key(ItemKey::Lyrics);
        } else {
            // ID3 has a dedicated USLT frame; other containers map this to
            // their lyrics field. Synced LRC text stays in the sidecar file.
            tag.insert_text(ItemKey::UnsyncLyrics, value.clone());
        }
    }
    if let Some(value) = &set.comment {
        if value.is_empty() {
            tag.remove_comment();
        } else {
            tag.set_comment(value.clone());
        }
    }
    if let Some(value) = &set.composer {
        if value.is_empty() {
            tag.remove_key(ItemKey::Composer);
        } else {
            tag.insert_text(ItemKey::Composer, value.clone());
        }
    }
}

/// Writes tags in place. Artwork, when supplied, replaces embedded pictures.
/// Returns the tag snapshot after writing so the caller can verify the result.
pub fn write_tags(path: &str, set: &TagSet, cover_path: Option<&str>) -> CoreResult<TagSnapshot> {
    let mut tagged = open(path)?;
    if tagged.primary_tag().is_none() && tagged.first_tag().is_none() {
        tagged.insert_tag(Tag::new(default_tag_type(tagged.file_type())));
    }
    let tag_type = tagged
        .primary_tag()
        .or_else(|| tagged.first_tag())
        .map(|t| t.tag_type())
        .unwrap_or_else(|| default_tag_type(tagged.file_type()));
    if tagged.primary_tag_mut().is_none() {
        // Make sure subsequent edits go to the tag we just inserted.
        if let Some(index) = tagged.tags().iter().position(|t| t.tag_type() == tag_type) {
            tagged.primary_tag_mut();
            let _ = index;
        }
    }
    let tag = if let Some(tag) = tagged.primary_tag_mut() {
        tag
    } else if let Some(tag) = tagged.first_tag_mut() {
        tag
    } else {
        return Err(CoreError::Tag("no writable tag".to_owned()));
    };
    apply(tag, set);

    if let Some(cover) = cover_path {
        let file = File::open(cover)?;
        let mut reader = BufReader::new(file);
        let picture = Picture::from_reader(&mut reader).map_err(tag_error)?;
        tag.remove_picture_type(picture.pic_type());
        tag.push_picture(picture);
    }

    tagged
        .save_to_path(path, WriteOptions::default())
        .map_err(tag_error)?;
    read_tags(path)
}

/// Reads the first embedded picture into `out_path` (for artwork preview/export).
pub fn extract_artwork(path: &str, out_path: &str) -> CoreResult<bool> {
    let tagged = open(path)?;
    let Some(picture) = primary(&tagged).and_then(|t| t.pictures().first()) else {
        return Ok(false);
    };
    std::fs::write(out_path, picture.data())?;
    Ok(true)
}

/// Removes every embedded picture.
pub fn remove_artwork(path: &str) -> CoreResult<TagSnapshot> {
    let mut tagged = open(path)?;
    let tag = if let Some(tag) = tagged.primary_tag_mut() {
        Some(tag)
    } else {
        tagged.first_tag_mut()
    };
    if let Some(tag) = tag {
        let types: Vec<_> = tag.pictures().iter().map(|p| p.pic_type()).collect();
        for t in types {
            tag.remove_picture_type(t);
        }
    }
    tagged
        .save_to_path(path, WriteOptions::default())
        .map_err(tag_error)?;
    read_tags(path)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn tiny_wav(path: &Path) {
        let spec = hound::WavSpec {
            channels: 1,
            sample_rate: 44_100,
            bits_per_sample: 16,
            sample_format: hound::SampleFormat::Int,
        };
        let mut writer = hound::WavWriter::create(path, spec).unwrap();
        for i in 0..44_100 {
            let sample =
                ((i as f32 * 440.0 * 2.0 * std::f32::consts::PI / 44_100.0).sin() * 8000.0) as i16;
            writer.write_sample(sample).unwrap();
        }
        writer.finalize().unwrap();
    }

    #[test]
    fn reads_and_writes_wav_tags() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("tone.wav");
        tiny_wav(&path);
        let path_str = path.to_str().unwrap();
        let before = read_tags(path_str).expect("read");
        assert_eq!(before.tags.title, None);
        let set = TagSet {
            title: Some("Companion Test".into()),
            artists: Some(vec!["A".into(), "B".into()]),
            album: Some("Fixtures".into()),
            lyrics: Some("first line\nsecond line".into()),
            ..Default::default()
        };
        let after = write_tags(path_str, &set, None).expect("write");
        assert_eq!(after.tags.title.as_deref(), Some("Companion Test"));
        assert_eq!(after.tags.album.as_deref(), Some("Fixtures"));
        assert_eq!(
            after.tags.lyrics.as_deref(),
            Some("first line\nsecond line")
        );
        let reread = read_tags(path_str).expect("reread");
        assert_eq!(reread.tags.title.as_deref(), Some("Companion Test"));
        let _ = std::io::stdout().flush();
    }
}
