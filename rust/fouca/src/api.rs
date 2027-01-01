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

/// Re-exported so the FFI surface names it: a loudness number is meaningless
/// without the mode that says how to read it.
pub use crate::stream::LoudnessMode;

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
    pub dsee_enabled: bool,
    /// Whether per-track loudness normalization is on.
    pub normalization_enabled: bool,
    /// The loudness normalization aims for, in LUFS.
    pub target_lufs: f32,
}

impl From<DspParams> for DspSettings {
    fn from(p: DspParams) -> Self {
        DspSettings {
            volume: p.volume,
            gain_db: p.gain_db,
            eq_enabled: p.eq_enabled,
            eq_gains_db: p.eq_gains_db,
            eq_preamp_db: p.eq_preamp_db,
            reverb_enabled: p.reverb_enabled,
            reverb_mix: p.reverb_mix,
            reverb_room_size: p.reverb_room_size,
            reverb_damping: p.reverb_damping,
            speed: p.speed,
            pitch_cents: p.pitch_cents,
            sync_pitch: p.sync_pitch,
            dsee_enabled: p.dsee_enabled,
            normalization_enabled: p.normalization_enabled,
            target_lufs: p.target_lufs,
        }
    }
}

impl Default for DspSettings {
    fn default() -> Self {
        DspParams::default().into()
    }
}

/// A snapshot of how the engine is playing.
///
/// Every number the UI shows about a track comes from here: what the
/// decoder found, what the resampler turned it into, and what the device
/// was opened with. It is read-only from Dart; the engine fills it in as it
/// goes.
#[derive(Debug, Clone, Default)]
pub struct EngineStats {
    /// The container the decoder read ("MP4", "FLAC", ...).
    pub container: Option<String>,
    /// The codec the decoder used ("AAC", "MP3", ...).
    pub codec: Option<String>,
    /// Whether the codec is lossless.
    pub lossless: bool,
    /// The rate the decoder produces, before resampling.
    pub source_sample_rate: u32,
    /// The channel count the decoder produces.
    pub source_channels: u16,
    /// The encoded bitrate, when it is known.
    pub bitrate_kbps: Option<u32>,
    /// The track's size in bytes, when it is known.
    pub file_size_bytes: Option<u64>,
    /// The rate the resampler targets, which is the device's.
    pub output_sample_rate: u32,
    /// The channel count the device was opened with.
    pub output_channels: u16,
    /// The name of the output device.
    pub device_name: Option<String>,
    /// The sample format the device was opened with ("F32", "I16", "U16").
    pub sample_format: Option<String>,
    /// How much audio the engine queues ahead of the device, in ms.
    pub ring_ms: u32,
    /// The gain correction applied to this track, in dB.
    pub track_gain_db: f32,
    /// The DSP parameters currently in effect.
    pub dsp: DspSettings,
}

impl From<crate::core::Stats> for EngineStats {
    fn from(s: crate::core::Stats) -> Self {
        Self {
            container: s.container,
            codec: s.codec,
            lossless: s.lossless,
            source_sample_rate: s.source_sample_rate,
            source_channels: s.source_channels,
            bitrate_kbps: s.bitrate_kbps,
            file_size_bytes: s.file_size_bytes,
            output_sample_rate: s.output_sample_rate,
            output_channels: s.output_channels,
            device_name: s.device_name,
            sample_format: s.sample_format,
            ring_ms: s.ring_ms,
            track_gain_db: s.track_gain_db,
            dsp: s.dsp.into(),
        }
    }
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
            dsee_enabled: s.dsee_enabled,
            normalization_enabled: s.normalization_enabled,
            target_lufs: s.target_lufs,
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
    pub fn load_file(&self, path: String, known_lufs: Option<f32>) {
        if let Ok(engine) = self.engine.lock() {
            engine.load_with_loudness(&path, known_lufs);
        }
    }

    /// Queues the track that plays after the current one.
    ///
    /// The engine crossfades into it, so the file has to be readable when
    /// the current track runs out.
    pub fn queue_next(&self, path: String, known_lufs: Option<f32>) {
        if let Ok(engine) = self.engine.lock() {
            engine.queue_next_with_loudness(&path, known_lufs);
        }
    }

    /// Upgrades a loaded or queued file's loudness after a full-track scan.
    pub fn set_track_loudness(&self, path: String, lufs: f32) {
        if let Ok(engine) = self.engine.lock() {
            engine.set_track_loudness(&path, lufs);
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
    /// The resolution is awaited, so a track YouTube refuses comes back as
    /// an error instead of a handle that never plays anything. The
    /// download itself runs on its own task; the engine reads from the
    /// buffer as the bytes arrive, so playback starts long before the
    /// download ends.
    ///
    /// `cache_path` is where the finished file is written, so the disk cache
    /// keeps working. Pass an empty string to skip the cache.
    pub async fn open_stream(
        &self,
        video_id: String,
        cache_path: String,
    ) -> anyhow::Result<u64> {
        open_progressive_stream(video_id, cache_path).await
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
    ///
    /// `pitch_cents` composes with the speed's own pitch shift when
    /// `sync_pitch` is on (send `0` for a plain turntable-style speed
    /// change), and is the absolute target pitch when it is off. See
    /// `DspParams::pitch_cents`.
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

    /// The engine's current configuration.
    ///
    /// Everything the UI can show about how a track is playing: the decoder,
    /// the resampler, the output device and the DSP.
    pub fn stats(&self) -> EngineStats {
        self.engine
            .lock()
            .map(|e| e.stats().into())
            .unwrap_or_default()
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
///
/// The worker count is not a tuning knob: a download loop spends most of its
/// life awaiting a chunk, and a prefetch starts several at once next to the
/// playing stream. With two workers every download shares one thread, a
/// chunk that waits in that queue can outlive the per-chunk timeout in
/// `download.rs`, and the transfer gives up as if the link had died.
fn network_runtime() -> &'static tokio::runtime::Runtime {
    static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(8)
            .enable_all()
            .build()
            .expect("the network runtime could not be started")
    })
}

/// Opens a progressive YouTube stream and returns its handle.
///
/// The resolution is *awaited*, so a track YouTube refuses comes back as an
/// error instead of a handle that never plays anything. The download itself
/// runs on its own task, so playback still starts long before the track is
/// fully fetched.
///
/// `cache_path` is where the finished file is written, so the disk cache
/// keeps working. Pass an empty string to skip the cache.
pub async fn open_progressive_stream(
    video_id: String,
    cache_path: String,
) -> anyhow::Result<u64> {
    let buffer = crate::stream::StreamBuffer::new();

    // The resolution happens before the handle is handed out, so a refused
    // track never reaches the engine as a handle that cannot play.
    let plan = crate::innertube_stream::extract(&crate::innertube::shared(), &video_id)
        .await
        .map_err(|reason| anyhow::anyhow!(reason))?;
    let loudness = plan.loudness();
    let bitrate_kbps = plan.bitrate_kbps();
    let (info, urls, headers) = match plan {
        crate::innertube_stream::YtStreamPlan::Direct(info) => (Some(info), Vec::new(), Vec::new()),
        crate::innertube_stream::YtStreamPlan::Fragments { urls, headers, .. } => {
            let headers: Vec<(String, String)> = headers.into_iter().collect();
            (None, urls, headers)
        }
    };
    if let Some(ref info) = info {
        if let Some(total) = info.content_length {
            buffer.expect_total();
            buffer.set_total(total);
        }
    }
    // The player says how loud the track is, so the engine can undo the
    // boost YouTube applied. The bitrate travels with it, because a
    // stream has no tags to read it from later.
    buffer.set_loudness(loudness);
    buffer.set_bitrate_kbps(bitrate_kbps);

    let cache = if cache_path.is_empty() {
        None
    } else {
        match crate::download::CacheWriter::create(std::path::Path::new(&cache_path)) {
            Ok(writer) => Some(writer),
            // The cache is an optimization; playback works without it.
            Err(e) => {
                eprintln!("fouca: could not open the cache file {cache_path}: {e}");
                None
            }
        }
    };

    let handle = crate::stream::register(Arc::clone(&buffer));
    let inner_tube = crate::innertube::shared();
    let id = video_id.clone();
    if let Some(info) = info {
        network_runtime().spawn(async move {
            crate::download::download(inner_tube, id, info, buffer, cache).await;
        });
    } else {
        network_runtime().spawn(async move {
            crate::download::fetch_segments(urls, headers, buffer, cache, None, loudness).await;
        });
    }

    Ok(handle)
}

/// Downloads a YouTube track straight to a file.
///
/// The file lands at `output_path` through the cache writer, so a
/// half-written file is never mistaken for a complete one: the bytes go to
/// a `.part` file first and are renamed when the download finishes.
///
/// The resolution is awaited, so a refused track comes back as an error
/// with YouTube's own reason.
pub async fn download_to_file(
    video_id: String,
    output_path: String,
) -> anyhow::Result<()> {
    // ponytail: file downloads run on network_runtime with a sink buffer
    // (no RAM copy) and are registered so cancel_all_downloads can stop them.
    let output_path2 = output_path.clone();
    let buffer: Arc<crate::stream::StreamBuffer> = network_runtime()
        .spawn(async move {
            let output_path = output_path2;
            let plan = crate::innertube_stream::extract(&crate::innertube::shared(), &video_id)
                .await
                .map_err(|reason| anyhow::anyhow!(reason))?;
            let path = std::path::Path::new(&output_path);
            let cache = crate::download::CacheWriter::create(path)
                .map_err(|e| anyhow::anyhow!("could not open {output_path}: {e}"))?;
            let buffer = crate::stream::StreamBuffer::new_sink();
            let _reg = DownloadRegistration(crate::stream::register_download(Arc::clone(&buffer)));
            let loudness = plan.loudness();
            buffer.set_loudness(loudness);
            buffer.set_bitrate_kbps(plan.bitrate_kbps());
            match plan {
                crate::innertube_stream::YtStreamPlan::Direct(info) => {
                    if let Some(total) = info.content_length {
                        buffer.expect_total();
                        buffer.set_total(total);
                    }
                    let inner_tube = crate::innertube::shared();
                    crate::download::download(
                        inner_tube,
                        video_id,
                        info,
                        Arc::clone(&buffer),
                        Some(cache),
                    )
                    .await;
                }
                crate::innertube_stream::YtStreamPlan::Fragments { urls, headers, .. } => {
                    crate::download::fetch_segments(
                        urls,
                        headers.into_iter().collect(),
                        Arc::clone(&buffer),
                        Some(cache),
                        None,
                        loudness,
                    )
                    .await;
                }
            }
            Ok::<_, anyhow::Error>(Arc::clone(&buffer))
        })
        .await
        .map_err(|e| anyhow::anyhow!("download task panicked: {e}"))??;
    if buffer.cancelled() {
        return Err(anyhow::anyhow!("the download was cancelled"));
    }
    if std::path::Path::new(&output_path).exists() {
        Ok(())
    } else {
        let reason = buffer.error().unwrap_or_else(|| "the download did not finish".to_string());
        Err(anyhow::anyhow!("{reason}, so {output_path} was not written"))
    }
}

/// Opens a progressive stream from a list of media fragments.
///
/// This is the DASH path: the manifest named many URLs instead of one, so
/// there is no InnerTube resolution and no single total. The fragments are
/// fetched in order into a buffer the decoder reads as they arrive.
///
/// `loudness` is the correction to carry (with its mode), and `proxy_prefix`
/// is the instance origin a refused segment is retried through.
pub async fn open_progressive_urls(
    urls: Vec<String>,
    headers: Vec<(String, String)>,
    cache_path: String,
    loudness: Option<(f64, crate::stream::LoudnessMode)>,
    proxy_prefix: Option<String>,
) -> anyhow::Result<u64> {
    if urls.is_empty() {
        return Err(anyhow::anyhow!("the manifest named no audio segments"));
    }

    let buffer = crate::stream::StreamBuffer::new();
    buffer.set_loudness(loudness);
    // A single-URL download states its size on the first response; flag it
    // before spawning so the decoder cannot race the downloader's first byte.
    if urls.len() == 1 {
        buffer.expect_total();
    }

    let handle = crate::stream::register(Arc::clone(&buffer));

    let cache = if cache_path.is_empty() {
        None
    } else {
        match crate::download::CacheWriter::create(std::path::Path::new(&cache_path)) {
            Ok(writer) => Some(writer),
            // The cache is an optimization; playback works without it.
            Err(e) => {
                eprintln!("fouca: could not open the cache file {cache_path}: {e}");
                None
            }
        }
    };

    network_runtime().spawn(async move {
        crate::download::fetch_segments(urls, headers, buffer, cache, proxy_prefix, loudness).await;
    });

    Ok(handle)
}

/// Downloads a list of media fragments straight to a file.
///
/// The file lands at `output_path` through the cache writer, so a
/// half-written file is never mistaken for a complete one.
pub async fn download_urls_to_file(
    urls: Vec<String>,
    headers: Vec<(String, String)>,
    output_path: String,
    loudness: Option<(f64, crate::stream::LoudnessMode)>,
    proxy_prefix: Option<String>,
) -> anyhow::Result<()> {
    if urls.is_empty() {
        return Err(anyhow::anyhow!("the manifest named no audio segments"));
    }

    let output_path2 = output_path.clone();
    let buffer: Arc<crate::stream::StreamBuffer> = network_runtime()
        .spawn(async move {
            let output_path = output_path2;
            let path = std::path::Path::new(&output_path);
            let cache = crate::download::CacheWriter::create(path)
                .map_err(|e| anyhow::anyhow!("could not open {output_path}: {e}"))?;
            let buffer = crate::stream::StreamBuffer::new_sink();
            let _reg = DownloadRegistration(crate::stream::register_download(Arc::clone(&buffer)));
            buffer.set_loudness(loudness);
            crate::download::fetch_segments(urls, headers, Arc::clone(&buffer), Some(cache), proxy_prefix, loudness).await;
            Ok::<_, anyhow::Error>(Arc::clone(&buffer))
        })
        .await
        .map_err(|e| anyhow::anyhow!("download task panicked: {e}"))??;
    if buffer.cancelled() {
        return Err(anyhow::anyhow!("the download was cancelled"));
    }
    if std::path::Path::new(&output_path).exists() {
        Ok(())
    } else {
        let reason = buffer.error().unwrap_or_else(|| "the download did not finish".to_string());
        Err(anyhow::anyhow!("{reason}, so {output_path} was not written"))
    }
}


struct DownloadRegistration(u64);
impl Drop for DownloadRegistration {
    fn drop(&mut self) {
        crate::stream::unregister_download(self.0);
    }
}

/// Cancels a progressive stream and removes its handle from the registry.
pub fn cancel_stream(handle: u64) {
    crate::stream::unregister(handle);
}

/// Cancels all in-flight background file downloads.
pub fn cancel_all_downloads() {
    crate::stream::cancel_all_downloads();
}

/// Measures a file's full-track integrated LUFS without running the DSP.
pub fn measure_file_lufs(path: String) -> anyhow::Result<Option<f32>> {
    crate::core::measure_file_lufs(&path)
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

use crate::innertube::{self, shared};
use crate::innertube_auth::YtAuthConfig;
use crate::innertube_catalog::SearchFilter;
use serde_json::Value;

fn encode<T: serde::Serialize>(value: T) -> Result<String, String> {
    serde_json::to_string(&value).map_err(|e| e.to_string())
}

fn decode_filter(filter: Option<String>) -> Result<Option<SearchFilter>, String> {
    match filter.as_deref() {
        None | Some("") => Ok(None),
        Some(name) => SearchFilter::from_str(name)
            .map(Some)
            .ok_or_else(|| format!("unknown search filter: {name}")),
    }
}

/// Catalog operations mirroring `ytmusicapi_dart`'s mixins.
pub struct YtCatalogBridge {}

impl YtCatalogBridge {
    /// Returns the process-wide InnerTube client, initialising it if needed.
    pub fn new() -> Self {
        let _ = shared();
        Self {}
    }

    /// Switches the shared client's auth mode (visitor, browser cookie,
    /// OAuth bearer, OAuth client with refresh, or MAC).
    ///
    /// `auth_json` is the same string `YTMusic.create(auth: ...)` accepts;
    /// `cookie` is the shorter Ecilaes form for browser cookie auth.
    pub async fn set_auth(
        &self,
        auth_json: Option<String>,
        cookie: Option<String>,
        oauth_client_id: Option<String>,
        oauth_client_secret: Option<String>,
    ) -> Result<(), String> {
        let config = YtAuthConfig {
            auth_json,
            cookie,
            oauth_client_id,
            oauth_client_secret,
        };
        innertube::set_shared_auth(&config).await
    }

    /// Posts directly to an InnerTube endpoint, returning the raw JSON.
    /// Used for catalog calls not yet wrapped by a typed method.
    pub async fn yt_request(
        &self,
        endpoint: String,
        body: String,
        additional_params: String,
    ) -> Result<String, String> {
        let parsed: Value = serde_json::from_str(&body)
            .map_err(|e| format!("invalid request body JSON: {e}"))?;
        let response = shared()
            .post_catalog(&endpoint, parsed, &additional_params)
            .await?;
        encode(response)
    }

    /// Searches YouTube Music. `filter` is one of `ytmusicapi_dart`'s
    /// `SearchFilterType` values; `scope` is `"library"`, `"uploads"`, or null.
    pub async fn search(
        &self,
        query: String,
        filter: Option<String>,
        scope: Option<String>,
        limit: i32,
        ignore_spelling: bool,
    ) -> Result<String, String> {
        let items = shared()
            .search(
                &query,
                decode_filter(filter)?,
                scope.as_deref(),
                limit.max(0) as usize,
                ignore_spelling,
            )
            .await?;
        encode(items)
    }

    /// Searches YouTube Music, returning only the first page and its
    /// continuation token so the UI can paint without waiting for extra
    /// continuation round trips.
    pub async fn search_page(
        &self,
        query: String,
        filter: Option<String>,
        scope: Option<String>,
    ) -> Result<String, String> {
        encode(
            shared()
                .search_page(&query, decode_filter(filter)?, scope.as_deref())
                .await?,
        )
    }

    /// Fetches one continuation page of a search using the token returned by
    /// `search_page` or a previous `search_continuation`.
    pub async fn search_continuation(
        &self,
        token: String,
        filter: Option<String>,
    ) -> Result<String, String> {
        encode(
            shared()
                .search_continuation(&token, decode_filter(filter)?)
                .await?,
        )
    }

    pub async fn suggestions(&self, query: String) -> Result<String, String> {
        encode(shared().get_search_suggestions(&query).await?)
    }

    pub async fn remove_suggestions(&self, feedback_tokens: Vec<String>) -> Result<bool, String> {
        shared().remove_search_suggestions(&feedback_tokens).await
    }

    pub async fn home(&self, limit: i32) -> Result<String, String> {
        encode(shared().get_home(limit.max(0) as usize).await?)
    }

    pub async fn explore(&self) -> Result<String, String> {
        encode(shared().get_explore().await?)
    }

    pub async fn moods(&self) -> Result<String, String> {
        encode(shared().get_mood_categories().await?)
    }

    pub async fn mood_playlists(&self, params: String) -> Result<String, String> {
        encode(shared().get_mood_playlists(&params).await?)
    }

    pub async fn charts(&self, country: String) -> Result<String, String> {
        encode(shared().get_charts(&country).await?)
    }

    pub async fn album(&self, browse_id: String, limit: Option<i32>) -> Result<String, String> {
        let page = shared().get_album(&browse_id).await?;
        // The Rust parser already caps by its own default; trim tracks here
        // when the caller asks for fewer.
        let value = match limit {
            Some(limit) if limit >= 0 => trim_array_field(page, "tracks", limit as usize),
            _ => page,
        };
        encode(value)
    }

    pub async fn album_browse_id(&self, audio_playlist_id: String) -> Result<Option<String>, String> {
        shared().get_album_browse_id(&audio_playlist_id).await
    }

    pub async fn artist(&self, channel_id: String) -> Result<String, String> {
        encode(shared().get_artist(&channel_id).await?)
    }

    pub async fn artist_albums(
        &self,
        channel_id: String,
        params: String,
        limit: i32,
        order: Option<String>,
    ) -> Result<String, String> {
        encode(
            shared()
                .get_artist_albums(
                    &channel_id,
                    &params,
                    Some(limit.max(0) as usize),
                    order.as_deref(),
                )
                .await?,
        )
    }

    pub async fn playlist(
        &self,
        playlist_id: String,
        limit: Option<i32>,
        related: bool,
        suggestions_limit: i32,
    ) -> Result<String, String> {
        encode(
            shared()
                .get_playlist(
                    &playlist_id,
                    limit.map(|l| l.max(0) as usize),
                    related,
                    suggestions_limit.max(0) as usize,
                )
                .await?,
        )
    }

    pub async fn liked_songs(&self, limit: i32) -> Result<String, String> {
        encode(shared().get_liked_songs(limit.max(0) as usize).await?)
    }

    pub async fn saved_episodes(&self, limit: i32) -> Result<String, String> {
        encode(shared().get_saved_episodes(limit.max(0) as usize).await?)
    }

    pub async fn song(&self, video_id: String, signature_timestamp: Option<i64>) -> Result<String, String> {
        encode(shared().get_song(&video_id, signature_timestamp).await?)
    }

    pub async fn song_credits(&self, browse_id: String) -> Result<String, String> {
        encode(shared().get_song_credits(&browse_id).await?)
    }

    pub async fn song_related(&self, browse_id: String) -> Result<String, String> {
        encode(shared().get_song_related(&browse_id).await?)
    }

    pub async fn lyrics(&self, browse_id: String, timestamps: bool) -> Result<Option<String>, String> {
        shared()
            .get_lyrics(&browse_id, timestamps)
            .await?
            .map(encode)
            .transpose()
    }

    pub async fn radio(
        &self,
        video_id: String,
        playlist_id: Option<String>,
        limit: i32,
        radio: bool,
        shuffle: bool,
    ) -> Result<String, String> {
        encode(
            shared()
                .get_watch_playlist(
                    Some(&video_id),
                    playlist_id.as_deref(),
                    limit.max(0) as usize,
                    radio,
                    shuffle,
                )
                .await?,
        )
    }

    pub async fn watch_playlist(
        &self,
        video_id: Option<String>,
        playlist_id: Option<String>,
        limit: i32,
        radio: bool,
        shuffle: bool,
    ) -> Result<String, String> {
        encode(
            shared()
                .get_watch_playlist(
                    video_id.as_deref(),
                    playlist_id.as_deref(),
                    limit.max(0) as usize,
                    radio,
                    shuffle,
                )
                .await?,
        )
    }

    pub async fn create_playlist(
        &self,
        title: String,
        description: String,
        privacy: String,
        video_ids: Vec<String>,
        source_playlist: Option<String>,
    ) -> Result<String, String> {
        encode(
            shared()
                .create_playlist(
                    &title,
                    &description,
                    &privacy,
                    Some(&video_ids),
                    source_playlist.as_deref(),
                )
                .await?,
        )
    }

    pub async fn edit_playlist(&self, body: String) -> Result<String, String> {
        let parsed: Value = serde_json::from_str(&body)
            .map_err(|e| format!("invalid request body JSON: {e}"))?;
        encode(shared().edit_playlist(parsed).await?)
    }

    pub async fn delete_playlist(&self, playlist_id: String) -> Result<String, String> {
        encode(shared().delete_playlist(&playlist_id).await?)
    }

    pub async fn join_collaborative_playlist(
        &self,
        playlist_id: String,
        token: String,
    ) -> Result<String, String> {
        encode(
            shared()
                .join_collaborative_playlist(&playlist_id, &token)
                .await?,
        )
    }

    pub async fn add_playlist_items(
        &self,
        playlist_id: String,
        video_ids: Vec<String>,
        source_playlist: Option<String>,
        duplicates: bool,
    ) -> Result<String, String> {
        encode(
            shared()
                .add_playlist_items(
                    &playlist_id,
                    Some(&video_ids),
                    source_playlist.as_deref(),
                    duplicates,
                )
                .await?,
        )
    }

    pub async fn remove_playlist_items(&self, playlist_id: String, videos: String) -> Result<String, String> {
        let parsed: Vec<Value> = serde_json::from_str(&videos)
            .map_err(|e| format!("invalid videos JSON: {e}"))?;
        encode(shared().remove_playlist_items(&playlist_id, &parsed).await?)
    }

    pub async fn taste_profile(&self) -> Result<String, String> {
        encode(shared().get_taste_profile().await?)
    }

    pub async fn set_taste_profile(&self, artists: Vec<String>) -> Result<(), String> {
        shared().set_taste_profile(&artists).await
    }

    pub async fn account_name(&self) -> Result<Option<String>, String> {
        shared().get_account_name().await
    }

    pub async fn base_js_url(&self) -> Result<String, String> {
        shared().get_base_js_url().await
    }

    pub async fn signature_timestamp(&self, url: Option<String>) -> Result<i64, String> {
        shared().get_signature_timestamp(url.as_deref()).await
    }

    pub async fn channel(&self, channel_id: String) -> Result<String, String> {
        encode(shared().get_channel(&channel_id).await?)
    }

    pub async fn channel_episodes(
        &self,
        channel_id: String,
        params: String,
    ) -> Result<String, String> {
        encode(shared().get_channel_episodes(&channel_id, &params).await?)
    }

    pub async fn podcast(
        &self,
        playlist_id: String,
        limit: Option<i32>,
    ) -> Result<String, String> {
        encode(
            shared()
                .get_podcast(&playlist_id, limit.map(|l| l.max(0) as usize))
                .await?,
        )
    }

    pub async fn episode(&self, video_id: String) -> Result<String, String> {
        encode(shared().get_episode(&video_id).await?)
    }

    pub async fn episodes_playlist(&self, playlist_id: String) -> Result<String, String> {
        encode(shared().get_episodes_playlist(&playlist_id).await?)
    }

    pub async fn user(&self, channel_id: String) -> Result<String, String> {
        encode(shared().get_user(&channel_id).await?)
    }

    pub async fn user_playlists(
        &self,
        channel_id: String,
        params: String,
    ) -> Result<String, String> {
        encode(shared().get_user_playlists(&channel_id, &params).await?)
    }

    pub async fn user_videos(&self, channel_id: String, params: String) -> Result<String, String> {
        encode(shared().get_user_videos(&channel_id, &params).await?)
    }
}

fn trim_array_field(mut page: Value, field: &str, limit: usize) -> Value {
    if let Some(arr) = page.get_mut(field).and_then(Value::as_array_mut) {
        arr.truncate(limit);
    }
    page
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decode_filter_matches_all_search_filter_names() {
        assert_eq!(decode_filter(None).unwrap(), None);
        assert_eq!(decode_filter(Some("community_playlists".into())).unwrap(), Some(SearchFilter::CommunityPlaylists));
        assert!(decode_filter(Some("nope".into())).is_err());
    }

    #[test]
    fn trim_array_field_caps_only_the_named_field() {
        let page = serde_json::json!({"title": "Album", "tracks": [1, 2, 3]});
        assert_eq!(trim_array_field(page, "tracks", 2), serde_json::json!({"title": "Album", "tracks": [1, 2]}));
    }
}
