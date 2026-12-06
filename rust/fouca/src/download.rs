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
    prefer_high_quality: bool,
    info: StreamInfo,
    buffer: Arc<StreamBuffer>,
) {
    tokio::spawn(async move {
        download(inner_tube, video_id, prefer_high_quality, info, buffer, None).await;
    });
}

/// Resolves the track's link and then downloads it.
///
/// The resolution happens on the task too, so the caller does not have to
/// wait for YouTube to answer before it gets a handle.
pub async fn resolve_and_download(
    inner_tube: Arc<InnerTube>,
    video_id: String,
    prefer_high_quality: bool,
    buffer: Arc<StreamBuffer>,
    cache: Option<CacheWriter>,
) {
    match inner_tube.stream(&video_id, prefer_high_quality).await {
        Ok(info) => {
            if let Some(total) = info.content_length {
                buffer.set_total(total);
            }
            // The player says how loud the track is, so the engine can even
            // the volume out.
            buffer.set_loudness_db(info.loudness_db);
            download(inner_tube, video_id, prefer_high_quality, info, buffer, cache).await;
        }
        Err(_) => buffer.finish(false),
    }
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
        })
    }

    fn write(&mut self, chunk: &[u8]) -> bool {
        self.writer.write_all(chunk).is_ok()
    }

    /// Moves the finished file into place.
    fn finish(&mut self) {
        let _ = self.writer.flush();
        let part_path = self.final_path.with_extension("part");
        let _ = std::fs::rename(&part_path, &self.final_path);
    }

    /// Throws the half-written file away.
    fn abort(&mut self) {
        let part_path = self.final_path.with_extension("part");
        let _ = std::fs::remove_file(part_path);
    }
}

/// The whole song, a chunk at a time, into the buffer the decoder reads
/// from.
pub async fn download(
    inner_tube: Arc<InnerTube>,
    video_id: String,
    prefer_high_quality: bool,
    mut info: StreamInfo,
    buffer: Arc<StreamBuffer>,
    mut cache: Option<CacheWriter>,
) {
    let mut at = 0u64;
    let mut total: Option<u64> = None;
    let mut refreshes = 0;
    let mut stalls = 0;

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
                let fresh = tokio::time::timeout(
                    STREAM_TIMEOUT,
                    inner_tube.stream(&video_id, prefer_high_quality),
                )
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
            buffer.finish(false);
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
                buffer.finish(false);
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
            buffer.finish(false);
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
}
