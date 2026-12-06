// Ecilaes - Cross-platform music player
// Copyright (C) 2024  hxprlee
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

//! Tag reading via `lofty`.
//!
//! This replaces the `audio_metadata_reader` Dart package for the read
//! path. Writes stay on the Dart side in v1.

use crate::Result;
use lofty::file::{AudioFile, FileType, TaggedFileExt};
use lofty::probe::Probe;
use lofty::tag::{Accessor, ItemKey};

/// Tags extracted from an audio file.
#[derive(Debug, Clone, Default)]
pub struct TagInfo {
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub album_artist: Option<String>,
    pub genre: Option<String>,
    pub year: Option<u32>,
    pub track_number: Option<u32>,
    pub track_total: Option<u32>,
    pub disc_number: Option<u32>,
    pub duration_ms: Option<u64>,
    pub bitrate_kbps: Option<u32>,
    pub sample_rate: Option<u32>,
    pub channels: Option<u16>,
    pub has_cover: bool,
    /// ReplayGain track gain in dB.
    pub replay_gain_track_db: Option<f32>,
    /// ReplayGain album gain in dB.
    pub replay_gain_album_db: Option<f32>,
}

/// Reads tags and basic stream properties from `path`.
///
/// Returns `Ok(None)` when the file has no readable tag container at all
/// (for example an unknown or truncated file) so the caller can fall back
/// to filename parsing.
pub fn read_tags(path: &str) -> Result<Option<TagInfo>> {
    let tagged = Probe::open(path)?.read()?;

    let properties = tagged.properties();
    let mut info = TagInfo {
        duration_ms: Some(properties.duration().as_millis() as u64),
        bitrate_kbps: properties.audio_bitrate(),
        sample_rate: properties.sample_rate(),
        channels: properties.channels().map(|c| c as u16),
        ..Default::default()
    };

    // Prefer the primary tag, fall back to the first available one.
    let tag = match tagged.primary_tag().or_else(|| tagged.tags().first()) {
        Some(t) => t,
        None => return Ok(None),
    };

    info.title = clean(tag.title());
    info.artist = clean(tag.artist());
    info.album = clean(tag.album());
    info.album_artist = tag
        .get_string(&ItemKey::AlbumArtist)
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    info.genre = clean(tag.genre());
    info.year = tag.year();
    info.track_number = tag.track();
    info.track_total = tag.track_total();
    info.disc_number = tag.disk();
    info.has_cover = !tag.pictures().is_empty();

    if let Some(value) = tag.get_string(&ItemKey::ReplayGainTrackGain) {
        info.replay_gain_track_db = parse_replay_gain(value);
    }
    if let Some(value) = tag.get_string(&ItemKey::ReplayGainAlbumGain) {
        info.replay_gain_album_db = parse_replay_gain(value);
    }

    Ok(Some(info))
}

/// Trims a tag value and drops it when it is empty.
fn clean(value: Option<impl AsRef<str>>) -> Option<String> {
    value
        .map(|s| s.as_ref().trim().to_string())
        .filter(|s| !s.is_empty())
}

/// Parses the dB value out of a `REPLAYGAIN_TRACK_GAIN=-7.15 dB` style string.
fn parse_replay_gain(value: &str) -> Option<f32> {
    // Values come back either bare ("-7.15 dB") or with the key prefix
    // ("REPLAYGAIN_TRACK_GAIN=-7.15 dB"), so drop everything up to `=`.
    let value = value.split('=').next_back().unwrap_or(value);
    value
        .split_whitespace()
        .find_map(|part| part.parse::<f32>().ok())
        .filter(|v| v.is_finite())
}

/// Returns the container type of `path` (e.g. "MPEG", "FLAC", "MP4").
pub fn file_type(path: &str) -> Result<String> {
    let tagged = Probe::open(path)?.read()?;
    Ok(format!("{:?}", tagged.file_type()))
}

/// Returns the raw embedded cover art bytes, if any.
pub fn read_cover(path: &str) -> Result<Option<Vec<u8>>> {
    let tagged = Probe::open(path)?.read()?;

    let tag = match tagged.primary_tag().or_else(|| tagged.tags().first()) {
        Some(t) => t,
        None => return Ok(None),
    };

    Ok(tag
        .pictures()
        .first()
        .map(|pic| pic.data().to_vec()))
}

/// Lists the extensions this module can handle.
pub fn supported_extensions() -> Vec<&'static str> {
    vec![
        "mp3", "flac", "m4a", "mp4", "ogg", "oga", "opus", "wav", "wma", "aiff", "aif", "ape", "wv",
    ]
}

/// Returns whether `path` looks like a file this module can read.
pub fn is_supported(path: &str) -> bool {
    let ext = path.rsplit('.').next().unwrap_or("").to_ascii_lowercase();
    supported_extensions().contains(&ext.as_str())
}

/// Convenience wrapper around [`file_type`].
pub fn detect_file_type(path: &str) -> Result<FileType> {
    Ok(Probe::open(path)?.read()?.file_type())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_replay_gain_values() {
        assert_eq!(
            parse_replay_gain("REPLAYGAIN_TRACK_GAIN=-7.15 dB"),
            Some(-7.15)
        );
        assert_eq!(parse_replay_gain("-3.25 dB"), Some(-3.25));
        assert_eq!(parse_replay_gain("no number here"), None);
    }

    #[test]
    fn missing_file_is_an_error() {
        assert!(read_tags("/nonexistent/path/file.mp3").is_err());
    }

    #[test]
    fn recognizes_supported_extensions() {
        assert!(is_supported("/music/song.FLAC"));
        assert!(is_supported("/music/song.mp3"));
        assert!(!is_supported("/music/song.txt"));
    }
}
