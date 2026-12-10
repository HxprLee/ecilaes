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

//! The progressive downloader.
//!
//! A track arrives a megabyte at a time and is pushed into the buffer the
//! decoder reads from, so playback starts long before the download ends.
//!
//! Three things can go wrong and are handled here:
//!
//! - The link expires mid-download. A fresh link for the *same* codec
//!   takes over from the byte the last one stopped at.
//! - The server answers with a different file. The download is stopped
//!   rather than splicing two tracks together.
//! - The connection stops moving forward. After a few tries the download
//!   gives up instead of hanging forever.

use std::fs::File;
use std::io::{BufWriter, Write};
use std::sync::Arc;
use std::time::Duration;

use crate::innertube::{InnerTube, StreamInfo};
use crate::stream::StreamBuffer;

/// Songs arrive a megabyte at a time, because YouTube slows down long open
/// ended reads.
const DOWNLOAD_CHUNK: u64 = 1 << 20;

/// How many times a single chunk is tried before the link is refreshed.
const DOWNLOAD_TRIES: usize = 3;

/// How many times a link is swapped for a fresh one before giving up.
const MAX_REFRESHES: usize = 3;

/// How long a player request may take.
const STREAM_TIMEOUT: Duration = Duration::from_secs(25);

/// How long a single chunk request may take.
const CHUNK_TIMEOUT: Duration = Duration::from_secs(20);

/// What the size guard decided about a newly reported total.
#[derive(Debug, PartialEq)]
pub enum SizeVerdict {
    /// The first answer; the total is now known.
    First(u64),
    /// The total matches what was already known.
    Same,
    /// The server is now serving a different file.
    Changed,
}

/// Checks the total size the server reports against the one already known.
///
/// A fresh link can point at a different file; splicing two tracks together
/// would produce a broken file, so a changed total stops the download.
pub fn check_size(known: Option<u64>, incoming: Option<u64>) -> SizeVerdict {
    match (known, incoming) {
        (None, Some(t)) => SizeVerdict::First(t),
        (Some(known), Some(t)) if known != t => SizeVerdict::Changed,
        _ => SizeVerdict::Same,
    }
}

/// Downloads a track into `buffer`.
///
/// The download runs on its own task, so the caller gets the buffer back
/// right away and the decoder can start as soon as the first bytes are
/// there.
pub fn spawn_download(
    inner_tube: Arc<InnerTube>,
    video_id: String,
    info: StreamInfo,
    buffer: Arc<StreamBuffer>,
) {
    tokio::spawn(async move {
        download(inner_tube, video_id, info, buffer, None).await;
    });
}

/// Writes the downloaded bytes to the disk cache as they arrive.
///
/// The cache file is what the app reads on the next play, so the progressive
/// path is only a transport change: the bytes on disk end up the same.
pub struct CacheWriter {
    writer: BufWriter<File>,
    /// Where the file is moved to once it is complete.
    ///
    /// The bytes land in a `.part` file first, so a half-written file is
    /// never mistaken for a complete one.
    final_path: std::path::PathBuf,
    /// The boost YouTube applied to the encoded audio, in dB.
    ///
    /// It travels next to the cached file, because the engine has to undo
    /// that boost on every play — and a cached file arrives through the
    /// file path, where the player answer is long gone. Without the
    /// sidecar the same track would play 6 dB louder from the cache than
    /// it does while it is downloading.
    loudness_db: Option<f64>,
    /// The encoded bitrate, in kbps.
    ///
    /// It travels next to the cached file for the same reason as the
    /// loudness: a cache hit goes through the file path, where the player
    /// answer is gone and the tagless `.audio` file carries no bitrate of
    /// its own to read.
    bitrate_kbps: Option<u32>,
}

impl CacheWriter {
    /// Opens the cache file for writing.
    pub fn create(path: &std::path::Path) -> std::io::Result<Self> {
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let part_path = path.with_extension("part");
        Ok(Self {
            writer: BufWriter::new(File::create(&part_path)?),
            final_path: path.to_path_buf(),
            loudness_db: None,
            bitrate_kbps: None,
        })
    }

    /// Remembers the boost YouTube applied to the encoded audio.
    pub fn set_loudness_db(&mut self, loudness_db: Option<f64>) {
        self.loudness_db = loudness_db;
    }

    /// Remembers the encoded bitrate.
    pub fn set_bitrate_kbps(&mut self, bitrate_kbps: Option<u32>) {
        self.bitrate_kbps = bitrate_kbps;
    }

    fn write(&mut self, chunk: &[u8]) -> bool {
        self.writer.write_all(chunk).is_ok()
    }

    /// Moves the finished file into place.
    fn finish(&mut self) {
        let _ = self.writer.flush();
        let part_path = self.final_path.with_extension("part");
        let _ = std::fs::rename(&part_path, &self.final_path);
        self.write_loudness_sidecar();
        self.write_bitrate_sidecar();
    }

    /// Writes the loudness next to the cached file.
    ///
    /// The sidecar is a plain text file with one number in it. It is
    /// written next to the audio, so the engine can find it from the path
    /// alone and undo YouTube's boost on a cached track as well.
    ///
    /// A failure here is not fatal: the track still plays, it just plays
    /// at the level the encoded audio carries.
    fn write_loudness_sidecar(&self) {
        let Some(loudness_db) = self.loudness_db else {
            return;
        };
        let path = loudness_sidecar_path(&self.final_path);
        if let Err(e) = std::fs::write(&path, format!("{loudness_db}\n")) {
            eprintln!(
                "fouca: could not write the loudness sidecar {}: {e}",
                path.display()
            );
        }
    }

    /// Writes the bitrate next to the cached file.
    ///
    /// Same plain-text sidecar as the loudness, so a cache hit can report
    /// the bitrate the stream had when it was downloaded.
    fn write_bitrate_sidecar(&self) {
        let Some(bitrate_kbps) = self.bitrate_kbps else {
            return;
        };
        let path = bitrate_sidecar_path(&self.final_path);
        if let Err(e) = std::fs::write(&path, format!("{bitrate_kbps}\n")) {
            eprintln!(
                "fouca: could not write the bitrate sidecar {}: {e}",
                path.display()
            );
        }
    }

    /// Throws the half-written file away.
    fn abort(&mut self) {        let part_path = self.final_path.with_extension("part");
        let _ = std::fs::remove_file(part_path);
    }
}

/// The path of the loudness sidecar that belongs to a cached audio file.
///
/// The extension is added to the whole file name, so a cached
/// `abc123.audio` gets the sidecar `abc123.loudness`.
pub fn loudness_sidecar_path(audio_path: &std::path::Path) -> std::path::PathBuf {
    audio_path.with_extension("loudness")
}

/// Reads the loudness that was saved next to a cached audio file.
///
/// Returns `None` when there is no sidecar or it cannot be read, so a
/// missing sidecar means "no correction", not a failure.
pub fn read_loudness_sidecar(audio_path: &std::path::Path) -> Option<f64> {
    let path = loudness_sidecar_path(audio_path);
    let text = std::fs::read_to_string(path).ok()?;
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return None;
    }
    trimmed.parse::<f64>().ok().filter(|v| v.is_finite())
}

/// The path of the bitrate sidecar that belongs to a cached audio file.
pub fn bitrate_sidecar_path(audio_path: &std::path::Path) -> std::path::PathBuf {
    audio_path.with_extension("bitrate")
}

/// Reads the bitrate that was saved next to a cached audio file.
///
/// Returns `None` when there is no sidecar or it cannot be read, so a
/// missing sidecar means "unknown bitrate", not a failure.
pub fn read_bitrate_sidecar(audio_path: &std::path::Path) -> Option<u32> {
    let path = bitrate_sidecar_path(audio_path);
    let text = std::fs::read_to_string(path).ok()?;
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return None;
    }
    trimmed.parse::<u32>().ok().filter(|v| *v > 0)
}

/// The whole song, a chunk at a time, into the buffer the decoder reads
/// from.
pub async fn download(
    inner_tube: Arc<InnerTube>,
    video_id: String,
    mut info: StreamInfo,
    buffer: Arc<StreamBuffer>,
    mut cache: Option<CacheWriter>,
) {
    let mut at = 0u64;
    let mut total: Option<u64> = None;
    let mut refreshes = 0;
    let mut stalls = 0;

    // The boost YouTube applied travels with the file, so the engine can
    // undo it when the cached track is played back.
    if let Some(writer) = cache.as_mut() {
        writer.set_loudness_db(info.loudness_db);
        writer.set_bitrate_kbps(info.bitrate_kbps());
    }

    loop {
        let mut fetched = None;
        for attempt in 0..DOWNLOAD_TRIES {
            let mut request = inner_tube
                .stream_client()
                .get(&info.url)
                .header("Range", format!("bytes={}-{}", at, at + DOWNLOAD_CHUNK - 1))
                .timeout(CHUNK_TIMEOUT);
            for (k, v) in &info.headers {
                request = request.header(k, v);
            }
            match request.send().await {
                Ok(r) if r.status().is_success() => {
                    fetched = Some(r);
                    break;
                }
                _ => {
                    tokio::time::sleep(Duration::from_millis(300 * (attempt as u64 + 1))).await;
                }
            }
        }

        let Some(mut response) = fetched else {
            // The link probably ran out, so a fresh one for the same format
            // picks up where this stopped.
            if refreshes < MAX_REFRESHES {
                refreshes += 1;
                inner_tube.invalidate_stream(&video_id).await;
                let fresh = tokio::time::timeout(STREAM_TIMEOUT, inner_tube.stream(&video_id))
                    .await;
                if let Ok(Ok(fresh)) = fresh {
                    // Two different files must never be spliced together, so
                    // the format has to match.
                    if fresh.codec == info.codec {
                        info = fresh;
                        continue;
                    }
                }
            }
            buffer.fail("the download stopped before the track was complete");
            if let Some(writer) = cache.as_mut() {
                writer.abort();
            }
            return;
        };

        // The content range header says the whole size; a plain 200 means
        // the server sent everything at once.
        let from_range = response
            .headers()
            .get("content-range")
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.rsplit('/').next())
            .and_then(|t| t.parse::<u64>().ok());
        let size = from_range.or(if at == 0 {
            response.content_length()
        } else {
            None
        });

        match check_size(total, size) {
            SizeVerdict::First(t) => {
                total = Some(t);
                buffer.set_total(t);
            }
            // A fresh link to a different file would splice two songs
            // together, so it is better to stop.
            SizeVerdict::Changed => {
                buffer.fail("the server started sending a different file");
                if let Some(writer) = cache.as_mut() {
                    writer.abort();
                }
                return;
            }
            SizeVerdict::Same => {}
        }

        let before = at;
        let mut cut = false;
        // A server that ignored the range sent the song from its start, so
        // what is already here is skipped.
        let mut skip = if response.status().as_u16() == 200 {
            at as usize
        } else {
            0
        };

        loop {
            match response.chunk().await {
                Ok(Some(bytes)) => {
                    let fresh = &bytes[skip.min(bytes.len())..];
                    skip -= skip.min(bytes.len());
                    at += fresh.len() as u64;
                    buffer.push(fresh);
                    // The cache file is written as the bytes arrive, so the
                    // next play finds a complete file on disk.
                    if let Some(writer) = cache.as_mut() {
                        if !writer.write(fresh) {
                            // The disk is unhappy; the download still works,
                            // so the cache is dropped rather than the song.
                            cache = None;
                        }
                    }
                }
                Ok(None) => break,
                Err(_) => {
                    cut = true;
                    break;
                }
            }
        }

        if total.is_none_or(|t| at >= t) && !cut {
            buffer.finish(true);
            if let Some(writer) = cache.as_mut() {
                writer.finish();
            }
            return;
        }

        // A connection that keeps dropping without moving forward is given
        // up on.
        stalls = if at > before { 0 } else { stalls + 1 };
        if stalls > DOWNLOAD_TRIES {
            buffer.fail("the download stopped making progress");
            if let Some(writer) = cache.as_mut() {
                writer.abort();
            }
            return;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The size guard has to notice a server that swaps the file.
    ///
    /// This is the rule that keeps two different tracks from being spliced
    /// into one broken file.
    #[test]
    fn a_changed_total_stops_the_download() {
        assert_eq!(check_size(None, Some(1000)), SizeVerdict::First(1000));
        assert_eq!(check_size(Some(1000), Some(1000)), SizeVerdict::Same);
        assert_eq!(check_size(Some(1000), Some(2000)), SizeVerdict::Changed);
        // An answer without a size says nothing, so it changes nothing.
        assert_eq!(check_size(Some(1000), None), SizeVerdict::Same);
    }

    #[test]
    fn the_chunk_size_is_a_megabyte() {
        assert_eq!(DOWNLOAD_CHUNK, 1024 * 1024);
    }

    /// The loudness has to survive the trip to the disk and back.
    ///
    /// A cached track arrives through the file path, where the player
    /// answer is long gone. Without the sidecar the same track would play
    /// 6 dB louder from the cache than it does while it is downloading.
    #[test]
    fn the_loudness_survives_a_cache_round_trip() {
        let dir = std::env::temp_dir().join("fouca_loudness_sidecar_test");
        std::fs::create_dir_all(&dir).expect("the temp dir should be writable");
        let audio = dir.join("track.audio");
        std::fs::write(&audio, b"not really audio").expect("the file should write");

        let mut writer = CacheWriter::create(&audio).expect("the writer should open");
        writer.set_loudness_db(Some(6.69));
        writer.finish();

        assert_eq!(
            read_loudness_sidecar(&audio),
            Some(6.69),
            "the loudness must be readable next to the cached file"
        );

        // The sidecar sits next to the audio, not on top of it.
        assert!(audio.exists(), "the cached audio must survive");
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A file without a sidecar has no correction.
    ///
    /// A missing sidecar means "the engine does not know a boost", not a
    /// failure — the track still plays, at the level the audio carries.
    #[test]
    fn a_file_without_a_sidecar_has_no_loudness() {
        let dir = std::env::temp_dir().join("fouca_loudness_missing_test");
        std::fs::create_dir_all(&dir).expect("the temp dir should be writable");
        let audio = dir.join("track.audio");
        std::fs::write(&audio, b"not really audio").expect("the file should write");

        assert_eq!(read_loudness_sidecar(&audio), None);

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A sidecar that cannot be read must not break the playback.
    ///
    /// A half-written or corrupt file has to read as "no correction",
    /// because a broken sidecar must never cost the user their track.
    #[test]
    fn a_broken_sidecar_reads_as_no_loudness() {
        let dir = std::env::temp_dir().join("fouca_loudness_broken_test");
        std::fs::create_dir_all(&dir).expect("the temp dir should be writable");
        let audio = dir.join("track.audio");
        std::fs::write(&audio, b"not really audio").expect("the file should write");

        for content in ["", "   ", "not a number", "NaN", "inf"] {
            std::fs::write(loudness_sidecar_path(&audio), content).expect("the sidecar should write");
            assert_eq!(
                read_loudness_sidecar(&audio),
                None,
                "the sidecar {content:?} must read as no correction"
            );
        }

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The bitrate has to survive the trip to the disk and back.
    #[test]
    fn the_bitrate_survives_a_cache_round_trip() {
        let dir = std::env::temp_dir().join("fouca_bitrate_sidecar_test");
        std::fs::create_dir_all(&dir).expect("the temp dir should be writable");
        let audio = dir.join("track.audio");
        std::fs::write(&audio, b"not really audio").expect("the file should write");

        let mut writer = CacheWriter::create(&audio).expect("the writer should open");
        writer.set_bitrate_kbps(Some(131));
        writer.finish();

        assert_eq!(
            read_bitrate_sidecar(&audio),
            Some(131),
            "the bitrate must be readable next to the cached file"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A missing or broken bitrate sidecar reads as unknown.
    #[test]
    fn a_broken_bitrate_sidecar_reads_as_none() {
        let dir = std::env::temp_dir().join("fouca_bitrate_broken_test");
        std::fs::create_dir_all(&dir).expect("the temp dir should be writable");
        let audio = dir.join("track.audio");
        std::fs::write(&audio, b"not really audio").expect("the file should write");

        assert_eq!(read_bitrate_sidecar(&audio), None, "no sidecar");

        for content in ["", "   ", "not a number", "-5", "0"] {
            std::fs::write(bitrate_sidecar_path(&audio), content).expect("the sidecar should write");
            assert_eq!(
                read_bitrate_sidecar(&audio),
                None,
                "the sidecar {content:?} must read as unknown"
            );
        }

        let _ = std::fs::remove_dir_all(&dir);
    }
}
