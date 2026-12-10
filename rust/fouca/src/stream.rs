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

#[derive(Default)]
struct Bytes {
    data: Vec<u8>,
    /// The whole file's size, once the first answer says it.
    total: Option<u64>,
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
    /// The track's loudness in dB, once the player answered.
    ///
    /// The engine uses it to undo the boost YouTube applied, so the track
    /// arrives at the same level as the local library.
    loudness_db: Mutex<Option<f64>>,
    /// The encoded bitrate in kbps, once the player answered.
    ///
    /// A stream has no tags to read it from, so it travels here instead.
    bitrate_kbps: Mutex<Option<u32>>,
}

impl StreamBuffer {
    pub fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    /// Announces the track's loudness.
    pub fn set_loudness_db(&self, loudness_db: Option<f64>) {
        if let Ok(mut v) = self.loudness_db.lock() {
            *v = loudness_db;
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

    /// The track's loudness in dB, if it is known.
    pub fn loudness_db(&self) -> Option<f64> {
        self.loudness_db.lock().ok().and_then(|v| *v)
    }

    /// Announces the total size, so the decoder knows the track's length.
    pub fn set_total(&self, total: u64) {
        if let Ok(mut b) = self.bytes.lock() {
            b.total = Some(total);
            b.data.reserve(total as usize);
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

    /// The total size, waiting for the download to report it.
    fn total(&self) -> Option<u64> {
        let mut b = self.buffer.bytes.lock().ok()?;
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_wait_for_bytes_still_on_their_way() {
        let buffer = StreamBuffer::new();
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
}
