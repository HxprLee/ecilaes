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

//! A song downloaded into memory a chunk at a time and read by the decoder
//! as it arrives.
//!
//! The decoder paces itself to the network: when it runs out of bytes it
//! waits on a condition variable until the download pushes more, so playback
//! starts as soon as enough of the file is there instead of after the whole
//! track was fetched.

use std::collections::HashMap;
use std::io::{self, Read, Seek, SeekFrom};
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::time::Duration;

/// The largest up-front reservation `set_total` will make.
///
/// A hi-res track can be hundreds of megabytes; reserving all of it at once
/// is a big resident spike for a buffer that grows on its own anyway.
const MAX_RESERVE: usize = 64 << 20;

/// How to read a loudness number.
///
/// Two providers report loudness with opposite meanings, so the number alone
/// is not enough: the mode travels with it.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum LoudnessMode {
    /// The number is a boost the provider already applied to the encoded
    /// audio (YouTube's `loudnessDb`), so the engine has to undo it.
    UndoAppliedBoost,
    /// The number is a plain gain to apply (Tidal's ReplayGain).
    ApplyReplayGain,
}

#[derive(Default)]
struct Bytes {
    data: Vec<u8>,
    /// The whole file's size, once the first answer says it.
    total: Option<u64>,
    /// Whether a total is expected at all.
    ///
    /// A single-URL download learns its size from the first response, so the
    /// decoder may wait for it. A fragment list has no single total, so
    /// waiting there would hang forever.
    total_expected: bool,
    done: bool,
    failed: bool,
    /// Why the download failed.
    ///
    /// A generic "the download failed" tells the user nothing, so the
    /// reason travels with the buffer and ends up in the decoder's read
    /// error.
    error: Option<String>,
}

/// A growing buffer of audio bytes.
#[derive(Default)]
pub struct StreamBuffer {
    bytes: Mutex<Bytes>,
    arrived: Condvar,
    /// The track's loudness, once the player answered.
    ///
    /// The engine uses it to correct the level, so the track arrives at the
    /// same level as the local library. The mode travels with the number
    /// because a boost already applied and a plain gain are opposite.
    loudness: Mutex<Option<(f64, LoudnessMode)>>,
    /// The encoded bitrate in kbps, once the player answered.
    ///
    /// A stream has no tags to read it from, so it travels here instead.
    bitrate_kbps: Mutex<Option<u32>>,
}

impl StreamBuffer {
    pub fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    /// Announces the track's loudness and how to read it.
    pub fn set_loudness(&self, loudness: Option<(f64, LoudnessMode)>) {
        if let Ok(mut v) = self.loudness.lock() {
            *v = loudness;
        }
    }

    /// Announces the encoded bitrate, in kbps.
    pub fn set_bitrate_kbps(&self, bitrate_kbps: Option<u32>) {
        if let Ok(mut v) = self.bitrate_kbps.lock() {
            *v = bitrate_kbps;
        }
    }

    /// The encoded bitrate in kbps, if it is known.
    pub fn bitrate_kbps(&self) -> Option<u32> {
        self.bitrate_kbps.lock().ok().and_then(|v| *v)
    }

    /// The track's loudness and how to read it, if it is known.
    pub fn loudness(&self) -> Option<(f64, LoudnessMode)> {
        self.loudness.lock().ok().and_then(|v| *v)
    }

    /// Announces that a total size will arrive, so the decoder may wait
    /// for it.
    ///
    /// Only the single-URL downloader calls this: it learns the size from
    /// the first response. A fragment list has no total, and waiting for
    /// one would hang.
    pub fn expect_total(&self) {
        if let Ok(mut b) = self.bytes.lock() {
            b.total_expected = true;
        }
    }

    /// Announces the total size, so the decoder knows the track's length.
    ///
    /// The up-front reservation is capped: the buffer still grows to hold the
    /// whole track, but it does not claim hundreds of megabytes for a file
    /// that may never finish downloading.
    ///
    /// `ponytail:` the cap bounds only the initial reservation, not the
    /// buffer itself, which keeps the whole track resident. Upgrade path: a
    /// ring buffer if memory ever matters.
    pub fn set_total(&self, total: u64) {
        if let Ok(mut b) = self.bytes.lock() {
            b.total = Some(total);
            b.data.reserve((total as usize).min(MAX_RESERVE));
        }
        self.arrived.notify_all();
    }

    /// Adds a chunk of audio.
    pub fn push(&self, chunk: &[u8]) {
        if let Ok(mut b) = self.bytes.lock() {
            b.data.extend_from_slice(chunk);
        }
        self.arrived.notify_all();
    }

    /// Marks the download as finished, successfully or not.
    pub fn finish(&self, ok: bool) {
        if let Ok(mut b) = self.bytes.lock() {
            b.done = true;
            b.failed = !ok;
        }
        self.arrived.notify_all();
    }

    /// Marks the download as failed, with the reason.
    ///
    /// The reason is what the user sees, so it has to survive all the way
    /// to the decoder's read error.
    pub fn fail(&self, reason: impl Into<String>) {
        if let Ok(mut b) = self.bytes.lock() {
            b.done = true;
            b.failed = true;
            b.error = Some(reason.into());
        }
        self.arrived.notify_all();
    }

    /// Why the download failed, if it did.
    pub fn error(&self) -> Option<String> {
        self.bytes.lock().ok().and_then(|b| b.error.clone())
    }

    pub fn failed(&self) -> bool {
        self.bytes.lock().map(|b| b.failed).unwrap_or(true)
    }

    /// Whether enough of the song is here to start it without waiting on the
    /// network.
    pub fn has_enough(&self, bytes: usize) -> bool {
        self.bytes
            .lock()
            .map(|b| (b.done && !b.failed) || b.data.len() >= bytes)
            .unwrap_or(false)
    }

    /// How far the download got, so a dropped connection can pick up from
    /// there.
    pub fn len(&self) -> u64 {
        self.bytes.lock().map(|b| b.data.len() as u64).unwrap_or(0)
    }

    /// The whole track's size in bytes, once it is known.
    ///
    /// A single-URL stream learns it from the first response; a fragment
    /// list only knows it when the last fragment has arrived. Nothing is
    /// guessed from a partial download, because a bitrate derived from
    /// half a song would just be wrong.
    pub fn total_bytes(&self) -> Option<u64> {
        self.bytes.lock().ok().and_then(|b| {
            b.total
                .or_else(|| (b.done && !b.failed).then(|| b.data.len() as u64))
        })
    }
}

/// The decoder's view of the buffer; reads wait for bytes that haven't
/// arrived yet.
pub struct StreamReader {
    buffer: Arc<StreamBuffer>,
    pos: u64,
}

impl StreamReader {
    pub fn new(buffer: Arc<StreamBuffer>) -> Self {
        Self { buffer, pos: 0 }
    }

    /// The total size, if it is known (or if the download has finished).
    ///
    /// A single-URL stream is expected to have one, so the decoder waits for
    /// it exactly as before. A fragment stream has none, so this answers
    /// immediately instead of blocking until the download ends.
    fn total(&self) -> Option<u64> {
        let mut b = self.buffer.bytes.lock().ok()?;
        if !b.total_expected {
            return b.total.or(if b.done { Some(b.data.len() as u64) } else { None });
        }
        while b.total.is_none() && !b.done {
            b = self
                .buffer
                .arrived
                .wait_timeout(b, Duration::from_millis(200))
                .ok()?
                .0;
        }
        b.total.or(Some(b.data.len() as u64))
    }
}

impl Read for StreamReader {
    fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
        let mut b = self
            .buffer
            .bytes
            .lock()
            .map_err(|_| io::Error::other("the download stopped"))?;
        loop {
            let have = b.data.len() as u64;
            if self.pos < have {
                let start = self.pos as usize;
                let n = out.len().min(b.data.len() - start);
                out[..n].copy_from_slice(&b.data[start..start + n]);
                self.pos += n as u64;
                return Ok(n);
            }
            if b.failed {
                // The reason travels with the buffer, so the user is told
                // *why* the track could not be played.
                let reason = b
                    .error
                    .clone()
                    .unwrap_or_else(|| "the download failed".to_string());
                return Err(io::Error::other(reason));
            }
            if b.done {
                return Ok(0);
            }
            b = self
                .buffer
                .arrived
                .wait_timeout(b, Duration::from_millis(200))
                .map_err(|_| io::Error::other("the download stopped"))?
                .0;
        }
    }
}

impl Seek for StreamReader {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        let target = match to {
            SeekFrom::Start(p) => p as i64,
            SeekFrom::Current(d) => self.pos as i64 + d,
            SeekFrom::End(d) => {
                self.total()
                    .ok_or_else(|| io::Error::other("the song's size isn't known"))?
                    as i64
                    + d
            }
        };
        if target < 0 {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "seek before the start"));
        }
        self.pos = target as u64;
        Ok(self.pos)
    }
}

impl symphonia::core::io::MediaSource for StreamReader {
    fn is_seekable(&self) -> bool {
        true
    }

    fn byte_len(&self) -> Option<u64> {
        self.total()
    }
}

/// The registry of live streams.
///
/// `Arc` is not safe to carry across the FFI boundary, so a stream is
/// handed to the engine as a `u64` handle and looked up here. The handle
/// is taken out of the registry when the decoder opens it, so the buffer
/// lives exactly as long as the session needs it.
pub fn registry() -> &'static Mutex<HashMap<u64, Arc<StreamBuffer>>> {
    static REGISTRY: OnceLock<Mutex<HashMap<u64, Arc<StreamBuffer>>>> = OnceLock::new();
    REGISTRY.get_or_init(|| Mutex::new(HashMap::new()))
}

/// Registers a stream and returns its handle.
pub fn register(buffer: Arc<StreamBuffer>) -> u64 {
    use std::sync::atomic::{AtomicU64, Ordering};
    static NEXT: AtomicU64 = AtomicU64::new(1);
    let id = NEXT.fetch_add(1, Ordering::Relaxed);
    if let Ok(mut map) = registry().lock() {
        map.insert(id, buffer);
    }
    id
}

/// Looks a stream up without taking it out of the registry.
pub fn get(id: u64) -> Option<Arc<StreamBuffer>> {
    registry().lock().ok()?.get(&id).cloned()
}

/// Forgets a stream's handle.
///
/// Called when the engine session that owned the handle is torn down, so the
/// buffer can be freed. A missing entry is a no-op, because a session may end
/// after the handle was already taken or never registered.
pub fn unregister(id: u64) {
    if let Ok(mut map) = registry().lock() {
        map.remove(&id);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_wait_for_bytes_still_on_their_way() {
        let buffer = StreamBuffer::new();
        buffer.expect_total();
        buffer.set_total(6);
        buffer.push(b"abc");
        let feeder = buffer.clone();
        let t = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(50));
            feeder.push(b"def");
            feeder.finish(true);
        });
        let mut reader = StreamReader::new(buffer);
        let mut all = Vec::new();
        reader.read_to_end(&mut all).unwrap();
        t.join().unwrap();
        assert_eq!(all, b"abcdef");
        assert_eq!(reader.seek(SeekFrom::End(-2)).unwrap(), 4);
    }

    #[test]
    fn a_failed_download_reports_the_failure() {
        let buffer = StreamBuffer::new();
        buffer.finish(false);
        let mut reader = StreamReader::new(buffer);
        let mut out = [0u8; 8];
        assert!(reader.read(&mut out).is_err());
    }

    /// The reason a download failed has to reach the reader.
    ///
    /// A generic "the download failed" tells the user nothing, so the
    /// reason travels with the buffer.
    #[test]
    fn the_failure_reason_reaches_the_reader() {
        let buffer = StreamBuffer::new();
        buffer.fail("YouTube said this track is not available");
        let mut reader = StreamReader::new(buffer);
        let mut out = [0u8; 8];
        let error = reader.read(&mut out).expect_err("the read has to fail");
        assert_eq!(
            error.to_string(),
            "YouTube said this track is not available"
        );
    }

    /// A single-URL stream still waits for its total.
    ///
    /// The size arrives after the first response, so `byte_len` must block
    /// for it instead of answering "unknown" and changing the seek behaviour
    /// of the YouTube path.
    #[test]
    fn a_single_url_stream_waits_for_its_total() {
        let buffer = StreamBuffer::new();
        buffer.expect_total();
        buffer.push(b"abc");
        let feeder = buffer.clone();
        let t = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(50));
            feeder.set_total(6);
        });
        let reader = StreamReader::new(buffer);
        assert_eq!(symphonia::core::io::MediaSource::byte_len(&reader), Some(6));
        t.join().unwrap();
    }

    /// A fragment stream has no total, so it must not block.
    ///
    /// Waiting here would hang the decoder until the whole track arrived,
    /// which is exactly what progressive playback is meant to avoid.
    #[test]
    fn a_url_list_stream_answers_without_a_total() {
        let buffer = StreamBuffer::new();
        buffer.push(b"abc");
        let reader = StreamReader::new(buffer);
        assert_eq!(symphonia::core::io::MediaSource::byte_len(&reader), None);
    }

    /// A finished fragment stream reports what it actually has.
    #[test]
    fn a_finished_url_list_stream_reports_its_length() {
        let buffer = StreamBuffer::new();
        buffer.push(b"abc");
        buffer.finish(true);
        let reader = StreamReader::new(buffer);
        assert_eq!(symphonia::core::io::MediaSource::byte_len(&reader), Some(3));
    }

    /// The whole track's size is reported once it is known, and never
    /// guessed from a partial download.
    ///
    /// A bitrate derived from half a song's bytes would be wrong, so a
    /// still-downloading fragment stream answers `None`.
    #[test]
    fn total_bytes_waits_until_the_size_is_known() {
        let buffer = StreamBuffer::new();
        buffer.push(b"abc");
        assert_eq!(buffer.total_bytes(), None);
        buffer.finish(true);
        assert_eq!(buffer.total_bytes(), Some(3));
    }

    /// A stated total is reported before the download ends.
    #[test]
    fn total_bytes_uses_the_stated_total() {
        let buffer = StreamBuffer::new();
        buffer.set_total(1000);
        buffer.push(b"abc");
        assert_eq!(buffer.total_bytes(), Some(1000));
    }

    /// A failed download reports no size: its byte count is a fragment.
    #[test]
    fn a_failed_stream_reports_no_total() {
        let buffer = StreamBuffer::new();
        buffer.push(b"abc");
        buffer.fail("the link expired");
        assert_eq!(buffer.total_bytes(), None);
    }

    /// A handle is gone from the registry once its session ends.
    ///
    /// Otherwise every streamed track's buffer lives until the process
    /// exits, and a long session grows without bound.
    #[test]
    fn unregister_removes_the_handle() {
        let id = register(StreamBuffer::new());
        assert!(get(id).is_some());
        unregister(id);
        assert!(get(id).is_none());
        // Idempotent: a second teardown is a no-op.
        unregister(id);
        assert!(get(id).is_none());
    }

    /// The reservation is capped, but the size is still recorded.
    ///
    /// Reserving a whole hi-res track up front is a big resident spike for a
    /// buffer that grows anyway.
    #[test]
    fn set_total_caps_the_reservation() {
        let buffer = StreamBuffer::new();
        buffer.set_total(1 << 30);
        let b = buffer.bytes.lock().unwrap();
        assert_eq!(b.total, Some(1 << 30));
        assert!(b.data.capacity() <= MAX_RESERVE);
    }
}
