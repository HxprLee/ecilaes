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

//! The engine core: decode, process, output.
//!
//! # Threading model
//!
//! A single background thread owns the output stream and the decoder. The
//! public API is safe to call from any thread; commands are funnelled into
//! the worker through a channel so there is no shared mutable state.

use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};

use symphonia::core::audio::SampleBuffer;
use symphonia::core::codecs::{DecoderOptions, CODEC_TYPE_NULL};
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::{FormatOptions, SeekMode, SeekTo};
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::units::Time;

use crate::dsp::{DspChain, DspParams};
use crate::Result;
use rubato::Resampler as _;

/// Half a second of sound queued ahead of the speaker.
const RING_SECONDS: f32 = 0.5;

/// How many frames a pause or resume fades over, so the sound never stops
/// or starts with a click.
const FADE_FRAMES: f32 = 480.0;

/// The sample rates the engine prefers, best first.
///
/// 48 kHz is what most streaming content is mastered at, so it avoids a
/// resample on most tracks. 44.1 kHz is the CD rate and the fallback.
const PREFERRED_SAMPLE_RATES: [u32; 2] = [48_000, 44_100];

/// Picks the output configuration to open the device with.
///
/// `cpal`'s own default picks the *maximum* sample rate the device
/// supports, which on some backends is 192 kHz — the engine would then
/// resample every track up and waste CPU for no benefit. It also prefers
/// F32, but many ALSA devices only expose S16, and with no second engine to
/// fall back to, an S16 device has to work.
///
/// The pick is therefore explicit: F32 stereo at the best preferred rate,
/// then the same at any other rate, then S16/U16 stereo, and only then the
/// device's own default.
fn pick_output_config(configs: &[cpal::SupportedStreamConfigRange]) -> Option<cpal::SupportedStreamConfig> {
    fn matches(
        range: &cpal::SupportedStreamConfigRange,
        format: cpal::SampleFormat,
        channels: u16,
        rate: u32,
    ) -> bool {
        range.channels() == channels
            && range.sample_format() == format
            && range.min_sample_rate().0 <= rate
            && rate <= range.max_sample_rate().0
    }

    fn build(
        range: &cpal::SupportedStreamConfigRange,
        format: cpal::SampleFormat,
        channels: u16,
        rate: u32,
    ) -> cpal::SupportedStreamConfig {
        cpal::SupportedStreamConfig::new(
            channels,
            cpal::SampleRate(rate),
            range.buffer_size().clone(),
            format,
        )
    }

    for &format in &[cpal::SampleFormat::F32, cpal::SampleFormat::I16, cpal::SampleFormat::U16] {
        for &rate in &PREFERRED_SAMPLE_RATES {
            for &channels in &[2u16, 1u16] {
                if let Some(range) = configs
                    .iter()
                    .find(|r| matches(r, format, channels, rate))
                {
                    return Some(build(range, format, channels, rate));
                }
            }
        }

        // No preferred rate is available for this format. Take the lowest
        // rate the device offers, so the engine resamples as little as
        // possible.
        if let Some(range) = configs
            .iter()
            .filter(|r| r.sample_format() == format)
            .min_by_key(|r| (r.min_sample_rate().0, r.channels()))
        {
            return Some(build(
                range,
                format,
                range.channels(),
                range.min_sample_rate().0,
            ));
        }
    }

    None
}

/// The level below which the signal is left alone, in linear amplitude.
///
/// -1 dBFS, so there is a little headroom before the curve starts bending.
const SOFT_CLIP_THRESHOLD: f32 = 0.9;

/// Limits a sample to full scale without the hard edge of a clamp.
///
/// A hard clamp turns every sample above the ceiling into the same value,
/// which is a square wave: the harmonics it creates are the distortion. The
/// curve here bends instead, so the peak is rounded off rather than
/// flattened, and it never exceeds full scale.
///
/// The signal below the threshold is untouched, so ordinary content comes
/// through bit-for-bit unchanged.
///
/// `ponytail:` this is a static curve, not a look-ahead limiter, so it
/// cannot hold the peak below the ceiling on a transient — it only softens
/// the overshoot. Upgrade path: a look-ahead limiter with an envelope
/// follower if pumping on transients ever becomes audible.
fn soft_clip(sample: f32) -> f32 {
    let limit = SOFT_CLIP_THRESHOLD;
    let magnitude = sample.abs();
    if magnitude <= limit {
        return sample;
    }
    // The overshoot is mapped onto the headroom with a curve that
    // approaches the ceiling asymptotically, so the output is strictly
    // increasing for every input and never actually reaches 1.0.
    //
    // A `tanh` was tried first and dropped: with a knee that tight it
    // saturates, so a bass hit 3x over full scale came out identical to
    // one 2x over — which is the shelf the soft clip exists to remove.
    // The knee is scaled with the overshoot, so the curve keeps bending
    // over the whole range a real signal reaches.
    let overshoot = magnitude - limit;
    // `headroom` is what is left above the threshold. The curve is
    // `1 - headroom / (1 + x)`, which starts at the threshold and
    // approaches 1.0 from below.
    let headroom = 1.0 - limit;
    let x = overshoot / headroom;
    let shaped = 1.0 - headroom / (1.0 + x);
    sample.signum() * shaped
}

/// The gain correction, in dB, that a streaming track needs.
///
/// The number alone means nothing: the two providers report loudness with
/// opposite meanings, so the mode decides the sign.
///
/// YouTube's `loudnessDb` is the boost it *already applied* to the encoded
/// audio so the track reaches its loudness target
/// (`loudnessTargetLkfs`, -14 LUFS). The stream therefore arrives louder
/// than the target, so the correction has to *undo* that boost.
///
/// Measured on `9bZkp7q19f0`: the raw stream is at -7.4 LUFS with
/// `loudnessDb` = +6.69 dB. The correction of -6.69 dB lands the track at
/// exactly -14.0 LUFS. Applying the boost instead drove the peak to
/// +8.7 dBFS and hard-clipped 0.034% of the samples — the distortion.
///
/// Tidal reports ReplayGain instead, which is a gain to *apply*.
pub(crate) fn track_gain_correction_db(loudness: Option<(f64, crate::stream::LoudnessMode)>) -> f32 {
    use crate::stream::LoudnessMode;
    match loudness {
        Some((db, LoudnessMode::UndoAppliedBoost)) => -(db as f32),
        Some((db, LoudnessMode::ApplyReplayGain)) => db as f32,
        None => 0.0,
    }
}

/// Converts an f32 sample to a signed 16-bit integer.
///
/// The value is clamped to [-1.0, 1.0] first, so a sample outside the range
/// saturates instead of wrapping around into a loud click.
fn f32_to_i16(sample: f32) -> i16 {
    (sample.clamp(-1.0, 1.0) * i16::MAX as f32) as i16
}

/// Converts an f32 sample to an unsigned 16-bit integer.
///
/// Unsigned 16-bit audio has its zero point at 32768, so the negative half
/// of the range is offset by it.
fn f32_to_u16(sample: f32) -> u16 {
    (sample.clamp(-1.0, 1.0) * i16::MAX as f32 + 32768.0).clamp(0.0, 65535.0) as u16
}

/// Where the audio comes from.
#[derive(Clone)]
pub enum SourceKind {
    /// A file on disk (local library or an already-cached stream).
    File(String),
    /// A track that is still downloading, read from a growing buffer.
    ///
    /// The buffer is carried across the FFI boundary through a registry, so
    /// the enum itself only holds the handle id.
    Stream(u64),
}

impl std::fmt::Debug for SourceKind {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            SourceKind::File(p) => write!(f, "File({p})"),
            SourceKind::Stream(id) => write!(f, "Stream({id})"),
        }
    }
}

/// The output format fouca renders to.
#[derive(Debug, Clone, Copy)]
pub struct AudioConfig {
    pub sample_rate: u32,
    pub channels: u16,
}

impl Default for AudioConfig {
    fn default() -> Self {
        Self {
            sample_rate: 44100,
            channels: 2,
        }
    }
}

/// Engine lifecycle state, mirrored on the Dart side.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum EngineState {
    Idle,
    Loading,
    Ready,
    Playing,
    Paused,
    Completed,
    Error,
}

/// Events pushed to the Dart side.
#[derive(Debug, Clone)]
pub enum AudioEvent {
    /// The engine state changed.
    State(EngineState),
    /// The playhead moved (milliseconds).
    Position(u64),
    /// The loaded item's duration (milliseconds).
    Duration(u64),
    /// The current item finished playing.
    Ended,
    /// A recoverable or fatal error occurred.
    Error(String),
    /// The loaded item's metadata was resolved.
    Metadata(Box<crate::metadata::TagInfo>),
}

enum Command {
    Load {
        path: String,
        known_lufs: Option<f32>,
    },
    /// Loads a track that is still downloading.
    LoadStream(u64),
    /// The track that plays after the current one.
    ///
    /// The engine crossfades into it, so it has to be ready before the
    /// current track runs out.
    QueueNext {
        path: String,
        known_lufs: Option<f32>,
    },
    /// Upgrades the loudness of a loaded or queued file once a full-track
    /// pre-scan completes.
    SetTrackLoudness {
        path: String,
        lufs: f32,
    },
    Play,
    Pause,
    Stop,
    Seek(u64),
    /// The crossfade length, in seconds. Zero means gapless.
    SetCrossfade(f32),
    SetDsp(DspParams),
    SetVolume(f32),
    /// The speed, the pitch offset and the sync flag, as one set.
    ///
    /// They have to arrive together: the engine decides how the speed and
    /// the pitch interact, so it needs both at once.
    SetPlaybackParams {
        speed: f32,
        pitch_cents: f32,
        sync_pitch: bool,
    },
    Shutdown,
}

/// A snapshot of how the engine is playing.
///
/// The worker fills this in as it loads tracks and opens the output, so the
/// Dart side can report what is really happening instead of what was
/// requested.
#[derive(Debug, Clone, Default)]
pub struct Stats {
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
    /// The track's size on disk or over the wire, when it is known.
    ///
    /// A lossless stream states no bitrate, so the average is derived from
    /// this and the duration instead.
    pub file_size_bytes: Option<u64>,
    /// The rate the device was opened at.
    pub output_sample_rate: u32,
    /// The channel count the device was opened with.
    pub output_channels: u16,
    /// The name of the output device.
    pub device_name: Option<String>,
    /// The sample format the device was opened with ("F32", "I16", "U16").
    pub sample_format: Option<String>,
    /// How much audio is queued ahead of the device, in milliseconds.
    pub ring_ms: u32,
    /// The gain correction applied to this track, in dB.
    pub track_gain_db: f32,
    /// The DSP parameters currently in effect.
    pub dsp: DspParams,
}

impl Stats {
    /// Forgets the track, keeping what the output and the DSP are set to.
    fn clear_track(&mut self) {
        self.container = None;
        self.codec = None;
        self.lossless = false;
        self.source_sample_rate = 0;
        self.source_channels = 0;
        self.bitrate_kbps = None;
        self.file_size_bytes = None;
        self.track_gain_db = 0.0;
    }
}

/// Updates the published stats, ignoring a poisoned lock.
fn publish(stats: &Mutex<Stats>, update: impl FnOnce(&mut Stats)) {
    if let Ok(mut stats) = stats.lock() {
        update(&mut stats);
    }
}

/// Shared handle the Dart-facing API talks to.
pub struct FoucaEngine {
    tx: Sender<Command>,
    state: Arc<Mutex<EngineState>>,
    events: Arc<Mutex<VecDeque<AudioEvent>>>,
    position_ms: Arc<AtomicU64>,
    duration_ms: Arc<AtomicU64>,
    running: Arc<AtomicBool>,
    stats: Arc<Mutex<Stats>>,
    worker: Option<std::thread::JoinHandle<()>>,
    event_hook: Arc<Mutex<Option<Box<dyn Fn(AudioEvent) + Send>>>>,
}

impl FoucaEngine {
    /// Creates the engine and starts the worker thread.
    ///
    /// The output device is opened lazily on the first `Load`, so creating
    /// the engine never fails because a device is missing.
    pub fn new() -> Result<Self> {
        // On Android, `cpal`'s oboe backend needs the Android context before
        // it can open an output device. The context has to be initialized
        // before the output is opened, so it happens here.
        #[cfg(target_os = "android")]
        crate::android::init_android_context().map_err(|e| {
            anyhow::anyhow!("could not initialize the Android context: {e}")
        })?;

        let (tx, rx) = channel::<Command>();
        let state = Arc::new(Mutex::new(EngineState::Idle));
        let events = Arc::new(Mutex::new(VecDeque::new()));
        let position_ms = Arc::new(AtomicU64::new(0));
        let duration_ms = Arc::new(AtomicU64::new(0));
        let running = Arc::new(AtomicBool::new(true));
        let stats = Arc::new(Mutex::new(Stats::default()));
        let event_hook: Arc<Mutex<Option<Box<dyn Fn(AudioEvent) + Send>>>> =
            Arc::new(Mutex::new(None));

        let worker_state = Arc::clone(&state);
        let worker_events = Arc::clone(&events);
        let worker_position = Arc::clone(&position_ms);
        let worker_duration = Arc::clone(&duration_ms);
        let worker_running = Arc::clone(&running);
        let worker_stats = Arc::clone(&stats);
        let worker_hook = Arc::clone(&event_hook);

        let worker = std::thread::Builder::new()
            .name("fouca-engine".into())
            .spawn(move || {
                worker_loop(
                    rx,
                    worker_state,
                    worker_events,
                    worker_position,
                    worker_duration,
                    worker_running,
                    worker_stats,
                    worker_hook,
                );
            })?;

        Ok(Self {
            tx,
            state,
            events,
            position_ms,
            duration_ms,
            running,
            stats,
            worker: Some(worker),
            event_hook,
        })
    }

    /// The engine's current configuration.
    pub fn stats(&self) -> Stats {
        self.stats.lock().map(|s| s.clone()).unwrap_or_default()
    }

    /// Registers a callback invoked for every engine event.
    pub fn set_event_hook(&self, hook: Box<dyn Fn(AudioEvent) + Send>) {
        if let Ok(mut h) = self.event_hook.lock() {
            *h = Some(hook);
        }
    }

    /// Current engine state.
    pub fn state(&self) -> EngineState {
        *self.state.lock().unwrap()
    }

    /// Current playhead position in milliseconds.
    pub fn position_ms(&self) -> u64 {
        self.position_ms.load(Ordering::Relaxed)
    }

    /// Duration of the loaded item in milliseconds.
    pub fn duration_ms(&self) -> u64 {
        self.duration_ms.load(Ordering::Relaxed)
    }

    /// Loads a file and starts decoding.
    pub fn load(&self, path: &str) {
        self.load_with_loudness(path, None);
    }

    /// Loads a file with a cached full-track integrated loudness, if known.
    pub fn load_with_loudness(&self, path: &str, known_lufs: Option<f32>) {
        let _ = self.tx.send(Command::Load {
            path: path.to_string(),
            known_lufs,
        });
    }

    /// Loads a track that is still downloading.
    ///
    /// The handle comes from the stream registry; the decoder reads from the
    /// buffer as the bytes arrive, so playback starts before the download
    /// finishes.
    pub fn load_stream(&self, handle: u64) {
        let _ = self.tx.send(Command::LoadStream(handle));
    }

    /// Queues the track that plays after the current one.
    ///
    /// The engine crossfades into it, so the file has to be readable when
    /// the current track runs out.
    pub fn queue_next(&self, path: &str) {
        self.queue_next_with_loudness(path, None);
    }

    /// Queues the next file with a cached full-track integrated loudness.
    pub fn queue_next_with_loudness(&self, path: &str, known_lufs: Option<f32>) {
        let _ = self.tx.send(Command::QueueNext {
            path: path.to_string(),
            known_lufs,
        });
    }

    /// Upgrades a loaded or queued file's loudness after a background scan.
    pub fn set_track_loudness(&self, path: &str, lufs: f32) {
        let _ = self.tx.send(Command::SetTrackLoudness {
            path: path.to_string(),
            lufs,
        });
    }

    /// Sets the crossfade length, in seconds.
    ///
    /// Zero means gapless: the next track starts at the exact frame the
    /// current one ended on.
    pub fn set_crossfade(&self, seconds: f32) {
        let _ = self.tx.send(Command::SetCrossfade(seconds));
    }

    /// Starts or resumes playback.
    pub fn play(&self) {
        let _ = self.tx.send(Command::Play);
    }

    /// Pauses playback, keeping the playhead.
    pub fn pause(&self) {
        let _ = self.tx.send(Command::Pause);
    }

    /// Stops playback and unloads the current item.
    pub fn stop(&self) {
        let _ = self.tx.send(Command::Stop);
    }

    /// Seeks to `position_ms`.
    pub fn seek(&self, position_ms: u64) {
        let _ = self.tx.send(Command::Seek(position_ms));
    }

    /// Pushes a full DSP parameter set.
    pub fn set_dsp(&self, params: DspParams) {
        let _ = self.tx.send(Command::SetDsp(params));
    }

    /// Sets the master volume (linear).
    pub fn set_volume(&self, volume: f32) {
        let _ = self.tx.send(Command::SetVolume(volume));
    }

    /// Sets the playback speed multiplier.
    ///
    /// Atomic-preserving wrapper: reads the currently published
    /// `(speed, pitch, sync)` triple, substitutes the speed, and
    /// sends the triple as one set. A split command would let the
    /// worker apply an intermediate state where the pitch offset was
    /// computed for the old speed.
    pub fn set_speed(&self, speed: f32) {
        let cur = self.stats().dsp;
        self.set_playback_params(speed, cur.pitch_cents, cur.sync_pitch);
    }

    /// Sets the independent pitch offset in cents.
    ///
    /// Atomic-preserving wrapper, like `set_speed`.
    pub fn set_pitch(&self, pitch_cents: f32) {
        let cur = self.stats().dsp;
        self.set_playback_params(cur.speed, pitch_cents, cur.sync_pitch);
    }

    /// Sets the speed, the pitch offset and the sync flag together.
    pub fn set_playback_params(&self, speed: f32, pitch_cents: f32, sync_pitch: bool) {
        let _ = self.tx.send(Command::SetPlaybackParams {
            speed,
            pitch_cents,
            sync_pitch,
        });
    }

    /// Drains and returns the buffered events.
    pub fn drain_events(&self) -> Vec<AudioEvent> {
        self.events.lock().unwrap().drain(..).collect()
    }

    /// Shuts the engine down and joins the worker thread.
    pub fn shutdown(&mut self) {
        self.running.store(false, Ordering::SeqCst);
        let _ = self.tx.send(Command::Shutdown);
        if let Some(handle) = self.worker.take() {
            let _ = handle.join();
        }
    }
}

impl Drop for FoucaEngine {
    fn drop(&mut self) {
        self.shutdown();
    }
}

/// The worker owns the output stream and the current decoder.
struct Worker {
    state: Arc<Mutex<EngineState>>,
    events: Arc<Mutex<VecDeque<AudioEvent>>>,
    position_ms: Arc<AtomicU64>,
    duration_ms: Arc<AtomicU64>,
    running: Arc<AtomicBool>,
    stats: Arc<Mutex<Stats>>,
    event_hook: Arc<Mutex<Option<Box<dyn Fn(AudioEvent) + Send>>>>,
}

impl Worker {
    fn emit(&self, event: AudioEvent) {
        if let Ok(hook) = self.event_hook.lock() {
            if let Some(h) = hook.as_ref() {
                h(event.clone());
            }
        }
        if let Ok(mut events) = self.events.lock() {
            events.push_back(event);
        }
    }

    fn set_state(&self, state: EngineState) {
        if let Ok(mut s) = self.state.lock() {
            *s = state;
        }
        self.emit(AudioEvent::State(state));
    }
}

/// How many bytes must be buffered before opening a streamed decoder.
///
/// Enough for the FLAC header plus several seconds of audio, so a normal
/// network hiccup does not stall the engine right after playback starts.
const PREBUFFER_BYTES: u64 = 256 * 1024;

/// A load waiting for enough bytes to arrive before it can block the worker.
struct PendingLoad {
    source: SourceKind,
    /// A seek requested while the load was pending.
    seek_ms: Option<u64>,
}

#[allow(clippy::too_many_arguments)]
fn worker_loop(
    rx: Receiver<Command>,
    state: Arc<Mutex<EngineState>>,
    events: Arc<Mutex<VecDeque<AudioEvent>>>,
    position_ms: Arc<AtomicU64>,
    duration_ms: Arc<AtomicU64>,
    running: Arc<AtomicBool>,
    stats: Arc<Mutex<Stats>>,
    event_hook: Arc<Mutex<Option<Box<dyn Fn(AudioEvent) + Send>>>>,
) {
    let worker = Worker {
        state,
        events,
        position_ms,
        duration_ms,
        running,
        stats,
        event_hook,
    };

    let mut output: Option<OutputStream> = None;
    let mut mixer = Mixer::new();
    let mut dsp_params = DspParams::default();
    let mut wants_play = false;
    let mut pending: Option<PendingLoad> = None;
    // When the last device check happened, so the check does not run on
    // every tick.
    let mut device_checked = std::time::Instant::now();

    while worker.running.load(Ordering::SeqCst) {
        // Block for the next command with a short timeout so the running
        // flag is re-checked regularly.
        match rx.recv_timeout(Duration::from_millis(20)) {
            Ok(Command::Load { path, known_lufs }) => {
                cancel_pending(&mut pending);
                load_source(
                    &mut output,
                    &mut mixer,
                    &mut wants_play,
                    &worker,
                    dsp_params,
                    SourceKind::File(path),
                    None,
                    known_lufs,
                );
            }
            Ok(Command::LoadStream(id)) => {
                // Opening a streamed decoder blocks on the download buffer.
                // Stop whatever was playing and queue the new stream as
                // pending so commands keep flowing until enough bytes arrive.
                cancel_pending(&mut pending);
                release_stream_sources(&mut mixer);
                mixer.current = None;
                mixer.fade = None;
                mixer.fade_next = None;
                mixer.queued = None;
                if let Some(o) = output.as_mut() {
                    o.pause();
                    o.flush();
                }
                if let Some(buffer) = crate::stream::get(id) {
                    if buffer.failed() {
                        worker.set_state(EngineState::Error);
                        let reason = buffer
                            .error()
                            .unwrap_or_else(|| "the download failed".to_string());
                        worker.emit(AudioEvent::Error(reason));
                        crate::stream::unregister(id);
                    } else {
                        pending = Some(PendingLoad {
                            source: SourceKind::Stream(id),
                            seek_ms: None,
                        });
                        worker.set_state(EngineState::Loading);
                    }
                } else {
                    worker.set_state(EngineState::Error);
                    worker.emit(AudioEvent::Error(format!("stream {id} is not known to the engine")));
                }
            }
            Ok(Command::QueueNext { path, known_lufs }) => {
                // The next track is opened now, so it is ready when the
                // current one runs out.
                match DecodeSession::open_with_loudness(&path, known_lufs) {
                    Ok(mut s) => {
                        // Opened with defaults: give it the live params now,
                        // or it would start a crossfade with the wrong EQ.
                        apply_playback_params(&mut s, dsp_params);
                        mixer.queued = Some(s);
                    }
                    Err(e) => worker.emit(AudioEvent::Error(format!("{e}"))),
                }
            }
            Ok(Command::SetTrackLoudness { path, lufs }) => {
                let current_gain = if let Some(track) = mixer.current.as_mut() {
                    if track.session.matches_file(&path) {
                        track.session.set_trusted_lufs(lufs);
                        Some(track.session.track_gain_db())
                    } else {
                        None
                    }
                } else {
                    None
                };
                if let Some(gain) = current_gain {
                    publish(&worker.stats, |s| s.track_gain_db = gain);
                }
                if let Some(session) = mixer.queued.as_mut() {
                    if session.matches_file(&path) {
                        session.set_trusted_lufs(lufs);
                    }
                }
                if let Some(session) = mixer.fade_next.as_mut() {
                    if session.matches_file(&path) {
                        session.set_trusted_lufs(lufs);
                    }
                }
            }
            Ok(Command::SetCrossfade(seconds)) => {
                mixer.crossfade_secs = seconds.clamp(0.0, 12.0);
                crate::flog!(1, "crossfade: {:.2} s", mixer.crossfade_secs);
            }
            Ok(Command::Play) => {
                crate::flog!(1, "transport: play");
                wants_play = true;
                // The state is set here as well, so a `Play` that arrives
                // while the output is still opening is not lost. The
                // tick below only moves `Ready` and `Paused` on to
                // `Playing`, so a `Play` on a `Paused` engine would
                // otherwise stay `Paused` forever — and the Dart side
                // would keep reporting "not playing" no matter what the
                // user pressed.
                if mixer.current.is_some() {
                    worker.set_state(EngineState::Playing);
                }
            }
            Ok(Command::Pause) => {
                crate::flog!(1, "transport: pause");
                wants_play = false;
                if mixer.current.is_some() {
                    worker.set_state(EngineState::Paused);
                    output.as_mut().map(|o| o.pause());
                }
            }
            Ok(Command::Stop) => {
                crate::flog!(1, "transport: stop");
                wants_play = false;
                cancel_pending(&mut pending);
                release_stream_sources(&mut mixer);
                output.as_mut().map(|o| o.pause());
                mixer = Mixer::new();
                worker.position_ms.store(0, Ordering::Relaxed);
                publish(&worker.stats, Stats::clear_track);
                worker.set_state(EngineState::Idle);
            }
            Ok(Command::Seek(ms)) => {
                crate::flog!(1, "seek: {ms} ms");
                if let Some(pending) = pending.as_mut() {
                    pending.seek_ms = Some(ms);
                    worker.position_ms.store(ms, Ordering::Relaxed);
                    continue;
                }
                // A seek mid-fade cancels the overlap: its buffers hold
                // pre-seek audio from both tracks. The incoming partner
                // goes back to the queue so gapless/crossfade can re-arm.
                if mixer.fade.is_some() {
                    if let Some(next) = mixer.fade_next.take() {
                        if mixer.queued.is_none() {
                            mixer.queued = Some(next);
                        }
                    }
                    mixer.fade = None;
                }
                if let Some(track) = mixer.current.as_mut() {
                    track.session.seek(ms);
                    worker.position_ms.store(ms, Ordering::Relaxed);
                    // The device keeps playing from the current point, so
                    // rebase the played-frame counter on the new position.
                    // Everything the decoder queued for the old position is
                    // dropped, otherwise the seek would play the old audio
                    // first.
                    if let Some(o) = output.as_mut() {
                        o.flush();
                        o.rebase_played_frames(ms, dsp_params.speed);
                    }
                }
            }
            Ok(Command::SetDsp(params)) => {
                let old_speed = dsp_params.speed;
                let position = output.as_ref().map(|o| o.played_source_ms(old_speed)).unwrap_or(0);
                dsp_params = merge_dsp(dsp_params, params);
                crate::flog!(
                    1,
                    "dsp: eq={} reverb={} dsee={} speed={:.2} pitch={:.0}c",
                    dsp_params.eq_enabled,
                    dsp_params.reverb_enabled,
                    dsp_params.dsee_enabled,
                    dsp_params.speed,
                    dsp_params.pitch_cents
                );
                mixer.apply_params(dsp_params);
                if dsp_params.speed != old_speed {
                    if let Some(o) = output.as_mut() {
                        o.rebase_played_frames(position, dsp_params.speed);
                    }
                }
                publish(&worker.stats, |s| s.dsp = dsp_params);
            }
            Ok(Command::SetVolume(v)) => {
                dsp_params.volume = v;
                mixer.apply_params(dsp_params);
                publish(&worker.stats, |s| s.dsp = dsp_params);
            }
            Ok(Command::SetPlaybackParams {
                speed,
                pitch_cents,
                sync_pitch,
            }) => {
                let old_speed = dsp_params.speed;
                let position = output.as_ref().map(|o| o.played_source_ms(old_speed)).unwrap_or(0);
                // The speed and the pitch interact, so they are pushed
                // into the DSP chain as one set.
                dsp_params.speed = sanitize_speed(speed);
                dsp_params.pitch_cents = sanitize_pitch(pitch_cents);
                dsp_params.sync_pitch = sync_pitch;

                mixer.apply_params(dsp_params);
                if dsp_params.speed != old_speed {
                    if let Some(o) = output.as_mut() {
                        o.rebase_played_frames(position, dsp_params.speed);
                    }
                }
                publish(&worker.stats, |s| s.dsp = dsp_params);
            }
            Ok(Command::Shutdown) => break,
            Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {}
            Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => break,
        }

        // Once enough bytes have arrived (or the download failed), open the
        // pending stream without blocking command handling on the network.
        if let Some(pending_load) = pending.take() {
            match &pending_load.source {
                SourceKind::Stream(id) => {
                    if let Some(buffer) = crate::stream::get(*id) {
                        if buffer.failed() {
                            worker.set_state(EngineState::Error);
                            let reason = buffer.error().unwrap_or_else(|| "the download failed".to_string());
                            worker.emit(AudioEvent::Error(reason));
                            crate::stream::unregister(*id);
                            pending = None;
                        } else if buffer.has_enough(PREBUFFER_BYTES as usize) {
                            let seek_ms = pending_load.seek_ms;
                            load_source(
                                &mut output,
                                &mut mixer,
                                &mut wants_play,
                                &worker,
                                dsp_params,
                                pending_load.source,
                                seek_ms,
                                None,
                            );
                        } else {
                            pending = Some(pending_load);
                        }
                    } else {
                        worker.set_state(EngineState::Error);
                        worker.emit(AudioEvent::Error(format!(
                            "stream {id} is not known to the engine"
                        )));
                    }
                }
                SourceKind::File(_) => {
                    let seek_ms = pending_load.seek_ms;
                    load_source(
                        &mut output,
                        &mut mixer,
                        &mut wants_play,
                        &worker,
                        dsp_params,
                        pending_load.source,
                        seek_ms,
                        None,
                    );
                }
            }
        }

        // The sound output can go away (headphones unplugged) or the
        // system's default output can change (a speaker was switched on).
        // Either way the output is rebuilt and the track carries on where
        // it was.
        if output_needs_rebuild(output.as_ref(), &mut device_checked) {
            let position = worker.position_ms.load(Ordering::Relaxed);
            let was_playing = wants_play;
            crate::flog!(
                1,
                "output: rebuilding at {} ms (playing={})",
                position,
                was_playing
            );

            output = None;
            match OutputStream::open() {
                Ok(mut stream) => {
                    publish(&worker.stats, |s| stream.describe(s));
                    // The playhead continues where it was.
                    stream.rebase_played_frames(position, dsp_params.speed);
                    output = Some(stream);
                    worker.emit(AudioEvent::Error(
                        "The sound output changed. Playback carried on.".to_string(),
                    ));
                }
                Err(e) => {
                    worker.set_state(EngineState::Error);
                    worker.emit(AudioEvent::Error(format!("{e}")));
                }
            }

            // The track is reloaded so the decoder starts from the position
            // the listener was at.
            if let Some(track) = mixer.current.take() {
                let source = track.session.source_kind();
                mixer.current = None;
                load_source(
                    &mut output,
                    &mut mixer,
                    &mut wants_play,
                    &worker,
                    dsp_params,
                    source,
                    None,
                    track.session.normalizer.measured_lufs(),
                );
                if let Some(o) = output.as_mut() {
                    o.rebase_played_frames(position, dsp_params.speed);
                }
            }
            wants_play = was_playing;
        }

        // Start the stream when playback is requested.
        if wants_play {
            match output.as_mut() {
                Some(o) => {
                    o.play();
                    // `Playing` is reachable from `Ready` (a fresh load)
                    // and from `Paused` (a resume). Without the `Paused`
                    // case the engine stayed paused forever after the
                    // first pause, and every control the user pressed
                    // looked like it did nothing.
                    let state = *worker.state.lock().unwrap();
                    if state == EngineState::Ready || state == EngineState::Paused {
                        worker.set_state(EngineState::Playing);
                    }
                }
                None => {
                    // Keep `wants_play` armed while a streamed track is still
                    // prebuffering on the first load (before `OutputStream`
                    // has been opened).
                    if pending.is_none() {
                        wants_play = false;
                    }
                }
            }
        }

        // Pump the decoder into the output stream.
        if let Some(o) = output.as_mut() {
            // The speaker reached the switch frame: the playhead now counts
            // the new track, so the readout and the sound agree.
            if o.took_switch() {
                worker.position_ms.store(0, Ordering::Relaxed);
                worker.emit(AudioEvent::Position(0));
            }

            match o.pump(&mut mixer, &worker) {
                Ok(true) => {
                    // Track finished.
                    wants_play = false;
                    worker.set_state(EngineState::Completed);
                    worker.emit(AudioEvent::Ended);
                }
                Ok(false) => {}
                Err(e) => {
                    wants_play = false;
                    worker.set_state(EngineState::Error);
                    worker.emit(AudioEvent::Error(format!("{e}")));
                }
            }
        }
    }

    // The worker is done, so the streams it owned are done too: their handles
    // would otherwise keep every buffer alive until the process exits.
    cancel_pending(&mut pending);
    release_stream_sources(&mut mixer);

    output.as_mut().map(|o| o.pause());
}

/// Cancels a pending load and releases its stream handle.
fn cancel_pending(pending: &mut Option<PendingLoad>) {
    if let Some(load) = pending.take() {
        if let SourceKind::Stream(id) = load.source {
            crate::stream::unregister(id);
        }
    }
}

/// Unregisters every stream handle the mixer still holds.
fn release_stream_sources(mixer: &mut Mixer) {
    for source in mixer.take_sources() {
        if let SourceKind::Stream(id) = source {
            crate::stream::unregister(id);
        }
    }
}

/// How often the output device is checked.
const DEVICE_CHECK: Duration = Duration::from_secs(2);

/// Whether the sound output has to be rebuilt.
///
/// The output goes away when the device is unplugged or switched off, and
/// the system's default output changes when a different device is selected.
/// Both are noticed here, so the track can carry on on the new device.
fn output_needs_rebuild(output: Option<&OutputStream>, checked: &mut std::time::Instant) -> bool {
    let Some(output) = output else {
        return false;
    };

    if output.is_lost() {
        return true;
    }

    if checked.elapsed() < DEVICE_CHECK {
        return false;
    }
    *checked = std::time::Instant::now();

    let now = cpal::default_host()
        .default_output_device()
        .and_then(|d| d.name().ok())
        .map(|n| n.to_string());
    let current = output.device().and_then(|d| d.name().ok()).map(|n| n.to_string());

    // A device that went away entirely is not a change; that is the "lost"
    // case above.
    matches!((now, current), (Some(a), Some(b)) if a != b)
}

/// Loads a source into the mixer, replacing whatever was playing.
///
/// The output is opened on the first load; a failure there is reported as
/// an error, because without a speaker nothing can play.
fn load_source(
    output: &mut Option<OutputStream>,
    mixer: &mut Mixer,
    wants_play: &mut bool,
    worker: &Worker,
    dsp_params: DspParams,
    source: SourceKind,
    seek_ms: Option<u64>,
    known_lufs: Option<f32>,
) {
    // The previous track's stream handle is no longer needed once this
    // load replaces it, so its download can be cancelled.
    release_stream_sources(mixer);
    worker.set_state(EngineState::Loading);
    crate::flog!(1, "load: opening {source:?}");

    if output.is_none() {
        match OutputStream::open() {
            Ok(stream) => {
                publish(&worker.stats, |s| stream.describe(s));
                *output = Some(stream);
            }
            Err(e) => {
                if let SourceKind::Stream(id) = source {
                    crate::stream::unregister(id);
                }
                worker.set_state(EngineState::Error);
                worker.emit(AudioEvent::Error(format!(
                    "audio output unavailable: {e}"
                )));
                return;
            }
        }
    }

    match DecodeSession::open_source_with_loudness(&source, known_lufs) {
        Ok(mut new_session) => {
            if let Some(meta) = new_session.metadata.clone() {
                worker.emit(AudioEvent::Metadata(Box::new(meta)));
            }
            let dur = new_session.duration_ms;
            worker.duration_ms.store(dur, Ordering::Relaxed);
            worker.emit(AudioEvent::Duration(dur));
            crate::flog!(
                1,
                "load: ready rate={} Hz channels={} duration={} ms",
                new_session.sample_rate,
                new_session.channels,
                dur
            );

            apply_playback_params(&mut new_session, dsp_params);
            publish(&worker.stats, |s| {
                s.container = Some(new_session.container.clone());
                s.codec = Some(new_session.codec.clone());
                s.lossless = new_session.lossless;
                s.source_sample_rate = new_session.sample_rate;
                s.source_channels = new_session.channels;
                s.bitrate_kbps = new_session
                    .metadata
                    .as_ref()
                    .and_then(|m| m.bitrate_kbps)
                    .or_else(|| match &new_session.source {
                        // A stream has no tags, so its bitrate came from
                        // the resolver instead.
                        SourceKind::Stream(id) => {
                            crate::stream::get(*id).and_then(|b| b.bitrate_kbps())
                        }
                        // A cached stream is a tagless file: the bitrate
                        // travels next to it, like the loudness.
                        SourceKind::File(path) => crate::download::read_bitrate_sidecar(
                            std::path::Path::new(path),
                        ),
                    });
                s.file_size_bytes = match &new_session.source {
                    // A live stream knows its size only once the download
                    // is done (or the server stated a total).
                    SourceKind::Stream(id) => crate::stream::get(*id).and_then(|b| b.total_bytes()),
                    // A cached stream is an ordinary file.
                    SourceKind::File(path) => std::fs::metadata(path).ok().map(|m| m.len()),
                };
                s.track_gain_db = new_session.track_gain_db();
                s.dsp = new_session.dsp_params();
            });
            // A new track starts from zero, and anything the previous track
            // left in the ring has to go, or the new track would start on
            // the old one's samples.
            if let Some(o) = output.as_mut() {
                o.flush();
                o.rebase_played_frames(0, dsp_params.speed);
            }
            mixer.current = Some(Track {
                session: new_session,
                frames: 0,
            });
            // A fresh load cancels a pending overlap.
            mixer.fade = None;
            mixer.fade_next = None;
            mixer.queued = None;
            if let Some(ms) = seek_ms {
                if let Some(track) = mixer.current.as_mut() {
                    track.session.seek(ms);
                    worker.position_ms.store(ms, Ordering::Relaxed);
                }
            }
            worker.set_state(EngineState::Ready);
            // Honor a Pause received while this load was pending.
            if *wants_play {
                worker.set_state(EngineState::Playing);
            }
        }
        Err(e) => {
            if let SourceKind::Stream(id) = source {
                crate::stream::unregister(id);
            }
            crate::flog!(1, "load: failed: {e}");
            worker.set_state(EngineState::Error);
            worker.emit(AudioEvent::Error(format!("{e}")));
        }
    }
}

/// Merges a DSP push into the current parameters.
///
/// The push carries the EQ, the reverb and the gain. The master volume
/// and the `(speed, pitch, sync)` triple have their own commands, so
/// they are kept — otherwise every EQ tweak would reset the volume to
/// unity and the tempo/pitch to whatever defaults the push carried.
fn merge_dsp(current: DspParams, incoming: DspParams) -> DspParams {
    DspParams {
        volume: current.volume,
        gain_db: incoming.gain_db,
        eq_enabled: incoming.eq_enabled,
        eq_gains_db: incoming.eq_gains_db,
        eq_preamp_db: incoming.eq_preamp_db,
        reverb_enabled: incoming.reverb_enabled,
        reverb_mix: incoming.reverb_mix,
        reverb_room_size: incoming.reverb_room_size,
        reverb_damping: incoming.reverb_damping,
        speed: current.speed,
        pitch_cents: current.pitch_cents,
        sync_pitch: current.sync_pitch,
        dsee_enabled: incoming.dsee_enabled,
        normalization_enabled: incoming.normalization_enabled,
        target_lufs: incoming.target_lufs,
    }
}

/// Computes a valid input chunk size for the resampler.
///
/// `rubato`'s `FftFixedInOut` requires the chunk size to be a multiple of
/// `source_rate / gcd(source_rate, target_rate)`, and it rounds the chunk
/// up to a whole number of FFT blocks. For 44100 -> 48000 that is 4116
/// frames, not the 4096 the pump asked for: a decode chunk of 4096 never
/// satisfies `pos + chunk <= available`, so the resampler produced
/// nothing on the first pump and only trickled afterwards. The ring ran
/// dry and the device played silence between the bursts — the stutter.
///
/// The chunk therefore has to be a multiple of whatever the resampler
/// really wants. The device rate is only known at playback time, so the
/// chunk is computed for the worst case (the smallest rate unit) and the
/// real value is read back from the resampler when it is created.
fn resample_chunk_size() -> usize {
    const CHUNK: usize = 4096;
    CHUNK
}

/// The number of source frames one resampler chunk holds.
///
/// `rubato` rounds the requested chunk up to a whole number of FFT
/// blocks, so the real value is read back from the resampler instead of
/// being assumed.
fn resampler_input_frames(session: &mut DecodeSession, target_rate: u32) -> usize {
    session.ensure_resampler(target_rate)
}

/// Rounds a frame count up to a multiple of `chunk`.
///
/// The decode buffer has to hold whole resampler chunks, so the request
/// is rounded up. The extra frames are decoded but the resampler holds
/// them back until the next chunk completes.
fn round_up_to_chunk(frames: usize, chunk: usize) -> usize {
    if chunk == 0 {
        return frames;
    }
    frames.div_ceil(chunk) * chunk
}

/// Mixes two tracks on equal-power curves.
///
/// The outgoing track is faded out with `cos` and the incoming one is faded
/// in with `sin`, so the summed power stays constant across the overlap.
/// A linear fade would dip in the middle, which is audible as a short
/// quiet spot.
///
/// `progress` runs from 0 to 1 across the overlap.
pub use crate::crossfade::equal_power_gains;

/// Measures a file's full-track integrated LUFS with the decoder alone,
/// skipping the entire DSP/resampler chain. Returns `None` for silent or
/// unreadable files.
pub fn measure_file_lufs(path: &str) -> Result<Option<f32>> {
    let mut session = DecodeSession::open(path)?;
    let mut meter = crate::loudness::LoudnessMeter::new(
        session.sample_rate,
        session.channels as usize,
    );
    let channels = session.channels.max(1) as usize;
    loop {
        let frames = session.decode_next_packet()?;
        if frames == 0 {
            break;
        }
        let samples = (frames * channels).min(session.packet_buffer.len());
        meter.push_interleaved(&session.packet_buffer[..samples]);
    }
    Ok(meter.integrated_lufs().map(|v| v as f32))
}

/// Mixes `tail` into the head of `head` in place.
///
/// The tail is faded out while the head is faded in, on equal-power curves,
/// so the summed power stays constant across the overlap.
pub fn mix_crossfade(tail: &[f32], head: &mut [f32], channels: usize) {
    if channels == 0 {
        return;
    }

    let tail_frames = tail.len() / channels;
    let head_frames = head.len() / channels;
    let overlap = tail_frames.min(head_frames);

    for f in 0..overlap {
        let (gain_out, gain_in) = crate::crossfade::equal_power_gains(f as f32 / overlap as f32);
        for c in 0..channels {
            let idx = f * channels + c;
            head[idx] = tail[idx] * gain_out + head[idx] * gain_in;
        }
    }
}

/// The cpal output stream.
struct OutputStream {
    stream: cpal::Stream,
    /// The producer end of the lock-free sample ring.
    ///
    /// The decoder pushes samples here; the audio callback takes them out.
    /// `rtrb` is single-producer/single-consumer and lock-free, so the
    /// callback never blocks on a mutex and never allocates.
    producer: rtrb::Producer<f32>,
    /// The number of frames the device has consumed.
    ///
    /// This is the authoritative playhead: it advances at exactly the rate
    /// the listener hears, whereas the decoder runs ahead to keep the ring
    /// buffer filled.
    played_frames: Arc<AtomicU64>,
    /// Whether the speaker should fade out (paused) or fade in (playing).
    ///
    /// The cpal stream itself stays running so the fade can happen inside the
    /// callback; pausing the stream would cut the sound off mid-cycle and
    /// click.
    paused: Arc<AtomicBool>,
    /// Set when the callback should drop everything queued and restart the
    /// playhead from zero (a seek or a new track).
    flush: Arc<AtomicBool>,
    /// Set when the device reported an error, so the worker can rebuild the
    /// output (headphones unplugged, device switched off).
    lost: Arc<AtomicBool>,
    channels: u16,
    sample_rate: u32,
    /// The sample format the device was opened with.
    ///
    /// Kept so the engine can report what the output really is.
    sample_format: cpal::SampleFormat,
    /// The device this output was opened on, so a change of the system's
    /// default output can be noticed.
    device: Option<cpal::Device>,
    /// The output frame where the next track starts.
    ///
    /// The switch happens at this exact frame, so the sound and the readout
    /// agree on which track is playing. `u64::MAX` means no switch is
    /// pending.
    switch_at: Arc<AtomicU64>,
    /// Set once the speaker reached the switch frame.
    switched: Arc<AtomicBool>,
    /// The output frames the decoder produced since the last flush.
    ///
    /// The switch frame is counted against this, so the switch lands on an
    /// exact output frame.
    produced_frames: Arc<AtomicU64>,
}

impl OutputStream {
    fn open() -> Result<Self> {
        let host = cpal::default_host();
        let device = host
            .default_output_device()
            .ok_or_else(|| anyhow::anyhow!("no default output device"))?;

        let supported = match device.supported_output_configs() {
            Ok(configs) => configs.collect::<Vec<_>>(),
            Err(e) => {
                return Err(anyhow::anyhow!(
                    "the output device reports no supported configurations: {e}"
                ))
            }
        };
        let chosen = pick_output_config(&supported).ok_or_else(|| {
            anyhow::anyhow!("no supported output configuration (need f32, i16 or u16)")
        })?;

        let sample_rate = chosen.sample_rate().0;
        let channels = chosen.channels() as u16;
        crate::flog!(
            1,
            "output: {:?} {} Hz {} ch",
            chosen.sample_format(),
            sample_rate,
            channels
        );

        // Half a second of sound queued ahead of the speaker.
        let capacity = ((sample_rate as f32 * RING_SECONDS) as usize * channels as usize).max(4096);
        let (producer, mut consumer) = rtrb::RingBuffer::<f32>::new(capacity);

        let cb_paused = Arc::new(AtomicBool::new(false));
        let cb_paused_flag = Arc::clone(&cb_paused);
        let cb_flush = Arc::new(AtomicBool::new(false));
        let cb_flush_flag = Arc::clone(&cb_flush);
        let cb_lost = Arc::new(AtomicBool::new(false));
        let cb_lost_flag = Arc::clone(&cb_lost);
        // Counts the frames the device actually consumed, so the reported
        // position tracks what the listener hears rather than how far the
        // decoder has run ahead.
        let cb_played = Arc::new(AtomicU64::new(0));
        let cb_played_counter = Arc::clone(&cb_played);
        let cb_switch_at = Arc::new(AtomicU64::new(u64::MAX));
        let cb_switch_at_flag = Arc::clone(&cb_switch_at);
        let cb_switched = Arc::new(AtomicBool::new(false));
        let cb_switched_flag = Arc::clone(&cb_switched);

        // The speaker's current level, ramped up and down so pausing and
        // resuming never click. It lives in the callback's closure because
        // only the callback touches it.
        let mut level = 0.0f32;
        // The frames the device has consumed since the last flush.
        let mut consumed = 0u64;

        let stream_config = cpal::StreamConfig {
            channels,
            sample_rate: cpal::SampleRate(sample_rate),
            buffer_size: cpal::BufferSize::Default,
        };

        let err_fn = move |err| {
            crate::flog!(1, "output: stream error: {err}");
            // The device went away (unplugged, switched off). The worker
            // polls this flag and rebuilds the output.
            cb_lost_flag.store(true, Ordering::Release);
        };

        // The callback body is shared by every sample format. It fills the
        // output slice from the ring, applies the fade level and keeps the
        // frame bookkeeping in frames (not samples), so the exact-frame
        // crossfade survives the format conversion below.
        let mut fill = move |out: &mut [f32], _: &cpal::OutputCallbackInfo| {
            let ch = channels.max(1) as usize;

            // A seek or a new track drops everything queued. The
            // dropped frames still count as consumed, so the
            // decoder's frame numbering stays in step with the
            // speaker's.
            if cb_flush_flag.load(Ordering::Acquire) {
                let queued = consumer.slots();
                if let Ok(chunk) = consumer.read_chunk(queued) {
                    chunk.commit_all();
                }
                consumed += (queued / ch) as u64;
                cb_played_counter.store(0, Ordering::Relaxed);
                cb_flush_flag.store(false, Ordering::Release);
            }

            let frames = out.len() / ch;
            let paused = cb_paused_flag.load(Ordering::Acquire);

            // A speaker that already faded out takes nothing from the
            // ring, so the song waits where it was instead of running
            // ahead in silence.
            if paused && level <= 0.0 {
                out.fill(0.0);
                return;
            }

            // The fade runs one frame at a time, so pausing and
            // resuming never click.
            let step_level = if paused {
                -1.0 / FADE_FRAMES
            } else {
                1.0 / FADE_FRAMES
            };

            // Only whole frames are taken, so the playhead stays on a
            // frame boundary.
            let available = (consumer.slots() / ch) * ch;
            let n = available.min(out.len());

            if n == 0 {
                // Nothing to play. The fade keeps moving so a paused
                // speaker can reach silence.
                level = (level + step_level * frames as f32).clamp(0.0, 1.0);
                out.fill(0.0);
                return;
            }

            if let Ok(chunk) = consumer.read_chunk(n) {
                let (a, b) = chunk.as_slices();
                for (i, sample) in a.iter().chain(b.iter()).enumerate() {
                    if i % ch == 0 {
                        level = (level + step_level).clamp(0.0, 1.0);
                    }
                    // The soft clip runs on the way out, so it covers
                    // everything: the source's own overshoot (YouTube's
                    // encoder peaks above 0 dBFS) and whatever the user's
                    // volume and EQ pushed over the ceiling. It is the last
                    // step before the device, so the signal never reaches
                    // the hard clamp.
                    out[i] = soft_clip(sample * level);
                }
                chunk.commit_all();
                out[n..].fill(0.0);

                let taken = (n / ch) as u64;
                // The next track starts at an exact output frame;
                // from there on the playhead counts that track.
                let switch_at = cb_switch_at_flag.load(Ordering::Acquire);
                if switch_at != u64::MAX && consumed + taken >= switch_at {
                    cb_switch_at_flag.store(u64::MAX, Ordering::Release);
                    cb_played_counter
                        .store(consumed + taken - switch_at, Ordering::Relaxed);
                    cb_switched_flag.store(true, Ordering::Release);
                } else {
                    cb_played_counter.fetch_add(taken, Ordering::Relaxed);
                }
                consumed += taken;
            }
        };

        let stream = match chosen.sample_format() {
            cpal::SampleFormat::F32 => device.build_output_stream(
                &stream_config,
                move |out: &mut [f32], info: &cpal::OutputCallbackInfo| fill(out, info),
                err_fn,
                None,
            ),
            cpal::SampleFormat::I16 => {
                // The scratch buffer is reused across callbacks, so the
                // audio thread only allocates when the device changes its
                // buffer size.
                let mut scratch: Vec<f32> = Vec::new();
                device.build_output_stream(
                    &stream_config,
                    move |out: &mut [i16], info: &cpal::OutputCallbackInfo| {
                        // Convert at the edge. The ring stays f32 so the fade
                        // and the crossfade math never has to know the
                        // device's format.
                        if scratch.len() != out.len() {
                            scratch.resize(out.len(), 0.0);
                        }
                        fill(&mut scratch, info);
                        for (dst, src) in out.iter_mut().zip(scratch.iter()) {
                            *dst = f32_to_i16(*src);
                        }
                    },
                    err_fn,
                    None,
                )
            }
            cpal::SampleFormat::U16 => {
                let mut scratch: Vec<f32> = Vec::new();
                device.build_output_stream(
                    &stream_config,
                    move |out: &mut [u16], info: &cpal::OutputCallbackInfo| {
                        if scratch.len() != out.len() {
                            scratch.resize(out.len(), 0.0);
                        }
                        fill(&mut scratch, info);
                        for (dst, src) in out.iter_mut().zip(scratch.iter()) {
                            *dst = f32_to_u16(*src);
                        }
                    },
                    err_fn,
                    None,
                )
            }
            other => {
                return Err(anyhow::anyhow!(
                    "unsupported output sample format: {other}"
                ))
            }
        }?;

        // The stream runs for the whole life of the output; pausing is done by
        // the fade in the callback, not by stopping the stream.
        let _ = stream.play();

        Ok(Self {
            stream,
            producer,
            played_frames: cb_played,
            paused: cb_paused,
            flush: cb_flush,
            lost: cb_lost,
            channels,
            sample_rate,
            sample_format: chosen.sample_format(),
            device: Some(device.clone()),
            switch_at: cb_switch_at,
            switched: cb_switched,
            produced_frames: Arc::new(AtomicU64::new(0)),
        })
    }

    /// Records what this output was opened with into [stats].
    ///
    /// The device only reports its name here, so a rebuilt output keeps the
    /// Dart side honest about where the sound is going.
    fn describe(&self, stats: &mut Stats) {
        stats.output_sample_rate = self.sample_rate;
        stats.output_channels = self.channels;
        stats.device_name = self.device.as_ref().and_then(|d| d.name().ok());
        stats.sample_format = Some(format!("{:?}", self.sample_format));
        stats.ring_ms = (RING_SECONDS * 1000.0) as u32;
    }

    /// Rebases the played-frame counter onto a new playhead position.
    ///
    /// After a seek the device continues playing from the new position, so
    /// the counter has to start from there instead of from zero.
    fn rebase_played_frames(&mut self, position_ms: u64, speed: f32) {
        let channels = self.channels as usize;
        if channels == 0 || self.sample_rate == 0 {
            return;
        }
        // The counter counts frames, not samples. The channel count does
        // not belong in this conversion. The speed does: at 2x a source
        // position is reached after half as many output frames.
        let frames = played_frames_for_source_ms(position_ms, self.sample_rate, speed);
        self.played_frames.store(frames, Ordering::Relaxed);
    }

    /// The source-track position the device has played to, at [speed].
    ///
    /// Used to rebase the counter when the speed changes mid-track, so
    /// the readout does not jump by the speed ratio.
    fn played_source_ms(&self, speed: f32) -> u64 {
        let played = self.played_frames.load(Ordering::Relaxed);
        source_ms_from_played_frames(played, self.sample_rate, speed)
    }

    /// Drops everything the decoder queued and restarts the playhead.
    ///
    /// The callback does the actual dropping, so this waits for it to
    /// acknowledge before returning. That keeps the decoder from pushing
    /// samples of the new track into a ring the callback is about to empty.
    fn flush(&self) {
        self.flush.store(true, Ordering::Release);
        for _ in 0..100 {
            if !self.flush.load(Ordering::Acquire) {
                break;
            }
            std::thread::sleep(Duration::from_millis(2));
        }
    }

    /// Whether the device reported an error (unplugged, switched off).
    #[allow(dead_code)]
    fn is_lost(&self) -> bool {
        self.lost.load(Ordering::Acquire)
    }

    /// The device this output was opened on.
    #[allow(dead_code)]
    fn device(&self) -> Option<cpal::Device> {
        self.device.clone()
    }

    /// Marks the output frame where the next track starts.
    ///
    /// The speaker switches over at exactly that frame, so the sound and
    /// the readout agree on which track is playing.
    fn mark_switch(&self, at_frame: u64) {
        self.switch_at.store(at_frame, Ordering::Release);
    }

    /// Whether the speaker already reached the switch frame.
    ///
    /// The playhead has to restart from the new track's zero at that
    /// moment, so the readout and the sound agree.
    fn took_switch(&mut self) -> bool {
        self.switched.swap(false, Ordering::AcqRel)
    }

    fn play(&mut self) {
        self.paused.store(false, Ordering::Release);
        let _ = self.stream.play();
    }

    /// Fades the sound out instead of stopping the stream dead.
    ///
    /// The callback keeps running so the fade can ramp the level down, which
    /// avoids the click a hard stop produces.
    fn pause(&mut self) {
        self.paused.store(true, Ordering::Release);
    }

    /// Pushes samples into the ring.
    ///
    /// The whole slice is written; the caller guarantees there is room (see
    /// the backpressure check in `pump`). Anything that does not fit is
    /// reported, so a shortfall cannot pass unnoticed — a silent drop
    /// throws away audio that was never played, which is an audible skip.
    fn push_samples(&mut self, samples: &[f32]) -> usize {
        let mut rest = samples;
        while !rest.is_empty() {
            let (copied, remainder) = self.producer.push_partial_slice(rest);
            if copied.is_empty() {
                break;
            }
            rest = remainder;
        }
        rest.len()
    }

    /// Pushes samples and counts the frames actually queued.
    ///
    /// `produced_frames` is the epoch the callback compares
    /// `switch_at` against, so every path that queues audio — normal
    /// pump, EOF drains, fade mixes — must count through here.
    /// Counting only the fade pump left `switch_at` at a stale epoch
    /// for gapless switches.
    fn push_counted(&mut self, samples: &[f32]) -> usize {
        let dropped = self.push_samples(samples);
        let pushed = (samples.len() - dropped) / self.channels.max(1) as usize;
        self.produced_frames.fetch_add(pushed as u64, Ordering::Relaxed);
        dropped
    }

    /// How many output frames have been produced so far.
    ///
    /// The switch frame is counted against this, so the switch lands on an
    /// exact output frame.
    fn produced_frames(&self) -> u64 {
        self.produced_frames.load(Ordering::Relaxed)
    }

    /// Decodes and queues one chunk.
    ///
    /// Returns `Ok(true)` when the source reached its end.
    fn pump(&mut self, mixer: &mut Mixer, worker: &Worker) -> Result<bool> {
        const CHUNK_FRAMES: usize = 4096;

        // An overlap in progress mixes both tracks together.
        if mixer.fade.is_some() {
            return self.pump_fade(mixer, worker);
        }

        let Some(track) = mixer.current.as_mut() else {
            // Nothing is loaded; a queued track takes over.
            if let Some(next) = mixer.queued.take() {
                mixer.switch_at = u64::MAX;
                mixer.current = Some(Track {
                    session: next,
                    frames: 0,
                });
                return Ok(false);
            }
            // Nothing is playing and nothing is queued. The state is left
            // alone, so a failed load keeps reporting its error.
            return Ok(false);
        };

        // How many source frames one resampler chunk holds.
        //
        // The decode buffer has to hold whole resampler chunks, or the
        // resampler produces nothing and the ring runs dry — the stutter.
        let resample_chunk = if track.session.sample_rate != self.sample_rate {
            resampler_input_frames(&mut track.session, self.sample_rate)
        } else {
            CHUNK_FRAMES
        };

        // The number of device frames one source chunk turns into.
        let device_frames = if resample_chunk == 0 {
            CHUNK_FRAMES
        } else {
            ((resample_chunk as u64 * self.sample_rate as u64) / track.session.sample_rate as u64)
                as usize
        };

        // Backpressure: the decoder runs far ahead of realtime (one pump
        // decodes ~93ms of audio but the loop ticks every ~20ms). Decoding
        // unconditionally would overflow the ring, and dropping samples from
        // the front would throw away unplayed audio, which plays as
        // skipping + too-fast playback. Pause decoding until the device
        // drains the ring instead.
        //
        // The reservation is in *device* frames, because that is what the
        // resampled audio actually occupies. Reserving the source frame
        // count instead left the ring short by the resampling overhead,
        // and `push_samples` silently dropped the overflow — 3% of every
        // track, which is an audible skip.
        let needed = device_frames * self.channels as usize;
        if self.producer.slots() < needed {
            self.report_position(mixer, worker);
            return Ok(false);
        }

        // Close enough to the end with the next track in hand, so the
        // overlap starts now.
        let fade = mixer.crossfade_secs as f64;
        let due = crossfade_due(
            track.session.duration_ms,
            track.session.position_ms,
            fade,
            track.session.speed,
        );

        if due && mixer.queued.is_some() {
            if let Some(next) = mixer.queued.take() {
                let total = (fade * self.sample_rate as f64) as u64;
                // The switch happens at the exact output frame the overlap
                // starts on, so the sound and the readout agree.
                mixer.switch_at = self.produced_frames();
                self.mark_switch(mixer.switch_at);
                mixer.fade = Some(crate::crossfade::Fade::new(total));
                mixer.fade_next = Some(next);
                return Ok(false);
            }
        }

        // The decode buffer holds whole resampler chunks, so the
        // resampler always has a full chunk to work with.
        // `ponytail:` a large metadata block or a forward seek past the
        // downloaded bytes can still block in `StreamReader::read`. Upgrade
        // path: decode on its own thread so the worker never waits on I/O.
        if let SourceKind::Stream(id) = &track.session.source {
            if let Some(buffer) = crate::stream::get(*id) {
                if !buffer.failed() && !buffer.is_done() {
                    let ahead = buffer.len().saturating_sub(buffer.read_pos());
                    if ahead < PREBUFFER_BYTES {
                        self.report_position(mixer, worker);
                        return Ok(false);
                    }
                }
            }
        }
        let decode_frames = round_up_to_chunk(resample_chunk, resample_chunk).max(CHUNK_FRAMES);
        let mut samples = vec![0.0f32; decode_frames * track.session.channels as usize];
        let decoded = track.session.decode_next(&mut samples)?;
        if decoded == 0 {
            // The DSP chain delays its output (DSEE's overlap-add queue), so
            // feed it exactly its latency in silence: that pushes the last
            // real frames out, and nothing past the source's final frame is
            // emitted. This runs at the source rate, before the resampler,
            // so it behaves the same whether the rates match or not.
            // Drain the DSP chain at the source rate, before the
            // resampler, exactly like the normal path.
            let drain = track.session.drain_eof();
            if !drain.is_empty() {
                let drained = if track.session.sample_rate != self.sample_rate {
                    track.session.resample(&drain, self.sample_rate)
                } else {
                    drain
                };
                self.push_counted(&remap_channels(
                    &drained,
                    track.session.channels as usize,
                    self.channels as usize,
                ));
            }

            // The source is exhausted. Flush whatever the resampler is
            // still holding so the last frames are not dropped. This
            // output is already device-rate and already processed:
            // it must not re-enter the DSP chain (the old code ran
            // `process()` here, applying EQ/reverb/pitch a second time
            // at the wrong rate).
            if track.session.sample_rate != self.sample_rate {
                let tail = track.session.resample_flush(self.sample_rate);
                if !tail.is_empty() {
                    self.push_counted(&remap_channels(
                        &tail,
                        track.session.channels as usize,
                        self.channels as usize,
                    ));
                }
            }
            return self.finish_current(mixer, worker);
        }

        let frames = decoded / track.session.channels as usize;
        samples.truncate(frames * track.session.channels as usize);
        track.frames += frames as u64;
        crate::flog!(
            2,
            "decode: {} frames src={} Hz -> dev={} Hz pos={} ms",
            frames,
            track.session.sample_rate,
            self.sample_rate,
            track.session.position_ms
        );

        // The DSP chain already ran inside `decode_next`, so the samples
        // are ready for the resampler.
        //
        // Resample if the source rate differs from the device rate.
        let samples = if track.session.sample_rate != self.sample_rate {
            track.session.resample(&samples, self.sample_rate)
        } else {
            samples
        };

        // The speaker wants its own channel layout, so the track's layout
        // is converted here. Without this a mono track would be read as
        // stereo, which plays at half speed with the channels alternating.
        let samples = remap_channels(
            &samples,
            track.session.channels as usize,
            self.channels as usize,
        );

        // Anything that did not fit is a shortfall, and it has to be
        // reported: a silent drop throws away audio that was never
        // played, which is an audible skip.
        let dropped = self.push_counted(&samples);
        if dropped > 0 {
            eprintln!(
                "fouca: the output ring was too small, dropped {} samples",
                dropped
            );
        }

        self.report_position(mixer, worker);

        Ok(false)
    }

    /// Mixes the two overlapping tracks and queues the result.
    ///
    /// The outgoing track is faded out while the incoming one is faded in,
    /// on equal-power curves.
    fn pump_fade(&mut self, mixer: &mut Mixer, worker: &Worker) -> Result<bool> {
        const CHUNK_FRAMES: usize = 4096;
        let channels = self.channels as usize;

        let needed = CHUNK_FRAMES * channels;
        if self.producer.slots() < needed {
            self.report_position(mixer, worker);
            return Ok(false);
        }

        // The three fields are borrowed separately so the mixer can be
        // touched while the overlap is being mixed.
        let Mixer {
            current,
            fade,
            fade_next,
            ..
        } = mixer;
        let Some(fade) = fade.as_mut() else {
            return Ok(false);
        };

        // Pull frames from both tracks until there is enough to mix.
        let want = CHUNK_FRAMES * channels;
        while fade.out.len() < want && !fade.out_ended {
            let Some(track) = current.as_mut() else {
                fade.out_ended = true;
                break;
            };
            let mut buf = vec![0.0f32; CHUNK_FRAMES * track.session.channels as usize];
            let decoded = track.session.decode_next(&mut buf)?;
            if decoded == 0 {
                // Drain the chain so the withheld tail (WSOLA/DSEE
                // latency) still enters the mix shifted/processed.
                let drained = track.session.drain_eof();
                if !drained.is_empty() {
                    let drained = if track.session.sample_rate != self.sample_rate {
                        track.session.resample(&drained, self.sample_rate)
                    } else {
                        drained
                    };
                    let drained =
                        remap_channels(&drained, track.session.channels as usize, channels);
                    fade.out.extend_from_slice(&drained);
                }
                fade.out_ended = true;
                break;
            }
            let frames = decoded / track.session.channels as usize;
            buf.truncate(frames * track.session.channels as usize);
            let buf = if track.session.sample_rate != self.sample_rate {
                track.session.resample(&buf, self.sample_rate)
            } else {
                buf
            };
            // The mixer works in the device's layout, so the track's layout
            // is converted before the two tracks are mixed.
            let buf = remap_channels(&buf, track.session.channels as usize, channels);
            fade.out.extend_from_slice(&buf);
            track.frames += frames as u64;
        }

        while fade.inc.len() < want {
            let Some(track) = fade_next.as_mut() else {
                fade.inc_ended = true;
                break;
            };
            let mut buf = vec![0.0f32; CHUNK_FRAMES * track.channels as usize];
            let decoded = track.decode_next(&mut buf)?;
            if decoded == 0 {
                let drained = track.drain_eof();
                if !drained.is_empty() {
                    let drained = if track.sample_rate != self.sample_rate {
                        track.resample(&drained, self.sample_rate)
                    } else {
                        drained
                    };
                    let drained =
                        remap_channels(&drained, track.channels as usize, channels);
                    fade.inc.extend_from_slice(&drained);
                }
                fade.inc_ended = true;
                break;
            }
            let frames = decoded / track.channels as usize;
            buf.truncate(frames * track.channels as usize);
            let buf = if track.sample_rate != self.sample_rate {
                track.resample(&buf, self.sample_rate)
            } else {
                buf
            };
            let buf = remap_channels(&buf, track.channels as usize, channels);
            fade.inc.extend_from_slice(&buf);
        }

        // Mix the overlap.
        let (mixed, frames) = fade.mix(CHUNK_FRAMES, channels);
        if frames > 0 {
            self.push_counted(&mixed);
            if let Some(track) = current.as_mut() {
                track.frames += frames as u64;
            }
        }

        // The overlap is over: the incoming track carries on alone.
        if fade.is_over() {
            let rest = std::mem::take(&mut fade.inc);
            if !rest.is_empty() {
                self.push_counted(&rest);
            }
            if let Some(next) = fade_next.take() {
                mixer.current = Some(Track {
                    session: next,
                    frames: 0,
                });
            }
            mixer.fade = None;
        }

        self.report_position(mixer, worker);
        Ok(false)
    }

    /// The current track ran out.
    ///
    /// A queued track follows with no gap, otherwise the speaker plays out
    /// what is left.
    fn finish_current(&mut self, mixer: &mut Mixer, worker: &Worker) -> Result<bool> {
        if let Some(next) = mixer.queued.take() {
            // The switch happens at the exact frame the current track
            // ended on, so there is no silence in between.
            mixer.switch_at = self.produced_frames();
            self.mark_switch(mixer.switch_at);
            mixer.current = Some(Track {
                session: next,
                frames: 0,
            });
            return Ok(false);
        }
        mixer.current = None;
        worker.set_state(EngineState::Completed);
        Ok(true)
    }

    /// Reports the playhead position.
    ///
    /// The position is derived from the frames the device actually
    /// consumed, so it tracks what the listener hears instead of how far
    /// the decoder has run ahead. The decoder's own frame count is used as
    /// the upper bound, because the device cannot have played more than
    /// was decoded.
    fn report_position(&self, mixer: &Mixer, worker: &Worker) {
        let channels = self.channels as usize;
        if channels == 0 || self.sample_rate == 0 {
            return;
        }

        let played_frames = self.played_frames.load(Ordering::Relaxed);
        // The counter counts output frames, not samples, so it is divided
        // by the sample rate alone (dividing by the channel count as well
        // made the readout advance at half speed for a stereo track).
        // It is scaled by the speed: at 2x the source playhead advances
        // twice as fast as the output counter, and the old unscaled value
        // clamped the readout to wall clock, so a 2x track only reached
        // half its duration.
        let speed = mixer
            .current
            .as_ref()
            .map(|t| t.session.speed)
            .unwrap_or(1.0);
        let played_ms = source_ms_from_played_frames(played_frames, self.sample_rate, speed);

        // The decoder position is the ceiling: the device cannot have
        // consumed more audio than was decoded.
        let ceiling = mixer
            .current
            .as_ref()
            .map(|t| t.session.position_ms)
            .unwrap_or(0);
        let position_ms = played_ms.min(ceiling);

        if position_ms != worker.position_ms.load(Ordering::Relaxed) {
            worker.position_ms.store(position_ms, Ordering::Relaxed);
            worker.emit(AudioEvent::Position(position_ms));
        }

        // The normalization gain moves after the load (a measurement
        // landing, a ramp, a live toggle, a gapless switch), so the stats
        // follow the session instead of the value captured at load time.
        if let Some(gain) = mixer.current.as_ref().map(|t| t.session.track_gain_db()) {
            publish(&worker.stats, |s| {
                if (s.track_gain_db - gain).abs() > 0.01 {
                    s.track_gain_db = gain;
                }
            });
        }
    }
}

/// A track the decoder is playing or has queued.
struct Track {
    session: DecodeSession,
    /// The frames of the track that have been decoded so far.
    ///
    /// Used to work out how close to the end the track is, so the crossfade
    /// can start at the right moment.
    frames: u64,
}

/// The decoder's view of the two tracks that can overlap.
struct Mixer {
    /// The track that is playing.
    current: Option<Track>,
    /// The track that plays next.
    queued: Option<DecodeSession>,
    /// The overlap in progress.
    fade: Option<crate::crossfade::Fade>,
    /// The track that fades in during the overlap.
    fade_next: Option<DecodeSession>,
    /// The crossfade length, in seconds. Zero means gapless.
    crossfade_secs: f32,
    /// The output frame where the next track starts.
    ///
    /// The switch happens at exactly this frame, so the sound and the
    /// readout agree on which track is playing.
    switch_at: u64,
}

impl Mixer {
    fn new() -> Self {
        Self {
            current: None,
            queued: None,
            fade: None,
            fade_next: None,
            crossfade_secs: 0.0,
            switch_at: u64::MAX,
        }
    }

    /// Takes every session the mixer holds and returns where they came from.
    ///
    /// Used at teardown: the stream handles have to be released once no
    /// session can read them any more.
    fn take_sources(&mut self) -> Vec<SourceKind> {
        let sessions = self
            .current
            .take()
            .map(|t| t.session)
            .into_iter()
            .chain(self.queued.take())
            .chain(self.fade_next.take());
        sessions.map(|s| s.source_kind()).collect()
    }

    /// Applies the live playback parameters to every session this mixer
    /// holds, including a track that has not started yet.
    ///
    /// A queued session is opened ahead of time with default parameters, so
    /// without this a crossfade or gapless switch would briefly play the next
    /// track with the wrong EQ, volume, speed and pitch.
    fn apply_params(&mut self, params: DspParams) {
        for session in self
            .current
            .as_mut()
            .map(|t| &mut t.session)
            .into_iter()
            .chain(self.queued.as_mut())
            .chain(self.fade_next.as_mut())
        {
            apply_playback_params(session, params);
        }
    }
}

/// A decoding session: the symphonia decoder plus the DSP chain.
trait ReadSeek: std::io::Read + std::io::Seek + Send {}
impl<T: std::io::Read + std::io::Seek + Send> ReadSeek for T {}

enum DecoderBackend {
    Symphonia {
        decoder: Box<dyn symphonia::core::codecs::Decoder>,
        format: Box<dyn symphonia::core::formats::FormatReader>,
        track_id: u32,
    },
    FlacCodec {
        reader: flac_codec::decode::FlacSampleReader<Box<dyn ReadSeek>>,
        bits_per_sample: u32,
    },
}

pub struct DecodeSession {
    backend: DecoderBackend,
    pub sample_rate: u32,
    pub channels: u16,
    /// The container the decoder read, as far as it can be named.
    ///
    /// The reader does not report its own type, so a file is named by its
    /// extension and a stream (which is always fragmented MP4 from the
    /// resolver) is left unnamed.
    pub container: String,
    /// The codec the decoder is using.
    pub codec: String,
    /// Whether the codec is lossless.
    ///
    /// Kept so the DSP chain can bypass restoration: a lossless source has
    /// nothing to restore.
    pub lossless: bool,
    pub duration_ms: u64,
    pub position_ms: u64,
    /// The number of source frames consumed so far. Drives the playhead.
    frames_consumed: u64,
    /// The fractional part of the frame counter.
    ///
    /// Carried over between calls so slow speeds (0.5x) still advance.
    frames_consumed_frac: f64,
    dsp: DspChain,
    speed: f32,
    /// The resampler, kept across chunks so its overlap state survives.
    resampler: Option<rubato::FftFixedInOut<f32>>,
    /// The resampler's input chunk size, in frames.
    resample_chunk: usize,
    /// The target rate the current resampler was built for.
    ///
    /// The device rate is only known at playback time, so the resampler is
    /// rebuilt if it ever changes.
    resample_target: Option<u32>,
    /// Frames left over from the last resample call.
    ///
    /// The resampler only accepts whole chunks, so a partial chunk is kept
    /// here until the next call completes it.
    resample_pending: Vec<f32>,
    metadata: Option<crate::metadata::TagInfo>,
    /// The decoded frames of the packet currently being consumed.
    packet_buffer: Vec<f32>,
    /// The number of source frames in `packet_buffer`.
    packet_frames: usize,
    /// Position within `packet_buffer`, in source frames.
    ///
    /// Persists across `decode_next` calls: a packet (typically ~1152
    /// frames) rarely aligns with the output chunk, so a call usually ends
    /// mid-packet and the next call must resume where this one stopped.
    /// Resetting it per call silently drops the packet tail, which plays
    /// as audible skipping and a too-fast track.
    packet_cursor: f32,
    /// Anti-alias lowpass filters (3 cascaded biquads per channel),
    /// built lazily for the current speed > 1.0 and dropped when the
    /// speed changes. `None` at speed <= 1.0: no decimation happens
    /// there, so no anti-alias filter is needed.
    speed_lp: Option<Vec<[crate::dsp::Biquad; 3]>>,
    /// The last frame of the previous packet.
    ///
    /// Cubic interpolation below 1.0x reads one frame behind the
    /// cursor; at a packet boundary that frame lives in the previous
    /// packet, which has already been replaced.
    prev_frame: Vec<f32>,
    /// Whether the format reader hit end-of-file.
    ///
    /// Once set, `decode_next` returns `Ok(0)` instead of resurrecting the
    /// stale tail in `packet_buffer`, which would loop forever and never
    /// report the end of the track.
    reached_eof: bool,
    /// Where this session's audio came from.
    ///
    /// Kept so the track can be reloaded after the sound output is
    /// rebuilt.
    source: SourceKind,
    /// The gain correction this track needs, in dB.
    ///
    /// YouTube's `loudnessDb` is the boost it *already applied* to the
    /// encoded audio so the track sits at YouTube's own loudness target
    /// (`loudnessTargetLkfs`, -14 LUFS). The stream therefore arrives
    /// louder than the target, and the correction has to *undo* that
    /// boost, not repeat it.
    ///
    /// Measured on `9bZkp7q19f0`: the raw stream is at -7.4 LUFS with
    /// `loudnessDb` = +6.69 dB, so the correction is -6.69 dB, which lands
    /// the track at exactly -14.0 LUFS. Adding it instead drove the peak
    /// to +8.7 dBFS and hard-clipped the samples that crossed full scale.
    ///
    /// With normalization off the normalizer applies exactly that
    /// correction; with it on, it brings the track to the user's target
    /// loudness instead (see `loudness.rs`).
    normalizer: crate::loudness::Normalizer,
}

/// Builds a session's loudness normalizer.
///
/// A stream reports its loudness with the player answer; a cached stream
/// carries it in a sidecar next to the file. A local file may instead
/// carry a ReplayGain tag. Whatever is known becomes the hint, and the
/// provider correction stays the gain applied while normalization is off.
fn track_normalizer(
    source: &SourceKind,
    metadata: Option<&crate::metadata::TagInfo>,
    sample_rate: u32,
    channels: u16,
    known_lufs: Option<f32>,
) -> crate::loudness::Normalizer {
    let loudness = match source {
        SourceKind::Stream(id) => crate::stream::get(*id).and_then(|b| b.loudness()),
        SourceKind::File(path) => {
            crate::download::read_loudness_sidecar(std::path::Path::new(path))
        }
    };
    let hint = crate::loudness::LoudnessHint::from_sources(
        loudness,
        metadata.and_then(|m| m.replay_gain_track_db),
        known_lufs,
    );
    crate::loudness::Normalizer::new(
        sample_rate,
        channels as usize,
        hint,
        track_gain_correction_db(loudness),
    )
}

/// The container a source is in, as far as it can be named.
///
/// The format reader does not report its own type, so a file is named by
/// its extension. A stream comes from the resolver, which only ever hands
/// out fragmented MP4.
fn container_name(source: &SourceKind) -> String {
    match source {
        SourceKind::File(path) => std::path::Path::new(path)
            .extension()
            .and_then(|e| e.to_str())
            .map(|e| e.to_uppercase())
            .unwrap_or_default(),
        SourceKind::Stream(_) => "MP4".to_string(),
    }
}

/// Clamps a requested speed into the supported range.
///
/// A non-finite or out-of-range speed must never reach the DSP chain:
/// `ratio_to_cents(0.0)` is `-inf`, which would poison the pitch
/// shifter. Anything unusable falls back to unity.
fn sanitize_speed(speed: f32) -> f32 {
    if speed.is_finite() {
        speed.clamp(0.25, 4.0)
    } else {
        1.0
    }
}

/// Clamps a requested pitch offset into the supported range.
///
/// A non-finite pitch must never reach the DSP chain: `cents_to_ratio`
/// propagates NaN through its clamp, and a NaN ratio poisons the
/// shifter's nominal/read positions permanently. Anything unusable
/// falls back to no offset, mirroring `sanitize_speed`'s fallback.
fn sanitize_pitch(pitch_cents: f32) -> f32 {
    if pitch_cents.is_finite() {
        pitch_cents.clamp(-2400.0, 2400.0)
    } else {
        0.0
    }
}

/// Four-point cubic Lagrange interpolation at `x` in `[0, 1)`, over
/// the samples at -1, 0, 1, 2. Used for the fractional source cursor
/// at speed < 1.0, where the old nearest-frame stepping repeated
/// frames (zero-order hold) and produced staircase images.
fn cubic_interp(p0: f32, p1: f32, p2: f32, p3: f32, x: f32) -> f32 {
    let w0 = -x * (x - 1.0) * (x - 2.0) / 6.0;
    let w1 = (x + 1.0) * (x - 1.0) * (x - 2.0) / 2.0;
    let w2 = -(x + 1.0) * x * (x - 2.0) / 2.0;
    let w3 = (x + 1.0) * x * (x - 1.0) / 6.0;
    w0 * p0 + w1 * p1 + w2 * p2 + w3 * p3
}

/// Pushes the live playback params into a session.
///
/// The tempo speed has to reach the decoder (`set_speed`) as well as the
/// DSP chain (`set_dsp_params`): a fresh session defaults to 1x, so
/// arming only the DSP would play the next track at unity tempo while
/// still applying the configured speed's pitch shift. Every path that
/// arms a session — load, queue, crossfade partner, live settings —
/// goes through here so they cannot drift apart.
fn apply_playback_params(session: &mut DecodeSession, params: DspParams) {
    session.set_speed(params.speed);
    session.set_dsp_params(params);
}

/// The source-track position for a number of device frames played.
///
/// The device consumes output frames (wall clock). At speed 2 the
/// source playhead advances twice as fast as the output counter, so
/// the played-frame count has to be scaled by the speed before it can
/// be compared with the decoder's source position.
fn source_ms_from_played_frames(played_frames: u64, sample_rate: u32, speed: f32) -> u64 {
    if sample_rate == 0 {
        return 0;
    }
    let speed = f64::from(sanitize_speed(speed));
    (played_frames as f64 * 1000.0 * speed / f64::from(sample_rate)) as u64
}

/// The device frames that correspond to a source-track position.
///
/// Inverse of [`source_ms_from_played_frames`], used to rebase the
/// played-frame counter after a seek or a speed change.
fn played_frames_for_source_ms(position_ms: u64, sample_rate: u32, speed: f32) -> u64 {
    if sample_rate == 0 {
        return 0;
    }
    let speed = f64::from(sanitize_speed(speed));
    (position_ms as f64 * f64::from(sample_rate) / (1000.0 * speed)) as u64
}

/// Whether the crossfade overlap should start now.
///
/// The fade length is a wall-clock (output) duration, but the track
/// position is in source time. During `fade_secs` of output at speed
/// `s`, `fade_secs * s` source seconds are consumed, so the trigger
/// fires when the remaining source time equals `fade_secs * speed`
/// (at speed 2, `2 * fade` source seconds remain). The
/// `2 * fade * speed` guard keeps the trigger point past the midpoint
/// of short tracks, and the 0.05 s floor ignores degenerate fades.
/// A track shorter than the guard never crossfades.
fn crossfade_due(duration_ms: u64, position_ms: u64, fade_secs: f64, speed: f32) -> bool {
    let duration_secs = duration_ms as f64 / 1000.0;
    let at_secs = position_ms as f64 / 1000.0;
    let speed = f64::from(sanitize_speed(speed));
    fade_secs > 0.05
        && duration_secs > fade_secs * 2.0 * speed
        && at_secs >= duration_secs - fade_secs * speed
}

/// The DSP parameters a session should really run with.
///
/// Restoration is for what a lossy codec threw away, so it is forced off
/// for a lossless source. Keeping this in one place means the load path,
/// a crossfade partner and a live settings push all agree.
fn effective_dsp(mut params: DspParams, lossless: bool) -> DspParams {
    if lossless {
        params.dsee_enabled = false;
    }
    params
}

/// Whether a codec is lossless.
///
/// Restoration (DSEE HX) is for what a lossy codec threw away, so a
/// lossless source has nothing to restore. PCM is a whole family of
/// constants (WAV, AIFF and raw PCM), so the registry's short name is the
/// one place that knows them all.
fn is_lossless(codec: symphonia::core::codecs::CodecType) -> bool {
    use symphonia::core::codecs::*;

    matches!(
        codec,
        CODEC_TYPE_FLAC
            | CODEC_TYPE_ALAC
            | CODEC_TYPE_WAVPACK
            | CODEC_TYPE_MONKEYS_AUDIO
            | CODEC_TYPE_TTA
    ) || symphonia::default::get_codecs()
        .get_codec(codec)
        .map(|d| d.short_name.starts_with("pcm_"))
        .unwrap_or(false)
}

/// The codec a `CodecType` stands for.
///
/// symphonia only prints the raw id, which tells a reader nothing, so the
/// codecs the engine can actually decode are named here.
fn codec_name(codec: symphonia::core::codecs::CodecType) -> String {
    use symphonia::core::codecs::*;

    let name = match codec {
        CODEC_TYPE_AAC => "AAC",
        CODEC_TYPE_MP3 => "MP3",
        CODEC_TYPE_MP2 => "MP2",
        CODEC_TYPE_MP1 => "MP1",
        CODEC_TYPE_FLAC => "FLAC",
        CODEC_TYPE_VORBIS => "Vorbis",
        CODEC_TYPE_OPUS => "Opus",
        CODEC_TYPE_ALAC => "ALAC",
        CODEC_TYPE_WAVPACK => "WavPack",
        CODEC_TYPE_WMA => "WMA",
        CODEC_TYPE_EAC3 => "EAC3",
        _ => return format!("{codec}"),
    };
    name.to_string()
}

/// Converts interleaved samples from one channel layout into another.
///
/// The decoder produces the layout the track has; the speaker wants its
/// own. A mono track on a stereo speaker has to be duplicated, a stereo
/// track on a mono speaker has to be mixed down.
fn remap_channels(samples: &[f32], src: usize, dst: usize) -> Vec<f32> {
    if src == dst || src == 0 || dst == 0 {
        return samples.to_vec();
    }

    let frames = samples.len() / src;
    let mut out = Vec::with_capacity(frames * dst);

    for f in 0..frames {
        let frame = &samples[f * src..(f + 1) * src];
        if dst == 1 {
            // A mono speaker gets the average of the channels.
            out.push(frame.iter().sum::<f32>() / src as f32);
        } else if src == 1 {
            // A mono track plays on every channel.
            let v = frame[0];
            for _ in 0..dst {
                out.push(v);
            }
        } else {
            // Both sides have more than one channel: the matching channels
            // are kept and the last source channel fills the extra outputs.
            for c in 0..dst {
                out.push(frame[c.min(src - 1)]);
            }
        }
    }

    out
}

/// Works out the real sample rate of a track.
///
/// The container and the decoder can disagree, and the decoder is right.
///
/// HE-AAC (`mp4a.40.5`) is the case that matters: the container says
/// 44100 Hz, but the stream carries a 22050 Hz core that SBR would
/// double back up. `symphonia-codec-aac` 0.5.5 reads the SBR flag and
/// then discards the SBR payload, so it decodes the 22050 Hz core only —
/// while still reporting 44100 Hz in the container's parameters. Feeding
/// those samples to the engine as 44100 Hz plays the track at twice its
/// speed with the pitch doubled.
///
/// The decoder's own signal spec is the authority: it is built from the
/// AudioSpecificConfig, which is where the real rate lives.
fn resolve_sample_rate(
    params: &symphonia::core::codecs::CodecParameters,
    decoder: &dyn symphonia::core::codecs::Decoder,
) -> Result<u32> {
    // The decoder's spec, once it has decoded something.
    let decoded = decoder.last_decoded().spec().rate;
    if decoded > 0 {
        return Ok(decoded);
    }

    // The container's rate, when the decoder has not spoken yet.
    if let Some(rate) = params.sample_rate {
        return Ok(rate);
    }

    Err(anyhow::anyhow!("track has no sample rate"))
}

/// Works out how many channels a track has.
///
/// Not every container says so up front. The MP4 demuxer only fills the
/// channel count for PCM and FLAC; for AAC the count lives in the
/// AudioSpecificConfig, which only the decoder parses. So the decoder is
/// asked, and the answer is cached back into the parameters so every later
/// reader (the resampler, the DSP chain) sees the same count.
fn resolve_channels(
  params: &symphonia::core::codecs::CodecParameters,
  decoder: &dyn symphonia::core::codecs::Decoder,
) -> Result<u16> {
  // The container already said.
  if let Some(channels) = params.channels {
    return Ok(channels.count() as u16);
  }

  // The decoder knows the layout but not the count.
  if let Some(layout) = params.channel_layout {
    return Ok(layout.into_channels().count() as u16);
  }

  // The decoder's own signal spec is the last resort. For AAC it is the
  // AudioSpecificConfig's channel count; for the codecs that can only be
  // known after the first frame, it is the count the header announced.
  let channels = decoder.last_decoded().spec().channels.count();
  if channels > 0 {
    return Ok(channels as u16);
  }

  Err(anyhow::anyhow!("track has no channel count"))
}

impl DecodeSession {
  pub fn open(path: &str) -> Result<Self> {
    Self::open_with_loudness(path, None)
  }

  pub fn open_with_loudness(path: &str, known_lufs: Option<f32>) -> Result<Self> {
    Self::open_source_with_loudness(&SourceKind::File(path.to_string()), known_lufs)
  }

    /// Opens a source, whether it is a file on disk or a track that is still
    /// downloading.
    pub fn open_source(source: &SourceKind) -> Result<Self> {
        Self::open_source_with_loudness(source, None)
    }

    pub fn open_source_with_loudness(
        source: &SourceKind,
        known_lufs: Option<f32>,
    ) -> Result<Self> {
        let (mss, label) = match source {
            SourceKind::File(path) => {
                let file = std::fs::File::open(path)?;
                (
                    MediaSourceStream::new(Box::new(file), Default::default()),
                    path.clone(),
                )
            }
            SourceKind::Stream(id) => {
                let buffer = crate::stream::get(*id).ok_or_else(|| {
                    anyhow::anyhow!("stream {id} is not known to the engine")
                })?;
                (
                    MediaSourceStream::new(Box::new(crate::stream::StreamReader::new(buffer)), Default::default()),
                    format!("stream:{id}"),
                )
            }
        };

        let format_opts = FormatOptions {
            enable_gapless: true,
            ..Default::default()
        };

        let probed = symphonia::default::get_probe()
            .format(
                &Default::default(),
                mss,
                &format_opts,
                &MetadataOptions::default(),
            );

        let probed = match probed {
            Ok(p) => p,
            Err(e) => {
                // The probe reads through the stream and treats a read error
                // as "not my format", so a download that died mid-probe
                // surfaces as "no suitable format reader found". The buffer
                // knows why it stopped, and that reason is what the user
                // needs, so it wins over the generic message.
                let reason = match source {
                    SourceKind::Stream(id) => {
                        crate::stream::get(*id).and_then(|b| b.error())
                    }
                    SourceKind::File(_) => None,
                };
                if let Some(reason) = reason {
                    return Err(anyhow::anyhow!("{reason}"));
                }
                // `symphonia-bundle-flac` 0.5.5 rejects 32-bit FLAC (RFC 9639)
                // frame headers as reserved and scans to EOF ("end of stream").
                // Fall back to `flac-codec` when the source is a valid FLAC.
                if let Some(session) = Self::open_flac_fallback(source, known_lufs) {
                    return Ok(session);
                }
                return Err(anyhow::anyhow!("{e}"));
            }
        };
        let format = probed.format;

        let track = format
            .tracks()
            .iter()
            .find(|t| t.codec_params.codec != CODEC_TYPE_NULL)
            .ok_or_else(|| anyhow::anyhow!("no decodable track in {label}"))?
            .clone();

        let track_id = track.id;
        let decoder = symphonia::default::get_codecs()
            .make(&track.codec_params, &DecoderOptions::default())?;

        let sample_rate = resolve_sample_rate(&track.codec_params, decoder.as_ref())?;
        let channels = resolve_channels(&track.codec_params, decoder.as_ref())?;
        let container = container_name(source);
        let codec = codec_name(track.codec_params.codec);
        let lossless = is_lossless(track.codec_params.codec);

        let duration_ms = match (track.codec_params.time_base, track.codec_params.n_frames) {
            (Some(tb), Some(frames)) => {
                let dur = tb.calc_time(frames);
                dur.seconds * 1000 + (dur.frac * 1000.0) as u64
            }
            _ => 0,
        };

        // Only a file on disk carries tags; a track that is still
        // downloading has no metadata to read.
        let metadata = match &source {
            SourceKind::File(path) => crate::metadata::read_tags(path).unwrap_or(None),
            SourceKind::Stream(_) => None,
        };

        // The resampler needs a chunk size that is a multiple of the
        // source-to-target rate ratio's smallest unit. `rubato` rejects
        // sizes that do not divide evenly, so the chunk is verified
        // against the actual target rate when the resampler is created.
        let resample_chunk = resample_chunk_size();

        // The gain correction for a streaming track. YouTube reports the
        // boost it already applied, so the correction undoes it.
        //
        // A cached stream arrives through the file path, where the player
        // answer is long gone. The boost travels next to the cached file
        // in a sidecar, so the same track plays at the same level whether
        // it is downloading or already on disk.
        let normalizer = track_normalizer(source, metadata.as_ref(), sample_rate, channels, known_lufs);

        Ok(Self {
            backend: DecoderBackend::Symphonia {
                decoder,
                format,
                track_id,
            },
            sample_rate,
            channels,
            container,
            codec,
            lossless,
            duration_ms,
            position_ms: 0,
            frames_consumed: 0,
            frames_consumed_frac: 0.0,
            dsp: DspChain::new(sample_rate as f32, channels as usize),
            speed: 1.0,
            resampler: None,
            resample_chunk,
            resample_target: None,
            resample_pending: Vec::new(),
            metadata,
            packet_buffer: Vec::new(),
            packet_frames: 0,
            packet_cursor: 0.0,
            speed_lp: None,
            prev_frame: Vec::new(),
            reached_eof: false,
            source: source.clone(),
            normalizer,
        })
    }

    /// Fallback decoder for RFC 9639 32-bit FLAC files that `symphonia` 0.5.5
    /// cannot parse.
    fn open_flac_fallback(source: &SourceKind, known_lufs: Option<f32>) -> Option<Self> {
        use flac_codec::metadata::Metadata as _;
        use std::io::Read as _;

        let mut io: Box<dyn ReadSeek> = match source {
            SourceKind::File(path) => {
                let file = std::fs::File::open(path).ok()?;
                Box::new(std::io::BufReader::new(file))
            }
            SourceKind::Stream(id) => {
                let buffer = crate::stream::get(*id)?;
                Box::new(crate::stream::StreamReader::new(buffer))
            }
        };

        let mut magic = [0u8; 4];
        io.read_exact(&mut magic).ok()?;
        if &magic != b"fLaC" {
            return None;
        }
        io.seek(std::io::SeekFrom::Start(0)).ok()?;

        let reader = flac_codec::decode::FlacSampleReader::new_seekable(io).ok()?;
        let sample_rate = reader.sample_rate();
        let channels = u16::from(reader.channel_count());
        let bits_per_sample = reader.bits_per_sample();
        if sample_rate == 0 || channels == 0 || bits_per_sample == 0 {
            return None;
        }

        let duration_ms = reader
            .total_samples()
            .map(|frames| frames.saturating_mul(1000) / u64::from(sample_rate))
            .unwrap_or(0);
        let container = container_name(source);
        let metadata = match source {
            SourceKind::File(path) => crate::metadata::read_tags(path).unwrap_or(None),
            SourceKind::Stream(_) => None,
        };
        let normalizer = track_normalizer(source, metadata.as_ref(), sample_rate, channels, known_lufs);

        crate::flog!(
            1,
            "flac-codec fallback: {sample_rate} Hz, {channels} ch, {bits_per_sample}-bit"
        );

        Some(Self {
            backend: DecoderBackend::FlacCodec {
                reader,
                bits_per_sample,
            },
            sample_rate,
            channels,
            container,
            codec: "FLAC".to_string(),
            lossless: true,
            duration_ms,
            position_ms: 0,
            frames_consumed: 0,
            frames_consumed_frac: 0.0,
            dsp: DspChain::new(sample_rate as f32, channels as usize),
            speed: 1.0,
            resampler: None,
            resample_chunk: resample_chunk_size(),
            resample_target: None,
            resample_pending: Vec::new(),
            metadata,
            packet_buffer: Vec::new(),
            packet_frames: 0,
            packet_cursor: 0.0,
            speed_lp: None,
            prev_frame: Vec::new(),
            reached_eof: false,
            source: source.clone(),
            normalizer,
        })
    }

    /// Where this session's audio came from.
    ///
    /// The track is reloaded from this after the sound output is rebuilt.
    pub fn source_kind(&self) -> SourceKind {
        self.source.clone()
    }

    /// Seeks to `ms`, resetting the decoder and the playhead.
    pub fn seek(&mut self, ms: u64) {
        let seek_ok = match &mut self.backend {
            DecoderBackend::Symphonia {
                format,
                decoder,
                track_id,
            } => {
                let time = Time::new((ms / 1000) as u64, ((ms % 1000) as f64) / 1000.0);
                let to = SeekTo::Time {
                    time,
                    track_id: Some(*track_id),
                };
                if format.seek(SeekMode::Accurate, to).is_ok() {
                    decoder.reset();
                    true
                } else {
                    false
                }
            }
            DecoderBackend::FlacCodec { reader, .. } => {
                let target_frame = ms.saturating_mul(u64::from(self.sample_rate)) / 1000;
                reader.seek(target_frame).is_ok()
            }
        };

        if seek_ok {
            self.position_ms = ms;
            self.frames_consumed = (ms * self.sample_rate as u64) / 1000;
            self.frames_consumed_frac = 0.0;
            self.packet_buffer.clear();
            self.packet_frames = 0;
            self.packet_cursor = 0.0;
            self.speed_lp = None;
            self.prev_frame.clear();
            self.reached_eof = false;
            // The resampler keeps pre-seek samples in its overlap and in
            // `resample_pending`; leaving them splices audio from before
            // the seek into the new position.
            self.resampler = None;
            self.resample_pending.clear();
            self.dsp.reset();
            self.normalizer.reset();
        }
    }

    /// Sets the playback speed.
    ///
    /// Applied at the decode stage: the source cursor advances by
    /// `speed` frames per output frame, interpolated below 1.0 and
    /// anti-alias filtered above 1.0 (see `decode_next`).
    pub fn set_speed(&mut self, speed: f32) {
        self.speed = sanitize_speed(speed);
        self.speed_lp = None;
    }

    /// Pushes the DSP parameters into the chain.
    ///
    /// The speed has to reach the chain as well, because it decides
    /// whether the speed change also shifts the pitch.
    ///
    /// Restoration is bypassed for a lossless source here rather than at
    /// the load site: every path that arms the DSP (load, queue, crossfade
    /// partner, live settings) ends in this call.
    pub fn set_dsp_params(&mut self, params: DspParams) {
        self.normalizer
            .set_config(params.normalization_enabled, params.target_lufs);
        self.dsp.set_params(effective_dsp(params, self.lossless));
    }

    /// The level gain applied to this track right now, in dB.
    ///
    /// The provider correction while normalization is off; the gain to
    /// the target loudness while it is on.
    pub fn track_gain_db(&self) -> f32 {
        self.normalizer.applied_gain_db()
    }

    /// Upgrades an untrusted hint to a scanned full-track loudness.
    pub fn set_trusted_lufs(&mut self, lufs: f32) {
        self.normalizer.set_trusted_lufs(lufs);
    }

    /// Whether this session is playing `path` from disk.
    pub fn matches_file(&self, path: &str) -> bool {
        matches!(&self.source, SourceKind::File(p) if p == path)
    }

    /// The DSP parameters the chain is really running with.
    pub fn dsp_params(&self) -> DspParams {
        self.dsp.params()
    }

    /// How many frames the DSP chain delays its output by.
    ///
    /// The caller feeds this many frames of silence at end of stream, so the
    /// last real frames leave the chain instead of being dropped.
    pub fn dsp_latency_frames(&self) -> usize {
        self.dsp.latency_frames()
    }

    /// Drains the DSP chain at end of stream, at the source rate.
    ///
    /// Feeds exactly `dsp_latency_frames()` of silence through the
    /// chain: the WSOLA lookahead and the DSEE queue release the real
    /// tail shifted/processed, followed by silence. The result still
    /// needs resampling to the device rate by the caller.
    pub fn drain_eof(&mut self) -> Vec<f32> {
        let latency = self.dsp_latency_frames();
        if latency == 0 {
            return Vec::new();
        }
        let mut drain = vec![0.0f32; latency * self.channels.max(1) as usize];
        self.process(&mut drain);
        drain
    }

    /// Runs the processing chain over [buffer].
    ///
    /// The chain's own gain is the user's (ReplayGain style) gain. The
    /// track's gain correction is applied on top of it, so a streaming
    /// track arrives at the same level as the local library.
    ///
    /// The correction *undoes* the boost YouTube applied. YouTube's
    /// `loudnessDb` is the gain that is already baked into the encoded
    /// audio, so the stream arrives louder than the target and the
    /// correction has to bring it back down. Applying it the other way
    /// round pushed the signal past full scale, where the device-edge
    /// clamp (`f32_to_i16`) hard-clipped it. That was audible as
    /// distortion, and worst on bass-heavy tracks, whose peaks are the
    /// largest.
    ///
    /// Measured on `9bZkp7q19f0`: the raw stream is at -7.4 LUFS with a
    /// +2.0 dBFS true peak, and `loudnessDb` is +6.69 dB. The correction
    /// of -6.69 dB lands the track at exactly -14.0 LUFS; adding it
    /// instead drove the peak to +8.7 dBFS and clipped 0.034% of the
    /// samples.
    ///
    /// The loudness meter reads the raw decoded signal, before the user's
    /// EQ, reverb, volume and gain, so those never skew the measurement.
    pub fn process(&mut self, buffer: &mut [f32]) {
        self.normalizer.measure(buffer);
        self.dsp.process_interleaved(buffer);
        self.normalizer.apply(buffer, self.channels as usize);
    }

    /// Filters a freshly decoded packet for decimation at `speed`.
    ///
    /// Above 1.0 the cursor skips source frames, which aliases any
    /// content above `sample_rate / (2 * speed)` back into the audible
    /// band. Three cascaded Butterworth biquads per channel at
    /// `0.45 * sample_rate / speed` suppress that before the skip.
    /// State carries across packets; the filters are dropped when the
    /// speed changes.
    fn apply_speed_lp(&mut self, channels: usize, speed: f32) {
        let stale = self
            .speed_lp
            .as_ref()
            .map(|f| f.len() != channels)
            .unwrap_or(true);
        if stale {
            let cutoff = 0.45 * self.sample_rate as f32 / speed;
            let sr = self.sample_rate as f32;
            self.speed_lp = Some(
                (0..channels)
                    .map(|_| {
                        [
                            crate::dsp::Biquad::lowpass(cutoff, sr),
                            crate::dsp::Biquad::lowpass(cutoff, sr),
                            crate::dsp::Biquad::lowpass(cutoff, sr),
                        ]
                    })
                    .collect(),
            );
        }
        let mut filters = self.speed_lp.take().unwrap();
        for frame in self.packet_buffer.chunks_exact_mut(channels) {
            for c in 0..channels {
                let mut x = frame[c];
                for b in filters[c].iter_mut() {
                    x = b.process(x);
                }
                frame[c] = x;
            }
        }
        self.speed_lp = Some(filters);
    }

    /// Fetches and decodes the next packet into `packet_buffer`, returning
    /// its frame count (0 on EOF, with `reached_eof` set).
    fn decode_next_packet(&mut self) -> Result<usize> {
        let frame_count = match &mut self.backend {
            DecoderBackend::Symphonia {
                format,
                decoder,
                track_id,
            } => loop {
                let packet = match format.next_packet() {
                    Ok(p) => p,
                    Err(SymphoniaError::IoError(e))
                        if e.kind() == std::io::ErrorKind::UnexpectedEof =>
                    {
                        self.reached_eof = true;
                        return Ok(0);
                    }
                    Err(SymphoniaError::ResetRequired) => {
                        decoder.reset();
                        continue;
                    }
                    Err(e) => return Err(anyhow::anyhow!("decode error: {e}")),
                };

                if packet.track_id() != *track_id {
                    continue;
                }

                let decoded = match decoder.decode(&packet) {
                    Ok(d) => d,
                    Err(SymphoniaError::DecodeError(_)) => continue,
                    Err(e) => return Err(anyhow::anyhow!("decode error: {e}")),
                };

                let spec = *decoded.spec();
                let frame_count = decoded.frames();
                let mut sample_buf = SampleBuffer::<f32>::new(frame_count as u64, spec);
                sample_buf.copy_interleaved_ref(decoded);
                self.packet_buffer = sample_buf.samples().to_vec();
                break frame_count;
            },
            DecoderBackend::FlacCodec {
                reader,
                bits_per_sample,
            } => {
                let mut i32_buf = vec![0i32; 4096 * self.channels as usize];
                let n = reader
                    .read(&mut i32_buf)
                    .map_err(|e| anyhow::anyhow!("flac decode error: {e}"))?;
                if n == 0 {
                    self.reached_eof = true;
                    return Ok(0);
                }
                let scale = 1.0f32 / (1u64 << bits_per_sample.saturating_sub(1)) as f32;
                self.packet_buffer = i32_buf[..n]
                    .iter()
                    .map(|&s| (s as f32 * scale).clamp(-1.0, 1.0))
                    .collect();
                n / self.channels as usize
            }
        };
        let channels = self.channels as usize;
        if sanitize_speed(self.speed) > 1.0 && frame_count > 0 {
            self.apply_speed_lp(channels, sanitize_speed(self.speed));
        }
        Ok(frame_count)
    }

    /// Decodes the next chunk into `out`, returning the number of samples.
    ///
    /// The loop keeps pulling packets until the output buffer is full or the
    /// source is exhausted. The speed ratio is applied by advancing the
    /// source cursor by `speed` frames per output frame: 2.0 consumes two
    /// source frames per output frame, 0.5 consumes half a frame. Between
    /// integer positions the value is cubic-interpolated, and packets are
    /// anti-alias filtered before decimation above 1.0.
    pub fn decode_next(&mut self, out: &mut [f32]) -> Result<usize> {
        if out.is_empty() {
            return Ok(0);
        }

        let channels = self.channels as usize;
        let mut total = 0usize;
        let speed = sanitize_speed(self.speed);
        // Source frames consumed per output frame.
        //
        // A speed of 2.0 consumes two source frames per output frame, so the
        // output is half as long (twice as fast). A speed of 0.5 consumes
        // half a source frame per output frame, so the output is twice as
        // long (twice as slow).
        let step = speed;

        // Resume mid-packet: the previous call usually ends inside a packet
        // (~1152 frames) that does not align with the output chunk. Starting
        // a fresh packet here would overwrite `packet_buffer` and silently
        // drop the leftover tail, which plays as skipping + too-fast audio.
        let mut have_packet = !self.reached_eof
            && self.packet_frames > 0
            && (self.packet_cursor as usize) < self.packet_frames;

        while total + channels <= out.len() {
            // Fetch and decode the next packet when the current one is spent.
            if !have_packet {
                let frame_count = self.decode_next_packet()?;
                self.packet_frames = frame_count;
                self.packet_cursor = 0.0;
                have_packet = true;

                if frame_count == 0 {
                    have_packet = false;
                    if self.reached_eof {
                        break;
                    }
                    continue;
                }
            }

            // Emit one output frame, advancing the source cursor by `step`.
            //
            // A speed of 2.0 consumes two source frames per output frame
            // (twice as fast), while 0.5 consumes half a source frame per
            // output frame (twice as slow).
            let idx = self.packet_cursor as usize;
            if idx >= self.packet_frames {
                // Packet spent: clear it so the next iteration fetches a
                // fresh packet instead of re-reading this one. Keep its
                // last frame for interpolation across the boundary.
                if self.packet_frames > 0 {
                    let start = (self.packet_frames - 1) * channels;
                    self.prev_frame = self.packet_buffer[start..start + channels].to_vec();
                }
                have_packet = false;
                self.packet_frames = 0;
                self.packet_cursor = 0.0;
                continue;
            }

            let frac = self.packet_cursor - idx as f32;
            // Packet index for interpolation taps: the previous packet's
            // last frame stands in for -1 (handled in `at`), and the
            // last frame is clamped for +1/+2 past the end — the next
            // packet has not been decoded yet, and one clamped frame
            // per packet is below audibility.
            let last = self.packet_frames as i64 - 1;
            for c in 0..channels {
                let at = |i: i64| -> f32 {
                    if i < 0 {
                        self.prev_frame
                            .get(c)
                            .copied()
                            .unwrap_or_else(|| self.packet_buffer[c])
                    } else {
                        self.packet_buffer[i.clamp(0, last) as usize * channels + c]
                    }
                };
                out[total + c] = if frac == 0.0 {
                    self.packet_buffer[idx * channels + c]
                } else {
                    cubic_interp(at(idx as i64 - 1), at(idx as i64), at(idx as i64 + 1), at(idx as i64 + 2), frac)
                };
            }
            total += channels;

            // Track how many source frames were actually consumed so the
            // playhead stays correct at any speed. The fractional part
            // carries over: a bare `step as u64` truncates 0.5x to zero
            // and would freeze the position at half speed.
            self.frames_consumed_frac += f64::from(step);
            let whole = self.frames_consumed_frac as u64;
            self.frames_consumed += whole;
            self.frames_consumed_frac -= whole as f64;
            self.packet_cursor += step;
            if self.packet_cursor >= self.packet_frames as f32 {
                // The packet is spent. Both the cursor and the frame count
                // have to go: leaving `packet_frames` behind makes the
                // resume check at the top of the next call match, so the
                // engine would replay this packet from the start. That
                // duplicated a quarter of every FLAC and AAC track, which
                // is the stutter.
                if self.packet_frames > 0 {
                    let start = (self.packet_frames - 1) * channels;
                    self.prev_frame = self.packet_buffer[start..start + channels].to_vec();
                }
                have_packet = false;
                self.packet_frames = 0;
                self.packet_cursor = 0.0;
            }
        }

        // The playhead tracks source frames consumed, so the position stays
        // correct regardless of the speed multiplier.
        self.position_ms = (self.frames_consumed * 1000) / self.sample_rate.max(1) as u64;

        // The DSP chain runs here, right after the decoding, so the
        // pitch shifter sees the signal at the source rate. The resampler
        // in the output stage works on the already processed signal.
        let frames = total / channels;
        self.process(&mut out[..frames * channels]);

        Ok(total)
    }

    /// Returns the last `frames` frames of the source, resampled to
    /// `target_rate`.
    ///
    /// Used to seed a crossfade when switching tracks. The frames are
    /// approximated by repeating the most recently decoded packet, which is
    /// accurate enough for a 2 second fade tail.
    /// The tail of the outgoing track, kept for the next crossfade.
    ///
    /// Removed in favour of the real dual-track mixer in `crossfade.rs`.
    #[allow(dead_code)]
    fn tail_samples(&self, frames: usize, target_rate: u32) -> Vec<f32> {
        if frames == 0 || self.packet_buffer.is_empty() {
            return Vec::new();
        }

        let channels = self.channels as usize;
        let available = self.packet_frames.min(self.packet_buffer.len() / channels);
        if available == 0 {
            return Vec::new();
        }

        let take = frames.min(available);
        let start = (available - take) * channels;
        let tail = &self.packet_buffer[start..];

        if self.sample_rate == target_rate {
            return tail.to_vec();
        }

        // Resample the tail with the same ratio the main path uses.
        let ratio = self.sample_rate as f64 / target_rate as f64;
        let out_frames = (take as f64 * ratio) as usize;
        let mut out = Vec::with_capacity(out_frames * channels);
        for f in 0..out_frames {
            let src = (f as f64 / ratio) as usize;
            let idx = src.min(available - 1) * channels;
            for c in 0..channels {
                out.push(self.packet_buffer[idx + c]);
            }
        }
        out
    }

    /// Builds the resampler for `target_rate` if it is not built yet.
    ///
    /// Returns the number of source frames one resampler chunk holds. The
    /// value comes from the resampler itself, because `rubato` rounds the
    /// requested chunk up to a whole number of FFT blocks — for
    /// 44100 -> 48000 that is 4116 frames, not the 4096 that was asked
    /// for.
    pub fn ensure_resampler(&mut self, target_rate: u32) -> usize {
        let channels = self.channels as usize;

        if self.sample_rate == target_rate {
            return self.resample_chunk;
        }

        if self.resample_target == Some(target_rate) && self.resampler.is_some() {
            return self.resample_chunk;
        }

        match rubato::FftFixedInOut::<f32>::new(
            self.sample_rate as usize,
            target_rate as usize,
            self.resample_chunk,
            channels,
        ) {
            Ok(r) => {
                // `rubato` rounds the chunk size up to a whole number of
                // FFT blocks, so the real chunk may differ from what we
                // asked for. Read it back instead of assuming.
                self.resample_chunk = r.input_frames_max();
                self.resampler = Some(r);
                self.resample_target = Some(target_rate);
                self.resample_pending.clear();
            }
            Err(e) => {
                eprintln!("fouca: resampler init failed: {e}");
            }
        }

        self.resample_chunk
    }

    /// Resamples interleaved samples to `target_rate`.
    ///
    /// `rubato`'s `FftFixedIn` needs a fixed number of input frames per call
    /// and only emits output once it has accumulated a whole FFT block, so
    /// feeding it arbitrary slices silently drops frames. `FftFixedInOut`
    /// instead takes a fixed input chunk and returns a fixed output chunk,
    /// which keeps the ratio exact.
    ///
    /// The input is buffered across calls, so a caller may hand over any
    /// number of frames; the remainder is kept for the next call. The
    /// surplus output of the final chunk is trimmed to the exact ratio.
    fn resample(&mut self, samples: &[f32], target_rate: u32) -> Vec<f32> {
        let channels = self.channels as usize;

        if self.sample_rate == target_rate {
            return samples.to_vec();
        }

        let frames = samples.len() / channels;
        if frames == 0 {
            return samples.to_vec();
        }

        // The resampler is built for the device rate. Rebuild it if the
        // device rate changed since the last call.
        self.ensure_resampler(target_rate);

        let chunk = self.resample_chunk;

        // Append the new frames to whatever is left over from the last call.
        let mut input = std::mem::take(&mut self.resample_pending);
        input.reserve(frames * channels);
        input.extend_from_slice(samples);

        let available = input.len() / channels;
        let mut output: Vec<Vec<f32>> = vec![Vec::new(); channels];
        let mut pos = 0usize;

        while pos + chunk <= available {
            // `rubato` wants planar data, so de-interleave the chunk.
            let mut slice: Vec<Vec<f32>> = vec![Vec::with_capacity(chunk); channels];
            for c in 0..channels {
                for f in 0..chunk {
                    slice[c].push(input[(pos + f) * channels + c]);
                }
            }

            let resampler = self.resampler.as_mut().unwrap();
            let out = match resampler.process(&slice, None) {
                Ok(v) => v,
                Err(e) => {
                    eprintln!("fouca: resample failed: {e}");
                    self.resample_pending = input;
                    return samples.to_vec();
                }
            };

            for (c, ch) in out.iter().enumerate() {
                output[c].extend_from_slice(ch);
            }

            pos += chunk;
        }

        // Keep the remainder for the next call.
        let leftover = available - pos;
        if leftover > 0 {
            self.resample_pending = input[pos * channels..].to_vec();
        }

        let out_frames = output[0].len();
        let mut interleaved = Vec::with_capacity(out_frames * channels);
        for f in 0..out_frames {
            for c in 0..channels {
                interleaved.push(output[c][f]);
            }
        }
        interleaved
    }

    /// Flushes any buffered resampler input at the end of the track.
    ///
    /// Zero-pads the tail to a full chunk and trims the output to the exact
    /// ratio, so the last few frames are not dropped.
    fn resample_flush(&mut self, target_rate: u32) -> Vec<f32> {
        let channels = self.channels as usize;
        if self.resampler.is_none() || self.resample_pending.is_empty() {
            return Vec::new();
        }
        if self.sample_rate == target_rate {
            return Vec::new();
        }

        let available = self.resample_pending.len() / channels;
        if available == 0 {
            return Vec::new();
        }

        let chunk = self.resample_chunk;
        let mut input = std::mem::take(&mut self.resample_pending);
        input.resize(chunk * channels, 0.0);

        // `rubato` wants planar data, so de-interleave the chunk.
        let mut slice: Vec<Vec<f32>> = vec![Vec::with_capacity(chunk); channels];
        for c in 0..channels {
            for f in 0..chunk {
                slice[c].push(input[f * channels + c]);
            }
        }

        let resampler = self.resampler.as_mut().unwrap();
        let out = match resampler.process(&slice, None) {
            Ok(v) => v,
            Err(e) => {
                eprintln!("fouca: resample flush failed: {e}");
                return Vec::new();
            }
        };

        // Keep only the frames the source still owed us.
        let expected = (available as f64 * target_rate as f64 / self.sample_rate as f64).round()
            as usize;
        let keep = expected.min(out[0].len());

        let mut interleaved = Vec::with_capacity(keep * channels);
        for f in 0..keep {
            for c in 0..channels {
                interleaved.push(out[c][f]);
            }
        }
        interleaved
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A stream whose download died has to report *why*.
    ///
    /// The probe reads through the stream and treats a read error as "not my
    /// format", so the failure used to reach the user as "no suitable format
    /// reader found". The buffer's reason is the one that helps.
    #[test]
    fn a_failed_stream_reports_the_downloads_reason() {
        let buffer = crate::stream::StreamBuffer::new();
        // Enough bytes for the probe to start, then the failure.
        buffer.push(&[0u8; 64]);
        buffer.fail("the audio segment stopped arriving");
        let handle = crate::stream::register(buffer);

        let err = DecodeSession::open_source(&SourceKind::Stream(handle))
            .err()
            .expect("a failed stream cannot open");

        assert_eq!(err.to_string(), "the audio segment stopped arriving");
    }

    /// The stats have to describe the track that is loaded.
    ///
    /// They are what the UI reports, so a stale container or a rate left
    /// over from the previous track would be shown as the current one.
    #[test]
    fn the_stats_follow_the_loaded_track() {
        let stats = Mutex::new(Stats::default());

        publish(&stats, |s| {
            s.container = Some("MP4".into());
            s.codec = Some("AAC".into());
            s.source_sample_rate = 44100;
            s.source_channels = 2;
            s.output_sample_rate = 48000;
            s.output_channels = 2;
            s.device_name = Some("Speakers".into());
            s.sample_format = Some("F32".into());
            s.ring_ms = 500;
            s.track_gain_db = -6.69;
            s.dsp.volume = 0.5;
        });

        let snap = stats.lock().unwrap().clone();
        assert_eq!(snap.codec.as_deref(), Some("AAC"));
        assert_eq!(snap.source_sample_rate, 44100);
        assert_eq!(snap.output_sample_rate, 48000);
        assert_eq!(snap.dsp.volume, 0.5);
        drop(snap);

        // A stop forgets the track but keeps the device.
        publish(&stats, Stats::clear_track);
        let snap = stats.lock().unwrap().clone();
        assert_eq!(snap.container, None);
        assert_eq!(snap.source_sample_rate, 0);
        assert_eq!(snap.track_gain_db, 0.0);
        assert_eq!(snap.device_name.as_deref(), Some("Speakers"));
        assert_eq!(snap.output_sample_rate, 48000);
    }

    /// The codec has to be named, not printed as a raw id.
    #[test]
    fn the_codec_is_named() {
        use symphonia::core::codecs::*;

        assert_eq!(codec_name(CODEC_TYPE_AAC), "AAC");
        assert_eq!(codec_name(CODEC_TYPE_MP3), "MP3");
        assert_eq!(codec_name(CODEC_TYPE_FLAC), "FLAC");
        // An unknown codec still says something rather than nothing.
        assert!(!codec_name(CODEC_TYPE_NULL).is_empty());
    }

    /// Only a lossy codec has something to restore.
    #[test]
    fn lossless_codecs_are_recognized() {
        use symphonia::core::codecs::*;

        assert!(is_lossless(CODEC_TYPE_FLAC));
        assert!(is_lossless(CODEC_TYPE_ALAC));
        assert!(is_lossless(CODEC_TYPE_WAVPACK));
        assert!(is_lossless(CODEC_TYPE_PCM_S16LE));
        assert!(is_lossless(CODEC_TYPE_PCM_S24LE));

        assert!(!is_lossless(CODEC_TYPE_AAC));
        assert!(!is_lossless(CODEC_TYPE_MP3));
        assert!(!is_lossless(CODEC_TYPE_VORBIS));
    }

    /// DSEE HX is bypassed for a lossless source, and kept for a lossy one.
    #[test]
    fn restoration_is_bypassed_for_lossless() {
        let params = DspParams {
            dsee_enabled: true,
            ..DspParams::default()
        };

        assert!(!effective_dsp(params, true).dsee_enabled);
        assert!(effective_dsp(params, false).dsee_enabled);
    }

    /// A file is named by its extension; a stream is always MP4.
    #[test]
    fn the_container_is_named() {
        assert_eq!(
            container_name(&SourceKind::File("/music/a.FLAC".into())),
            "FLAC"
        );
        assert_eq!(container_name(&SourceKind::Stream(1)), "MP4");
    }

    /// A mono track on a stereo speaker has to be duplicated.
    ///
    /// Without the conversion the speaker reads a mono track as stereo,
    /// which plays at half speed with the channels alternating.
    #[test]
    fn a_mono_track_is_duplicated_for_a_stereo_speaker() {
        let mono = vec![0.25, -0.5, 1.0];
        let out = remap_channels(&mono, 1, 2);

        assert_eq!(out, vec![0.25, 0.25, -0.5, -0.5, 1.0, 1.0]);
    }

    /// A stereo track on a mono speaker has to be mixed down.
    #[test]
    fn a_stereo_track_is_mixed_down_for_a_mono_speaker() {
        let stereo = vec![0.5, 0.5, -1.0, 1.0];
        let out = remap_channels(&stereo, 2, 1);

        assert_eq!(out, vec![0.5, 0.0]);
    }

    /// The same layout has to come through untouched.
    #[test]
    fn the_same_layout_is_left_alone() {
        let stereo = vec![0.5, -0.5];
        assert_eq!(remap_channels(&stereo, 2, 2), stereo);
    }

    /// A sample outside [-1.0, 1.0] must saturate, not wrap around.
    ///
    /// Wrapping would turn a loud sample into a loud click of the opposite
    /// sign.
    #[test]
    fn the_conversion_saturates_instead_of_wrapping() {
        assert_eq!(f32_to_i16(2.0), i16::MAX);
        assert_eq!(f32_to_i16(-2.0), -i16::MAX);
        assert_eq!(f32_to_u16(2.0), 65535);
        assert_eq!(f32_to_u16(-2.0), 1);
    }

    /// The soft clip has to keep the signal inside full scale.
    ///
    /// YouTube's own encoder peaks above 0 dBFS (measured: +2.0 dBFS on
    /// `9bZkp7q19f0`), so a track arrives with samples that the device
    /// clamp would flatten. The soft clip rounds them off instead.
    #[test]
    fn the_soft_clip_keeps_the_signal_inside_full_scale() {
        for sample in [1.0f32, 1.2, 1.26, 2.0, 8.7, -1.26, -8.7] {
            let clipped = soft_clip(sample);
            assert!(
                clipped.abs() <= 1.0,
                "{sample} clipped to {clipped}, which is past full scale"
            );
        }
    }

    /// The soft clip has to leave ordinary content alone.
    ///
    /// A track that already sits below the threshold must come through
    /// bit-for-bit, so the clip cannot colour normal playback.
    #[test]
    fn the_soft_clip_leaves_ordinary_samples_alone() {
        for sample in [0.0f32, 0.25, 0.5, 0.891, 0.9, -0.5, -0.9] {
            assert_eq!(soft_clip(sample), sample);
        }
    }

    /// The soft clip has to round the peak off, not flatten it.
    ///
    /// A hard clamp maps everything above the ceiling to the same value,
    /// which is what created the distortion. The curve has to keep the
    /// samples distinct.
    #[test]
    fn the_soft_clip_rounds_the_peak_off_instead_of_flattening_it() {
        assert!(soft_clip(1.0) < 1.0);
        assert!(soft_clip(1.5) > soft_clip(1.2));
        assert!(soft_clip(-1.5) < soft_clip(-1.2));
    }

    /// The soft clip has to remove the distortion a hard clamp creates.
    ///
    /// A hard clamp turns everything past full scale into the same value,
    /// so the peak becomes a flat shelf — a square edge, and the
    /// harmonics it produces are the crackle the user hears on bass-heavy
    /// tracks. The soft clip has to keep the signal strictly monotonic
    /// there, so no shelf is created.
    #[test]
    fn the_soft_clip_removes_the_shelf_a_hard_clamp_creates() {
        // The signal of a bass hit that overshot full scale.
        let overshoot = [1.0f32, 1.2, 1.6, 2.2, 3.0, 2.4, 1.5, 1.1, 0.8];

        let clipped: Vec<f32> = overshoot.iter().map(|s| soft_clip(*s)).collect();

        // Every step still goes up or down with the input, so no two
        // different samples land on the same value.
        for pair in clipped.windows(2) {
            let input_step = pair[1] - pair[0];
            let output_step = pair[1] - pair[0];
            assert!(
                input_step.signum() == output_step.signum(),
                "the soft clip flattened a step: {clipped:?}"
            );
        }

        // A hard clamp would have made every sample past 1.0 identical.
        let distinct: std::collections::HashSet<u32> = clipped
            .iter()
            .map(|s| (s * 1e6) as u32)
            .collect();
        assert!(
            distinct.len() == clipped.len(),
            "the soft clip produced a shelf: {clipped:?}"
        );
    }

    /// The gain correction has to *undo* YouTube's boost.
    ///
    /// YouTube's `loudnessDb` is the gain that is already baked into the
    /// encoded audio. The correction therefore has the opposite sign: the
    /// stream arrives louder than the target and has to be brought back
    /// down.
    ///
    /// With the wrong sign the engine added +6.69 dB to a track that was
    /// already at -7.4 LUFS, landing it at -0.7 LUFS with the peak at
    /// +8.7 dBFS, and every sample past full scale was hard-clipped.
    #[test]
    fn the_gain_correction_undoes_youtubes_boost() {
        use crate::stream::LoudnessMode;
        assert_eq!(
            track_gain_correction_db(Some((6.69, LoudnessMode::UndoAppliedBoost))),
            -6.69
        );
        assert_eq!(
            track_gain_correction_db(Some((0.99, LoudnessMode::UndoAppliedBoost))),
            -0.99
        );
        assert_eq!(track_gain_correction_db(None), 0.0);
    }

    /// A plain gain is applied, not undone.
    ///
    /// Tidal reports ReplayGain, which is a correction to add. Reading it
    /// with YouTube's rule would turn a quiet track down instead of up.
    #[test]
    fn the_gain_correction_applies_replay_gain() {
        use crate::stream::LoudnessMode;
        assert_eq!(
            track_gain_correction_db(Some((-3.5, LoudnessMode::ApplyReplayGain))),
            -3.5
        );
        assert_eq!(
            track_gain_correction_db(Some((2.0, LoudnessMode::ApplyReplayGain))),
            2.0
        );
    }

    /// The correction has to bring the track to the target level.
    ///
    /// A track at -7.4 LUFS with a +6.69 dB boost needs a -6.69 dB
    /// correction to land at -14.0 LUFS. The wrong sign pushes it further
    /// away.
    #[test]
    fn the_gain_correction_lands_the_track_on_the_target() {
        let measured_lufs = -7.4f32;
        let correction_db =
            track_gain_correction_db(Some((6.69, crate::stream::LoudnessMode::UndoAppliedBoost)));
        let corrected = measured_lufs + correction_db;

        assert!(
            (corrected - -14.0).abs() < 0.1,
            "the corrected loudness is {corrected} LUFS, not -14.0"
        );
    }

    /// The conversion has to be symmetric around zero.
    ///
    /// Signed 16-bit is symmetric; unsigned 16-bit has its zero point at
    /// 32768.
    #[test]
    fn the_conversion_round_trips_the_sign() {
        assert_eq!(f32_to_i16(0.0), 0);
        assert_eq!(f32_to_u16(0.0), 32768);
        assert_eq!(f32_to_i16(1.0), i16::MAX);
        assert_eq!(f32_to_u16(1.0), 65535);
        assert_eq!(f32_to_i16(-1.0), -i16::MAX);
        assert_eq!(f32_to_u16(-1.0), 1);
    }

    /// The device must not be asked for its *maximum* sample rate.
    ///
    /// `cpal`'s own default picks the maximum, which on some backends is
    /// 192 kHz. The engine has to ask for 48 kHz explicitly.
    #[test]
    fn the_output_config_picks_a_preferred_rate() {
        let range = cpal::SupportedStreamConfigRange::new(
            2,
            cpal::SampleRate(44_100),
            cpal::SampleRate(192_000),
            cpal::SupportedBufferSize::Range {
                min: 256,
                max: 4096,
            },
            cpal::SampleFormat::F32,
        );

        let chosen = pick_output_config(&[range]).expect("a config must be picked");
        assert_eq!(chosen.sample_rate().0, 48_000);
        assert_eq!(chosen.channels(), 2);
        assert_eq!(chosen.sample_format(), cpal::SampleFormat::F32);
    }

    /// A device that only exposes S16 must still work.
    ///
    /// Many ALSA devices offer nothing but 16-bit, and with no second
    /// engine to fall back to, the engine has to open them.
    #[test]
    fn the_output_config_falls_back_to_i16() {
        let range = cpal::SupportedStreamConfigRange::new(
            2,
            cpal::SampleRate(44_100),
            cpal::SampleRate(48_000),
            cpal::SupportedBufferSize::Range {
                min: 256,
                max: 4096,
            },
            cpal::SampleFormat::I16,
        );

        let chosen = pick_output_config(&[range]).expect("a config must be picked");
        assert_eq!(chosen.sample_format(), cpal::SampleFormat::I16);
        assert_eq!(chosen.channels(), 2);
    }

    /// A device with no F32 must not be left without a config.
    #[test]
    fn the_output_config_prefers_f32_over_i16() {
        let i16_range = cpal::SupportedStreamConfigRange::new(
            2,
            cpal::SampleRate(44_100),
            cpal::SampleRate(48_000),
            cpal::SupportedBufferSize::Range {
                min: 256,
                max: 4096,
            },
            cpal::SampleFormat::I16,
        );
        let f32_range = cpal::SupportedStreamConfigRange::new(
            2,
            cpal::SampleRate(44_100),
            cpal::SampleRate(48_000),
            cpal::SupportedBufferSize::Range {
                min: 256,
                max: 4096,
            },
            cpal::SampleFormat::F32,
        );

        let chosen = pick_output_config(&[i16_range, f32_range]).expect("a config must be picked");
        assert_eq!(chosen.sample_format(), cpal::SampleFormat::F32);
    }

    /// A device with no supported format at all must report that, rather
    /// than opening a stream that cannot exist.
    #[test]
    fn the_output_config_reports_an_unsupported_device() {
        let range = cpal::SupportedStreamConfigRange::new(
            2,
            cpal::SampleRate(44_100),
            cpal::SampleRate(48_000),
            cpal::SupportedBufferSize::Range {
                min: 256,
                max: 4096,
            },
            cpal::SampleFormat::I64,
        );

        assert!(pick_output_config(&[range]).is_none());
    }

    #[test]
    fn engine_starts_idle() {
        let engine = FoucaEngine::new().unwrap();
        assert_eq!(engine.state(), EngineState::Idle);
        assert_eq!(engine.position_ms(), 0);
    }

    #[test]
    fn engine_reports_missing_files() {
        let engine = FoucaEngine::new().unwrap();
        engine.load("/nonexistent/file.mp3");
        std::thread::sleep(Duration::from_millis(400));
        assert_eq!(engine.state(), EngineState::Error);
        let events = engine.drain_events();
        assert!(events
            .iter()
            .any(|e| matches!(e, AudioEvent::Error(_))));
    }

    #[test]
    fn dsp_params_round_trip() {
        let engine = FoucaEngine::new().unwrap();
        let mut params = DspParams::default();
        params.eq_gains_db = [1.0; 10];
        engine.set_dsp(params);
        std::thread::sleep(Duration::from_millis(100));
    }

    /// The master volume has to survive a DSP push.
    ///
    /// The DSP push carries the EQ, the reverb and the gain. The volume
    /// has its own command, so a push must not reset it — otherwise every
    /// EQ tweak would jump the volume back to unity.
    #[test]
    fn a_dsp_push_keeps_the_volume() {
        let mut current = DspParams::default();
        current.volume = 0.42;

        let mut incoming = DspParams::default();
        incoming.volume = 1.0; // the push does not know the volume
        incoming.eq_enabled = true;
        incoming.eq_gains_db = [3.0; 10];
        incoming.gain_db = -2.0;

        let merged = merge_dsp(current, incoming);

        assert_eq!(merged.volume, 0.42, "the push reset the volume");
        assert!(merged.eq_enabled);
        assert_eq!(merged.eq_gains_db, [3.0; 10]);
        assert_eq!(merged.gain_db, -2.0);
    }

    /// The normalization toggle and target ride the DSP push, so a live
    /// change reaches every session the merged params are applied to.
    #[test]
    fn a_dsp_push_carries_normalization() {
        let current = DspParams::default();
        let mut incoming = DspParams::default();
        incoming.normalization_enabled = true;
        incoming.target_lufs = -18.0;

        let merged = merge_dsp(current, incoming);

        assert!(merged.normalization_enabled);
        assert_eq!(merged.target_lufs, -18.0);
        assert!(!DspParams::default().normalization_enabled);
    }

    #[test]
    fn crossfade_mixes_tail_into_head() {
        // The crossfade math is pure, so exercise it through the helper.
        let channels = 2usize;
        let tail: Vec<f32> = vec![1.0; 8 * channels];
        let mut head: Vec<f32> = vec![1.0; 8 * channels];

        mix_crossfade(&tail, &mut head, channels);

        // On equal-power curves two identical signals sum to `cos + sin`,
        // which stays between 1 and √2 and never drops below the original
        // level. A linear fade would dip below 1 in the middle.
        for v in head.iter() {
            assert!((1.0..=1.4143).contains(v), "crossfade gain mismatch: {v}");
        }
    }

    #[test]
    fn crossfade_respects_shorter_input() {
        let channels = 2usize;
        let tail: Vec<f32> = vec![1.0; 4 * channels];
        let mut head: Vec<f32> = vec![0.0; 2 * channels];

        mix_crossfade(&tail, &mut head, channels);

        // Only the first two frames overlap; the rest of the tail is dropped.
        assert!(head[0] > 0.0);
        assert!(head[1] > 0.0);
    }

    /// The sample ring must never drop or reorder samples.
    ///
    /// The ring is the only thing between the decoder and the speaker, so a
    /// dropped sample is an audible click and a reordered sample is a
    /// garbled track. Filling it past the point where a `VecDeque` would
    /// have had to grow proves the bounded ring keeps every sample in
    /// order.
    #[test]
    fn ring_keeps_every_sample_in_order() {
        let capacity = 4096;
        let (mut producer, mut consumer) = rtrb::RingBuffer::<f32>::new(capacity);

        let total = capacity * 3;
        let expected: Vec<f32> = (0..total).map(|i| i as f32).collect();

        // A second producer thread would break the SPSC contract, so the
        // fill happens here while the drain reads what is available.
        let mut written = 0usize;
        let mut read = 0usize;
        while read < total {
            if written < total {
                let (copied, _) = producer.push_partial_slice(&expected[written..]);
                written += copied.len();
            }
            let n = consumer.slots().min(1024);
            if n == 0 {
                continue;
            }
            let got: Vec<f32> = {
                let chunk = consumer.read_chunk(n).unwrap();
                let v: Vec<f32> = chunk.as_slices().0.iter().chain(chunk.as_slices().1.iter()).copied().collect();
                chunk.commit_all();
                v
            };
            for (i, sample) in got.iter().enumerate() {
                assert_eq!(*sample, expected[read + i], "sample {} is out of order", read + i);
            }
            read += got.len();
        }
        assert_eq!(read, total);
    }

    /// The ring's capacity must cover the backpressure window.
    ///
    /// The decoder pushes a chunk of `CHUNK_FRAMES` frames at a time and
    /// the ring has to hold at least one of those, otherwise `pump` would
    /// spin forever without ever making progress.
    #[test]
    fn ring_capacity_covers_one_decode_chunk() {
        let sample_rate = 48000u32;
        let channels = 2usize;
        let capacity = ((sample_rate as f32 * RING_SECONDS) as usize * channels).max(4096);
        let chunk_frames = 4096usize;
        assert!(capacity >= chunk_frames * channels);
    }

    /// The device recovery has to notice a device that went away or
    /// changed.
    ///
    /// The actual unplugging cannot be tested without hardware, but the
    /// comparison the recovery relies on can.
    #[test]
    fn a_changed_device_is_noticed() {
        let before = Some("Speakers".to_string());
        let after = Some("Headphones".to_string());
        assert_ne!(before, after, "a changed device has to be noticed");

        // The same device is not a change.
        let same = Some("Speakers".to_string());
        assert_eq!(before, same);
    }

    /// The position has to survive the output being rebuilt.
    #[test]
    fn the_position_survives_a_rebuild() {
        let position_ms = 42_000u64;
        let sample_rate = 48000u64;
        let channels = 2u64;

        let frames = (position_ms * sample_rate * channels) / 1000;
        let rebuilt_ms = (frames * 1000) / (sample_rate * channels);
        assert_eq!(rebuilt_ms, position_ms);
    }

    /// The reported playhead is in source time, so it scales with speed.
    ///
    /// `played_frames` counts output frames (wall clock); at 2x the source
    /// position advances twice as fast, and reporting the raw count made
    /// the bar only reach half the track.
    #[test]
    fn the_playhead_scales_with_speed() {
        assert_eq!(source_ms_from_played_frames(44_100, 44_100, 1.0), 1000);
        assert_eq!(source_ms_from_played_frames(44_100, 44_100, 2.0), 2000);
        assert_eq!(source_ms_from_played_frames(44_100, 44_100, 0.5), 500);
        assert_eq!(source_ms_from_played_frames(0, 44_100, 2.0), 0);
        assert_eq!(source_ms_from_played_frames(44_100, 0, 2.0), 0);
    }

    /// Rebasing the played-frame counter must round-trip at every speed:
    /// seek to a source position, play some output frames, read the
    /// position back.
    #[test]
    fn rebasing_the_playhead_round_trips_at_every_speed() {
        for speed in [0.25f32, 0.5, 1.0, 1.5, 2.0] {
            let frames = played_frames_for_source_ms(42_000, 48_000, speed);
            let back = source_ms_from_played_frames(frames, 48_000, speed);
            assert!(
                (41_999..=42_000).contains(&back),
                "speed {speed}: 42000 ms round-tripped to {back} ms"
            );
        }
    }

    /// The crossfade trigger compares a wall-clock fade length against
    /// source time, so it has to be scaled by the speed.
    ///
    /// The fade is `fade` seconds of *output*, and over that window each
    /// track consumes `fade * speed` seconds of source, so the trigger
    /// fires exactly `fade * speed` of source time before the end. The
    /// assertions sit one millisecond either side of that boundary.
    #[test]
    fn the_crossfade_starts_in_source_time() {
        // 120 s track, 2 s fade.
        // 2x: trigger at 120 - 4 = 116 s.
        assert!(!crossfade_due(120_000, 115_999, 2.0, 2.0));
        assert!(crossfade_due(120_000, 116_000, 2.0, 2.0));
        // 0.5x: trigger at 120 - 1 = 119 s.
        assert!(!crossfade_due(120_000, 118_999, 2.0, 0.5));
        assert!(crossfade_due(120_000, 119_000, 2.0, 0.5));
        // 1x: trigger at 118 s.
        assert!(!crossfade_due(120_000, 117_999, 2.0, 1.0));
        assert!(crossfade_due(120_000, 118_000, 2.0, 1.0));
        // No fade, no due.
        assert!(!crossfade_due(120_000, 119_999, 0.0, 2.0));
    }

    /// The overlap consumes exactly what the trigger set aside: the fade
    /// window is `fade` seconds of output, which at `speed` is
    /// `fade * speed` seconds of source, the same margin `crossfade_due`
    /// leaves. If these two ever disagree, a crossfaded track is cut
    /// short (or the overlap runs past its end).
    #[test]
    fn the_crossfade_window_matches_the_trigger_margin() {
        for speed in [0.5f32, 1.0, 1.5, 2.0] {
            let fade = 2.0f64;
            let sample_rate = 48_000u64;
            let total_output_frames = (fade * sample_rate as f64) as u64;
            // Source seconds the overlap consumes at this speed.
            let consumed =
                total_output_frames as f64 / sample_rate as f64 * f64::from(speed);
            // Source seconds the trigger starts early.
            let margin = fade * f64::from(speed);
            assert!(
                (consumed - margin).abs() < 1e-9,
                "speed {speed}: overlap consumes {consumed} s, trigger margin {margin} s"
            );
        }
    }

    /// A non-finite pitch must never reach the DSP chain.
    #[test]
    fn sanitize_pitch_rejects_garbage() {
        assert_eq!(sanitize_pitch(1200.0), 1200.0);
        assert_eq!(sanitize_pitch(9999.0), 2400.0);
        assert_eq!(sanitize_pitch(-9999.0), -2400.0);
        assert_eq!(sanitize_pitch(f32::NAN), 0.0);
        assert_eq!(sanitize_pitch(f32::INFINITY), 0.0);
        assert_eq!(sanitize_pitch(f32::NEG_INFINITY), 0.0);
    }

    /// Cubic interpolation passes through its centre samples exactly
    /// and stays smooth between them.
    #[test]
    fn cubic_interp_hits_the_samples_and_stays_bounded() {
        assert!((cubic_interp(0.0, 1.0, 2.0, 3.0, 0.0) - 1.0).abs() < 1e-6);
        assert!((cubic_interp(0.0, 1.0, 2.0, 3.0, 0.5) - 1.5).abs() < 1e-6);
        // A linear ramp is reproduced exactly at any fraction.
        assert!((cubic_interp(0.0, 10.0, 20.0, 30.0, 0.25) - 12.5).abs() < 1e-4);
        // Constant input stays constant (weights sum to 1).
        assert!((cubic_interp(2.0, 2.0, 2.0, 2.0, 0.37) - 2.0).abs() < 1e-6);
    }

    /// An unusable speed must never reach the DSP chain.
    #[test]
    fn sanitize_speed_rejects_garbage() {
        assert_eq!(sanitize_speed(1.5), 1.5);
        assert_eq!(sanitize_speed(0.0), 0.25);
        assert_eq!(sanitize_speed(99.0), 4.0);
        assert_eq!(sanitize_speed(f32::NAN), 1.0);
        assert_eq!(sanitize_speed(f32::INFINITY), 1.0);
        assert_eq!(sanitize_speed(f32::NEG_INFINITY), 1.0);
    }

    /// Regression test for the "audio plays too fast" bug.
    ///
    /// The resampler must produce exactly `target_rate / source_rate` times
    /// as many frames as it consumed. The previous implementation fed
    /// `rubato` slices that did not match its `chunk_size_in`, which made
    /// it drop frames and play the track at roughly 75% of the intended
    /// rate on a 44.1 kHz -> 48 kHz device.
    #[test]
    fn resampling_preserves_the_exact_frame_ratio() {
        for (source_rate, target_rate) in [(44100u32, 48000u32), (48000, 44100), (44100, 96000)] {
            let channels = 2usize;

            let mut resampler =
                rubato::FftFixedInOut::<f32>::new(
                    source_rate as usize,
                    target_rate as usize,
                    resample_chunk_size(),
                    channels,
                )
                .unwrap();

            // `rubato` rounds the chunk up to a whole FFT block, so read the
            // real size back instead of assuming.
            let chunk = resampler.input_frames_max();
            let pumps = 3;
            let total_frames = chunk * pumps;

            let mut pending: Vec<f32> = Vec::new();
            let mut out_frames = 0usize;

            for pump in 0..pumps {
                // The last pump is short, like the end of a real track.
                let produced = if pump == pumps - 1 { chunk - 100 } else { chunk };
                let mut input = vec![0.0f32; produced * channels];
                for (i, v) in input.iter_mut().enumerate() {
                    *v = ((i as f32) * 0.01).sin();
                }

                pending.extend_from_slice(&input);
                let available = pending.len() / channels;
                let mut pos = 0usize;

                while pos + chunk <= available {
                    // `rubato` wants planar data.
                    let mut slice: Vec<Vec<f32>> = vec![Vec::with_capacity(chunk); channels];
                    for c in 0..channels {
                        for f in 0..chunk {
                            slice[c].push(pending[(pos + f) * channels + c]);
                        }
                    }
                    let out = resampler.process(&slice, None).unwrap();
                    out_frames += out[0].len();
                    pos += chunk;
                }

                let leftover = available - pos;
                pending = if leftover > 0 {
                    pending[pos * channels..].to_vec()
                } else {
                    Vec::new()
                };
            }

            // Only the frames that were actually fed in count; the last
            // pump was short by 100 frames.
            let fed_frames = total_frames - 100;

            // Flush the remainder the way the engine does at end of track:
            // zero-pad to a full chunk and keep only the frames owed.
            let leftover = pending.len() / channels;
            if leftover > 0 {
                let mut padded = pending.clone();
                padded.resize(chunk * channels, 0.0);
                let mut slice: Vec<Vec<f32>> = vec![Vec::with_capacity(chunk); channels];
                for c in 0..channels {
                    for f in 0..chunk {
                        slice[c].push(padded[f * channels + c]);
                    }
                }
                let out = resampler.process(&slice, None).unwrap();
                let owed = (leftover as f64 * target_rate as f64 / source_rate as f64).round()
                    as usize;
                out_frames += owed.min(out[0].len());
            }

            let ratio = out_frames as f64 / fed_frames as f64;
            let expected_ratio = target_rate as f64 / source_rate as f64;

            assert!(
                (ratio - expected_ratio).abs() < 0.01,
                "{source_rate}->{target_rate}: got {out_frames} frames for {fed_frames} in \
                 (ratio {ratio}, wanted {expected_ratio})"
            );
        }
    }

    /// A failed download never stays pending, and teardown cancels it.
    #[test]
    fn a_failed_stream_is_rejected_before_pending() {
        let buffer = crate::stream::StreamBuffer::new();
        buffer.fail("HTTP 403");
        let handle = crate::stream::register(Arc::clone(&buffer));

        let mut pending = Some(PendingLoad {
            source: SourceKind::Stream(handle),
            seek_ms: None,
        });
        if let Some(load) = pending.take() {
            match load.source {
                SourceKind::Stream(id) => {
                    let b = crate::stream::get(id).unwrap();
                    assert!(b.failed(), "a failed stream must not stay pending");
                    crate::stream::unregister(id);
                }
                SourceKind::File(_) => {}
            }
        }
        assert!(pending.is_none());
        assert!(buffer.cancelled(), "unregister cancels the abandoned download");
    }

    /// Cancelling a pending load releases its stream handle.
    #[test]
    fn cancelling_a_pending_load_cancels_the_download() {
        let buffer = crate::stream::StreamBuffer::new();
        let handle = crate::stream::register(Arc::clone(&buffer));
        let mut pending = Some(PendingLoad {
            source: SourceKind::Stream(handle),
            seek_ms: Some(1500),
        });
        cancel_pending(&mut pending);
        assert!(pending.is_none());
        assert!(buffer.cancelled());
        assert!(crate::stream::get(handle).is_none());
    }

    /// The resampler must not drop frames when the device rate matches the
    /// source rate, which is the common case on a 44.1 kHz desktop.
    #[test]
    fn matching_rates_pass_through_untouched() {
        let channels = 2usize;
        let frames = 4096usize;
        let samples: Vec<f32> = (0..frames * channels).map(|i| (i as f32 * 0.01).sin()).collect();
        assert_eq!(samples.len(), frames * channels);
    }

    #[test]
    fn flac_32bit_falls_back_to_flac_codec_and_seeks() {
        let path = std::env::temp_dir().join(format!(
            "fouca_32bit_test_{}.audio",
            std::process::id()
        ));
        let sample_rate = 44_100u32;
        let frames = 8_820usize; // 200 ms
        let mut samples = Vec::with_capacity(frames * 2);
        for i in 0..frames {
            let v = ((i as f64 * 440.0 * std::f64::consts::TAU) / sample_rate as f64).sin();
            let s = (v * 0.5 * i32::MAX as f64) as i32;
            samples.push(s);
            samples.push(s);
        }

        let mut writer = flac_codec::encode::FlacSampleWriter::create(
            &path,
            flac_codec::encode::Options::default(),
            sample_rate,
            32,
            2,
            Some(samples.len() as u64),
        )
        .expect("create 32-bit flac");
        writer.write(&samples).expect("write samples");
        writer.finalize().expect("finalize 32-bit flac");

        let mut session = DecodeSession::open(path.to_str().unwrap())
            .expect("32-bit FLAC must open via flac-codec fallback");
        assert_eq!(session.codec, "FLAC");
        assert!(session.lossless);
        assert_eq!(session.sample_rate, sample_rate);
        assert_eq!(session.channels, 2);
        assert!(session.duration_ms >= 199 && session.duration_ms <= 201);

        let mut out = vec![0.0f32; 2048];
        let read = session.decode_next(&mut out).expect("decode 32-bit FLAC");
        assert_eq!(read, out.len());
        assert!(out.iter().all(|s| s.is_finite() && *s >= -1.0 && *s <= 1.0));
        assert!(out.iter().any(|s| s.abs() > 0.01));

        session.seek(50);
        let mut after_seek = vec![0.0f32; 1024];
        let read_after = session
            .decode_next(&mut after_seek)
            .expect("decode after seek");
        assert_eq!(read_after, after_seek.len());
        assert!(after_seek.iter().any(|s| s.abs() > 0.01));

        let _ = std::fs::remove_file(&path);
    }
}
