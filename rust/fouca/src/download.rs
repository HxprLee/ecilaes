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
use crate::stream::{LoudnessMode, StreamBuffer};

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

/// How many times one fragment is tried before the whole track fails.
const SEGMENT_TRIES: usize = 3;

/// The prefix that marks a ReplayGain sidecar value.
///
/// A bare number is the legacy YouTube boost, so old cache files keep their
/// meaning. The prefix is what tells the two apart.
pub const REPLAY_GAIN_PREFIX: &str = "rg:";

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
    /// The loudness correction, in dB, and how to read it.
    ///
    /// It travels next to the cached file, because the engine has to apply
    /// it on every play — and a cached file arrives through the file path,
    /// where the player answer is long gone. Without the sidecar the same
    /// track would play at a different level from the cache.
    loudness: Option<(f64, LoudnessMode)>,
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
            loudness: None,
            bitrate_kbps: None,
        })
    }

    /// Remembers the loudness correction and how to read it.
    pub fn set_loudness(&mut self, loudness: Option<(f64, LoudnessMode)>) {
        self.loudness = loudness;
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
    /// The sidecar is a plain text file with one value in it: a bare number
    /// for the legacy YouTube boost, `rg:<number>` for a plain gain. It is
    /// written next to the audio, so the engine can find it from the path
    /// alone and apply the same correction on a cached track.
    ///
    /// A failure here is not fatal: the track still plays, it just plays
    /// at the level the encoded audio carries.
    fn write_loudness_sidecar(&self) {
        let Some((db, mode)) = self.loudness else {
            return;
        };
        let path = loudness_sidecar_path(&self.final_path);
        let text = match mode {
            LoudnessMode::UndoAppliedBoost => format!("{db}\n"),
            LoudnessMode::ApplyReplayGain => format!("{REPLAY_GAIN_PREFIX}{db}\n"),
        };
        if let Err(e) = std::fs::write(&path, text) {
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
/// Returns the value and how to read it. A bare number is the legacy
/// YouTube boost, so old cache files keep their meaning; `rg:<number>` is a
/// plain gain. `None` when there is no sidecar or it cannot be read, so a
/// missing sidecar means "no correction", not a failure.
pub fn read_loudness_sidecar(audio_path: &std::path::Path) -> Option<(f64, LoudnessMode)> {
    let path = loudness_sidecar_path(audio_path);
    let text = std::fs::read_to_string(path).ok()?;
    parse_loudness_sidecar(&text)
}

/// Parses a sidecar's text into a value and its mode.
fn parse_loudness_sidecar(text: &str) -> Option<(f64, LoudnessMode)> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return None;
    }
    let (number, mode) = match trimmed.strip_prefix(REPLAY_GAIN_PREFIX) {
        Some(rest) => (rest.trim(), LoudnessMode::ApplyReplayGain),
        None => (trimmed, LoudnessMode::UndoAppliedBoost),
    };
    number
        .parse::<f64>()
        .ok()
        .filter(|v| v.is_finite())
        .map(|v| (v, mode))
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

/// The whole resource's size out of a `Content-Range: bytes 0-1023/31415926`
/// header.
///
/// Only the total after the slash counts: the first number is how much this
/// one response carries, which for a ranged request is a single chunk and
/// not the song. `None` for a missing header, a `*` total, or a malformed one.
fn total_from_content_range(value: &str) -> Option<u64> {
    value.rsplit('/').next()?.trim().parse::<u64>().ok()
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

    // This path always expects a total: it arrives with the first response.
    // Flagging it here (not when the size lands) keeps the decoder's wait
    // identical to before for a stream that is opened before any byte has
    // arrived.
    buffer.expect_total();

    // The boost YouTube applied travels with the file, so the engine can
    // undo it when the cached track is played back.
    if let Some(writer) = cache.as_mut() {
        writer.set_loudness(info.loudness_db.map(|db| (db, LoudnessMode::UndoAppliedBoost)));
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

/// Fetches a list of media fragments, in order, into `buffer`.
///
/// This is the DASH path: a manifest names many small files instead of one,
/// so there is no single total to check and no link to refresh. Each fragment
/// is fetched in turn and its bytes are pushed into the buffer (and the cache)
/// as they arrive, so the decoder plays while the rest downloads.
///
/// `headers` are the manifest's request headers, and `proxy_prefix` is the
/// instance origin: when a segment host refuses the direct request, the same
/// URL is retried through the instance once.
///
/// A failure here is final. Refreshing the manifest is something only the
/// Dart side can do, so Rust reports the reason and lets the caller retry the
/// whole resolution.
pub async fn fetch_segments(
    urls: Vec<String>,
    headers: Vec<(String, String)>,
    buffer: Arc<StreamBuffer>,
    mut cache: Option<CacheWriter>,
    proxy_prefix: Option<String>,
) {
    let client = reqwest::Client::new();
    let mut written = 0u64;

    // The fragment path has no player answer of its own, so the cache
    // sidecars are inherited from the buffer the caller already filled.
    // Without this a cached fragment track would replay at the wrong
    // level (no sidecar -> no correction) while the live play corrected.
    if let Some(writer) = cache.as_mut() {
        writer.set_loudness(buffer.loudness());
        writer.set_bitrate_kbps(buffer.bitrate_kbps());
    }

    for (index, url) in urls.iter().enumerate() {
        let mut last_status = None;
        let mut fetched = false;

        for attempt in 0..SEGMENT_TRIES {
            // The first tries go direct; a refused host is retried through
            // the instance origin.
            let target = match (&proxy_prefix, attempt) {
                (Some(prefix), a) if a > 0 => format!("{prefix}{url}"),
                _ => url.clone(),
            };

            let mut request = client.get(&target).timeout(CHUNK_TIMEOUT);
            for (k, v) in &headers {
                request = request.header(k, v);
            }

            match request.send().await {
                Ok(mut response) if response.status().is_success() => {
                    let expected = response.content_length();
                    // A single URL is the whole track, so its range total is
                    // the song's size: record it up front and the average
                    // bitrate can be shown while it still downloads. A
                    // fragment list's total is not the song's, so it is not
                    // trusted there.
                    if urls.len() == 1 {
                        if let Some(total) = response
                            .headers()
                            .get("content-range")
                            .and_then(|v| v.to_str().ok())
                            .and_then(total_from_content_range)
                            .filter(|t| *t > 0)
                        {
                            buffer.set_total(total);
                        }
                    }
                    // Collect the whole segment before writing any of it: a
                    // retry after a mid-segment drop must not append the
                    // same bytes twice.
                    let mut body = Vec::with_capacity(expected.unwrap_or(0) as usize);
                    let mut failed = false;
                    loop {
                        match response.chunk().await {
                            Ok(Some(bytes)) => body.extend_from_slice(&bytes),
                            Ok(None) => break,
                            Err(_) => {
                                failed = true;
                                break;
                            }
                        }
                    }

                    // The fragment guard: the size the server promised has
                    // to arrive, and the segment has to carry something. A
                    // short read means the connection died mid-segment,
                    // which a retry can fix.
                    if !failed && expected.is_none_or(|e| e == body.len() as u64) && !body.is_empty()
                    {
                        written += body.len() as u64;
                        buffer.push(&body);
                        if let Some(writer) = cache.as_mut() {
                            if !writer.write(&body) {
                                // The disk is unhappy; the stream still
                                // works, so the cache is dropped rather
                                // than the track.
                                cache = None;
                            }
                        }
                        fetched = true;
                        break;
                    }
                    last_status = Some("the audio segment stopped arriving".to_string());
                }
                Ok(response) => {
                    last_status = Some(format!("HTTP {}", response.status()));
                }
                Err(e) => {
                    last_status = Some(e.to_string());
                }
            }

            tokio::time::sleep(Duration::from_millis(300 * (attempt as u64 + 1))).await;
        }

        if !fetched {
            let reason = last_status.unwrap_or_else(|| "unknown error".to_string());
            buffer.fail(format!(
                "segment {} of {} failed ({reason})",
                index + 1,
                urls.len()
            ));
            if let Some(writer) = cache.as_mut() {
                writer.abort();
            }
            return;
        }
    }

    buffer.finish(true);
    if let Some(writer) = cache.as_mut() {
        writer.finish();
    }
    crate::flog!(1, "segments: {} fragments, {} bytes", urls.len(), written);
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Only the total after the slash is the song's size.
    ///
    /// The first number is what one ranged response carried, so trusting it
    /// would report a 1 KB chunk as the whole track.
    #[test]
    fn content_range_yields_the_whole_size() {
        assert_eq!(total_from_content_range("bytes 0-1023/31415926"), Some(31415926));
        assert_eq!(total_from_content_range("bytes 0-41/500"), Some(500));
        // An unknown total is not a size.
        assert_eq!(total_from_content_range("bytes 0-1023/*"), None);
        assert_eq!(total_from_content_range(""), None);
        assert_eq!(total_from_content_range("garbage"), None);
    }

    /// The size guard has to notice a server that swaps the file.
    ///
    /// This is the rule that keeps two different tracks from being spliced
    /// into one broken file.
    #[test]
    fn a_changed_total_stops_the_download() {        assert_eq!(check_size(None, Some(1000)), SizeVerdict::First(1000));
        assert_eq!(check_size(Some(1000), Some(1000)), SizeVerdict::Same);
        assert_eq!(check_size(Some(1000), Some(2000)), SizeVerdict::Changed);
        // An answer without a size says nothing, so it changes nothing.
        assert_eq!(check_size(Some(1000), None), SizeVerdict::Same);
    }

    #[test]
    fn the_chunk_size_is_a_megabyte() {
        assert_eq!(DOWNLOAD_CHUNK, 1024 * 1024);
    }

    /// Serves a fixed set of bodies over HTTP, counting the requests.
    ///
    /// A real socket is the only way to exercise the segment fetcher: its
    /// whole job is HTTP behaviour (a short body, a 403, a retry).
    fn serve(bodies: Vec<Vec<u8>>) -> (String, Arc<std::sync::atomic::AtomicUsize>) {
        use std::io::{Read as _, Write as _};
        use std::sync::atomic::{AtomicUsize, Ordering};

        let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("a port");
        let addr = listener.local_addr().expect("an address");
        let hits = Arc::new(AtomicUsize::new(0));
        let counter = Arc::clone(&hits);

        std::thread::spawn(move || {
            for body in bodies {
                let Ok((mut socket, _)) = listener.accept() else { return };
                let mut request = [0u8; 2048];
                let _ = socket.read(&mut request);
                counter.fetch_add(1, Ordering::Relaxed);
                let head = format!(
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                let _ = socket.write_all(head.as_bytes());
                let _ = socket.write_all(&body);
            }
        });

        (format!("http://{addr}"), hits)
    }

    /// The fragments are fetched in order and concatenated.
    ///
    /// This is the DASH path's core contract: the bytes the decoder reads
    /// are exactly the manifest's segments, in order.
    #[test]
    fn the_segments_arrive_in_order() {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let (base, hits) = serve(vec![b"abc".to_vec(), b"def".to_vec()]);
        let buffer = StreamBuffer::new();
        let reader_buffer = Arc::clone(&buffer);

        runtime.block_on(fetch_segments(
            vec![format!("{base}/1"), format!("{base}/2")],
            Vec::new(),
            buffer,
            None,
            None,
        ));

        assert_eq!(hits.load(std::sync::atomic::Ordering::Relaxed), 2);
        assert!(!reader_buffer.failed(), "both segments should have arrived");
        let mut reader = crate::stream::StreamReader::new(reader_buffer);
        let mut all = Vec::new();
        std::io::Read::read_to_end(&mut reader, &mut all).unwrap();
        assert_eq!(all, b"abcdef");
    }

    /// A cached fragment track must keep the loudness and bitrate sidecars
    /// from the live stream, so the second play matches the first.
    #[test]
    fn cached_fragments_keep_the_loudness_and_bitrate() {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let (base, _) = serve(vec![b"abc".to_vec()]);
        let dir = std::env::temp_dir().join("fouca_fragment_sidecar_test");
        std::fs::create_dir_all(&dir).expect("the temp dir should be writable");
        let audio = dir.join("track.audio");
        let buffer = StreamBuffer::new();
        buffer.set_loudness(Some((9.29, LoudnessMode::UndoAppliedBoost)));
        buffer.set_bitrate_kbps(Some(131));

        let writer = CacheWriter::create(&audio).expect("the writer should open");
        runtime.block_on(fetch_segments(
            vec![format!("{base}/1")],
            Vec::new(),
            buffer,
            Some(writer),
            None,
        ));

        assert_eq!(
            read_loudness_sidecar(&audio),
            Some((9.29, LoudnessMode::UndoAppliedBoost))
        );
        assert_eq!(read_bitrate_sidecar(&audio), Some(131));
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A segment that never arrives fails the whole track, with its index.
    ///
    /// The reason has to name which segment broke, because the manifest can
    /// be hundreds of them.
    #[test]
    fn a_failed_segment_names_itself() {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        // Nothing listens on this port, so every attempt is refused.
        let buffer = StreamBuffer::new();
        let reader_buffer = Arc::clone(&buffer);

        runtime.block_on(fetch_segments(
            vec!["http://127.0.0.1:1/1".to_string(), "http://127.0.0.1:1/2".to_string()],
            Vec::new(),
            buffer,
            None,
            None,
        ));

        let reason = reader_buffer.error().expect("the failure has a reason");
        assert!(reason.contains("segment 1 of 2"), "got {reason}");
    }

    /// The loudness has to survive the trip to the disk and back.
    ///
    /// A cached track arrives through the file path, where the player
    /// answer is long gone. Without the sidecar the same track would play
    /// at a different level from the cache than it does while it is
    /// downloading.
    #[test]
    fn the_loudness_survives_a_cache_round_trip() {
        let dir = std::env::temp_dir().join("fouca_loudness_sidecar_test");
        std::fs::create_dir_all(&dir).expect("the temp dir should be writable");
        let audio = dir.join("track.audio");
        std::fs::write(&audio, b"not really audio").expect("the file should write");

        // Both modes round-trip: the legacy bare number and the rg: form.
        for (value, mode, expected_text) in [
            (6.69, LoudnessMode::UndoAppliedBoost, "6.69\n".to_string()),
            (-3.5, LoudnessMode::ApplyReplayGain, "rg:-3.5\n".to_string()),
        ] {
            let mut writer = CacheWriter::create(&audio).expect("the writer should open");
            writer.set_loudness(Some((value, mode)));
            writer.finish();

            assert_eq!(
                read_loudness_sidecar(&audio),
                Some((value, mode)),
                "the loudness and its mode must be readable next to the cached file"
            );
            assert_eq!(
                std::fs::read_to_string(loudness_sidecar_path(&audio)).unwrap(),
                expected_text,
                "the sidecar text is the compatibility contract"
            );

            // The sidecar sits next to the audio, not on top of it.
            assert!(audio.exists(), "the cached audio must survive");
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A legacy sidecar keeps its YouTube meaning.
    ///
    /// Old cache files hold a bare number, which meant "undo this boost".
    /// Re-reading them as a plain gain would flip the sign of every cached
    /// track.
    #[test]
    fn a_legacy_sidecar_reads_as_youtube_boost() {
        assert_eq!(
            parse_loudness_sidecar("6.69\n"),
            Some((6.69, LoudnessMode::UndoAppliedBoost))
        );
        assert_eq!(
            parse_loudness_sidecar("rg:6.69\n"),
            Some((6.69, LoudnessMode::ApplyReplayGain))
        );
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
