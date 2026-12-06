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

//! The FFI surface consumed by Dart.
//!
//! Everything here is a thin, `Send`-able wrapper over [`crate::core`]. The
//! Dart side owns the event stream; Rust pushes state changes through an
//! `mpsc` channel that the Dart facade drains on a timer.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use crate::core::{AudioEvent, EngineState, FoucaEngine};
use crate::dsp::DspParams;
use crate::metadata::{self, TagInfo};

/// The state of the engine, mirrored into Dart as an enum.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum EngineStatus {
    Idle,
    Loading,
    Ready,
    Playing,
    Paused,
    Completed,
    Error,
}

impl From<EngineState> for EngineStatus {
    fn from(state: EngineState) -> Self {
        match state {
            EngineState::Idle => EngineStatus::Idle,
            EngineState::Loading => EngineStatus::Loading,
            EngineState::Ready => EngineStatus::Ready,
            EngineState::Playing => EngineStatus::Playing,
            EngineState::Paused => EngineStatus::Paused,
            EngineState::Completed => EngineStatus::Completed,
            EngineState::Error => EngineStatus::Error,
        }
    }
}

/// An event delivered to Dart.
#[derive(Debug, Clone)]
pub enum FoucaEvent {
    /// The engine state changed.
    StatusChanged(EngineStatus),
    /// The playhead moved, in milliseconds.
    Position(u64),
    /// The loaded item's duration, in milliseconds.
    Duration(u64),
    /// The current item reached its end.
    Ended,
    /// An error occurred.
    Error(String),
    /// Metadata for the loaded item was resolved.
    Metadata(Box<TagInfo>),
}

/// The DSP parameters pushed from Dart.
#[derive(Debug, Clone, Copy)]
pub struct DspSettings {
    pub volume: f32,
    pub gain_db: f32,
    pub eq_enabled: bool,
    pub eq_gains_db: [f32; 10],
    pub eq_preamp_db: f32,
    pub reverb_enabled: bool,
    pub reverb_mix: f32,
    pub reverb_room_size: f32,
    pub reverb_damping: f32,
    pub speed: f32,
    pub pitch_cents: f32,
    pub sync_pitch: bool,
}

impl From<DspSettings> for DspParams {
    fn from(s: DspSettings) -> Self {
        DspParams {
            volume: s.volume,
            gain_db: s.gain_db,
            eq_enabled: s.eq_enabled,
            eq_gains_db: s.eq_gains_db,
            eq_preamp_db: s.eq_preamp_db,
            reverb_enabled: s.reverb_enabled,
            reverb_mix: s.reverb_mix,
            reverb_room_size: s.reverb_room_size,
            reverb_damping: s.reverb_damping,
            speed: s.speed,
            pitch_cents: s.pitch_cents,
            sync_pitch: s.sync_pitch,
        }
    }
}

/// The Dart-facing engine handle.
///
/// Holds the core engine plus the queue of pending events.
pub struct FoucaBridge {
    engine: Mutex<FoucaEngine>,
    events: Arc<Mutex<Vec<FoucaEvent>>>,
    disposed: Arc<AtomicBool>,
}

impl FoucaBridge {
    /// Creates the bridge and starts the core engine.
    pub fn new() -> Result<Self, String> {
        let engine = FoucaEngine::new().map_err(|e| e.to_string())?;
        let events: Arc<Mutex<Vec<FoucaEvent>>> = Arc::new(Mutex::new(Vec::new()));

        // The core engine calls this hook from its worker thread; the hook
        // only appends to the queue, so it stays cheap and lock-light.
        let sink = Arc::clone(&events);
        engine.set_event_hook(Box::new(move |event| {
            let converted = match event {
                AudioEvent::State(state) => FoucaEvent::StatusChanged(state.into()),
                AudioEvent::Position(ms) => FoucaEvent::Position(ms),
                AudioEvent::Duration(ms) => FoucaEvent::Duration(ms),
                AudioEvent::Ended => FoucaEvent::Ended,
                AudioEvent::Error(msg) => FoucaEvent::Error(msg),
                AudioEvent::Metadata(info) => FoucaEvent::Metadata(info),
            };
            if let Ok(mut queue) = sink.lock() {
                queue.push(converted);
            }
        }));

        Ok(Self {
            engine: Mutex::new(engine),
            events,
            disposed: Arc::new(AtomicBool::new(false)),
        })
    }

    /// Loads a file and starts decoding it.
    pub fn load_file(&self, path: String) {
        if let Ok(engine) = self.engine.lock() {
            engine.load(&path);
        }
    }

    /// Queues the track that plays after the current one.
    ///
    /// The engine crossfades into it, so the file has to be readable when
    /// the current track runs out.
    pub fn queue_next(&self, path: String) {
        if let Ok(engine) = self.engine.lock() {
            engine.queue_next(&path);
        }
    }

    /// Sets the crossfade length, in seconds.
    ///
    /// Zero means gapless: the next track starts at the exact frame the
    /// current one ended on.
    pub fn set_crossfade(&self, seconds: f32) {
        if let Ok(engine) = self.engine.lock() {
            engine.set_crossfade(seconds);
        }
    }

    /// Opens a progressive stream and returns its handle.
    ///
    /// The download runs on its own task; the engine reads from the buffer
    /// as the bytes arrive, so playback starts long before the download
    /// ends.
    ///
    /// `cache_path` is where the finished file is written, so the disk cache
    /// keeps working. Pass an empty string to skip the cache.
    pub fn open_stream(&self, video_id: String, prefer_high_quality: bool) -> u64 {
        open_progressive_stream(video_id, prefer_high_quality, String::new())
    }

    /// Plays a progressive stream by its handle.
    pub fn load_stream(&self, handle: u64) {
        if let Ok(engine) = self.engine.lock() {
            engine.load_stream(handle);
        }
    }

    /// Starts or resumes playback.
    pub fn play(&self) {
        if let Ok(engine) = self.engine.lock() {
            engine.play();
        }
    }

    /// Pauses playback.
    pub fn pause(&self) {
        if let Ok(engine) = self.engine.lock() {
            engine.pause();
        }
    }

    /// Stops playback and unloads the item.
    pub fn stop(&self) {
        if let Ok(engine) = self.engine.lock() {
            engine.stop();
        }
    }

    /// Seeks to `position_ms`.
    pub fn seek(&self, position_ms: u64) {
        if let Ok(engine) = self.engine.lock() {
            engine.seek(position_ms);
        }
    }

    /// Pushes the DSP parameters.
    pub fn set_dsp(&self, settings: DspSettings) {
        if let Ok(engine) = self.engine.lock() {
            engine.set_dsp(settings.into());
        }
    }

    /// Sets the master volume.
    pub fn set_volume(&self, volume: f32) {
        if let Ok(engine) = self.engine.lock() {
            engine.set_volume(volume);
        }
    }

    /// Sets the playback speed.
    pub fn set_speed(&self, speed: f32) {
        if let Ok(engine) = self.engine.lock() {
            engine.set_speed(speed);
        }
    }

    /// Sets the independent pitch offset in cents.
    pub fn set_pitch(&self, pitch_cents: f32) {
        if let Ok(engine) = self.engine.lock() {
            engine.set_pitch(pitch_cents);
        }
    }

    /// Sets the speed, the pitch offset and the sync flag together.
    ///
    /// The three values have to arrive as one set: the engine decides how
    /// the speed and the pitch interact, so it needs both at once.
    pub fn set_playback_params(&self, speed: f32, pitch_cents: f32, sync_pitch: bool) {
        if let Ok(engine) = self.engine.lock() {
            engine.set_playback_params(speed, pitch_cents, sync_pitch);
        }
    }

    /// The current engine status.
    pub fn status(&self) -> EngineStatus {
        self.engine
            .lock()
            .map(|e| e.state().into())
            .unwrap_or(EngineStatus::Idle)
    }

    /// The current playhead position in milliseconds.
    pub fn position_ms(&self) -> u64 {
        self.engine.lock().map(|e| e.position_ms()).unwrap_or(0)
    }

    /// The loaded item's duration in milliseconds.
    pub fn duration_ms(&self) -> u64 {
        self.engine.lock().map(|e| e.duration_ms()).unwrap_or(0)
    }

    /// Drains the pending events.
    pub fn drain_events(&self) -> Vec<FoucaEvent> {
        self.events.lock().map(|mut q| q.drain(..).collect()).unwrap_or_default()
    }

    /// Shuts the engine down.
    pub fn dispose(&self) {
        if self.disposed.swap(true, Ordering::SeqCst) {
            return;
        }
        if let Ok(mut engine) = self.engine.lock() {
            engine.shutdown();
        }
    }
}

impl Drop for FoucaBridge {
    fn drop(&mut self) {
        self.dispose();
    }
}

/// The runtime the network tasks run on.
///
/// The engine's own thread never touches the network, so the runtime is
/// global rather than part of the engine.
fn network_runtime() -> &'static tokio::runtime::Runtime {
    static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .expect("the network runtime could not be started")
    })
}

/// Opens a progressive YouTube stream and returns its handle.
///
/// The download runs on its own task and the bytes land in a buffer the
/// decoder reads from, so playback starts as soon as the first chunks are
/// there instead of after the whole track was fetched.
///
/// `cache_path` is where the finished file is written, so the disk cache
/// keeps working. Pass an empty string to skip the cache.
pub fn open_progressive_stream(
    video_id: String,
    prefer_high_quality: bool,
    cache_path: String,
) -> u64 {
    let buffer = crate::stream::StreamBuffer::new();
    let handle = crate::stream::register(Arc::clone(&buffer));

    let inner_tube = Arc::new(crate::innertube::InnerTube::new());
    let id = video_id.clone();
    let high = prefer_high_quality;
    let buf = Arc::clone(&buffer);

    let cache = if cache_path.is_empty() {
        None
    } else {
        crate::download::CacheWriter::create(std::path::Path::new(&cache_path)).ok()
    };

    network_runtime().spawn(async move {
        crate::download::resolve_and_download(inner_tube, id, high, buf, cache).await;
    });

    handle
}

/// Reads tags from `path`. Returns `None` when the file has no tags.
pub fn read_tags(path: String) -> Option<TagInfo> {
    metadata::read_tags(&path).ok().flatten()
}

/// Reads the embedded cover art from `path`.
pub fn read_cover(path: String) -> Option<Vec<u8>> {
    metadata::read_cover(&path).ok().flatten()
}

/// Returns the container type of `path`.
pub fn detect_file_type(path: String) -> Option<String> {
    metadata::file_type(&path).ok()
}
