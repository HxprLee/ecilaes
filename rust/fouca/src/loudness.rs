//! Integrated loudness measurement and per-track volume normalization.
//!
//! [`LoudnessMeter`] is an ITU-R BS.1770 style meter: K-weighting (a high
//! shelf followed by a high pass), 400 ms blocks on a 100 ms hop, an
//! absolute gate at -70 LUFS and a relative gate 10 LU below the
//! abs-gated mean. It reports the integrated loudness of everything it
//! has been fed.
//!
//! [`Normalizer`] turns that into a gain. Each track starts from the best
//! reference it has:
//!
//! - **Trusted**: YouTube's `loudnessDb` (the boost it applied to land at
//!   -14 LUFS) or a ReplayGain tag on a local file (a full-track
//!   measurement against the ReplayGain 2.0 reference of -18 LUFS). The
//!   gain is exact from the first sample and nothing is measured.
//! - **Estimate**: a provider ReplayGain value whose reference is not
//!   guaranteed (Tidal). It is used until the meter has enough audio,
//!   then the measurement takes over.
//! - **Unknown**: a local file without tags. The meter decides.
//!
//! `ponytail:` the 30 s live window is the zero-latency fallback for streaming
//! tracks and for the moment before a pre-scanned file's cached loudness is
//! applied; pre-scanned files use full-track integrated LUFS. The meter is
//! also not a true-peak limiter: a positive gain relies on the device-edge
//! soft clip. Upgrade path: a true-peak ceiling on the positive gain.

/// The reference loudness of a ReplayGain 2.0 track gain, in LUFS.
const REPLAYGAIN_REFERENCE_LUFS: f32 = -18.0;

/// The loudness YouTube normalizes its streams to, in LUFS.
const YOUTUBE_REFERENCE_LUFS: f32 = -14.0;

/// Audible audio the meter integrates before the gain is frozen.
const FREEZE_AFTER_SECS: f64 = 30.0;

/// Audible audio the meter needs before its reading replaces the
/// provisional gain.
const MIN_MEASURE_SECS: f64 = 1.0;

/// How fast the applied gain moves toward a new value, in dB per second.
///
/// A measurement that lands mid-track, a refinement, or a live toggle of
/// the setting ramps instead of stepping, which would click.
const SLEW_DB_PER_SEC: f32 = 10.0;

/// The range the normalization gain is held to, in dB.
///
/// The floor is wide enough to bring a -5 LUFS master down to the
/// quietest selectable target (-23 LUFS).
const MIN_GAIN_DB: f32 = -24.0;
const MAX_GAIN_DB: f32 = 12.0;

const ABSOLUTE_GATE_LUFS: f64 = -70.0;
const RELATIVE_GATE_LU: f64 = 10.0;

/// A biquad in transposed direct form II, in f64 so the K-weighting
/// stays accurate at low frequencies.
#[derive(Debug, Clone, Copy)]
struct Biquad64 {
    b0: f64,
    b1: f64,
    b2: f64,
    a1: f64,
    a2: f64,
    z1: f64,
    z2: f64,
}

impl Biquad64 {
    fn process(&mut self, x: f64) -> f64 {
        let y = self.b0 * x + self.z1;
        self.z1 = self.b1 * x - self.a1 * y + self.z2;
        self.z2 = self.b2 * x - self.a2 * y;
        y
    }

    fn reset(&mut self) {
        self.z1 = 0.0;
        self.z2 = 0.0;
    }

    /// The BS.1770 stage-1 high shelf (the head's acoustic effect),
    /// recomputed for `fs` the way `libebur128` does.
    fn k_shelf(fs: f64) -> Self {
        let f0 = 1681.974450955533;
        let g = 3.999843853973347;
        let q = 0.7071752369554196;
        let k = (std::f64::consts::PI * f0 / fs).tan();
        let vh = 10f64.powf(g / 20.0);
        let vb = vh.powf(0.4996667741545416);
        let a0 = 1.0 + k / q + k * k;
        Self {
            b0: (vh + vb * k / q + k * k) / a0,
            b1: 2.0 * (k * k - vh) / a0,
            b2: (vh - vb * k / q + k * k) / a0,
            a1: 2.0 * (k * k - 1.0) / a0,
            a2: (1.0 - k / q + k * k) / a0,
            z1: 0.0,
            z2: 0.0,
        }
    }

    /// The BS.1770 stage-2 high pass (RLB weighting).
    fn k_highpass(fs: f64) -> Self {
        let f0 = 38.13547087602444;
        let q = 0.5003270373238773;
        let k = (std::f64::consts::PI * f0 / fs).tan();
        let a0 = 1.0 + k / q + k * k;
        Self {
            b0: 1.0,
            b1: -2.0,
            b2: 1.0,
            a1: 2.0 * (k * k - 1.0) / a0,
            a2: (1.0 - k / q + k * k) / a0,
            z1: 0.0,
            z2: 0.0,
        }
    }
}

/// Converts a mean square to LUFS.
fn lufs(mean_square: f64) -> f64 {
    -0.691 + 10.0 * mean_square.max(1e-20).log10()
}

/// The BS.1770 channel weights.
///
/// Mono counts twice: it plays on both speakers, so it is as loud as the
/// same signal in both channels of a stereo file (the dual-mono
/// convention `ffmpeg`'s `ebur128` offers). A 5.1 layout drops the LFE
/// and weights the surrounds by 1.41.
fn channel_weights(channels: usize) -> Vec<f64> {
    match channels {
        1 => vec![2.0],
        6 => vec![1.0, 1.0, 1.0, 0.0, 1.41, 1.41],
        n => vec![1.0; n],
    }
}

/// An integrated loudness meter (BS.1770 gating, see the module docs).
pub struct LoudnessMeter {
    channels: usize,
    weights: Vec<f64>,
    filters: Vec<[Biquad64; 2]>,
    /// Frames in one 100 ms sub-block.
    sub_len: usize,
    /// Weighted sum of squares of the sub-block being filled.
    sub_acc: f64,
    sub_frames: usize,
    /// The last four sub-block sums: one 400 ms block.
    subs: [f64; 4],
    subs_filled: usize,
    subs_next: usize,
    /// The mean square of every completed block.
    blocks: Vec<f64>,
    /// How many blocks passed the absolute gate.
    audible_blocks: usize,
}

impl LoudnessMeter {
    pub fn new(sample_rate: u32, channels: usize) -> Self {
        let fs = f64::from(sample_rate.max(1));
        let channels = channels.max(1);
        Self {
            channels,
            weights: channel_weights(channels),
            filters: (0..channels)
                .map(|_| [Biquad64::k_shelf(fs), Biquad64::k_highpass(fs)])
                .collect(),
            sub_len: ((fs / 10.0).round() as usize).max(1),
            sub_acc: 0.0,
            sub_frames: 0,
            subs: [0.0; 4],
            subs_filled: 0,
            subs_next: 0,
            blocks: Vec::new(),
            audible_blocks: 0,
        }
    }

    /// Feeds an interleaved buffer.
    pub fn push_interleaved(&mut self, buffer: &[f32]) {
        for frame in buffer.chunks_exact(self.channels) {
            let mut sum = 0.0;
            for (c, sample) in frame.iter().enumerate() {
                let [shelf, hp] = &mut self.filters[c];
                let y = hp.process(shelf.process(f64::from(*sample)));
                sum += self.weights[c] * y * y;
            }
            self.sub_acc += sum;
            self.sub_frames += 1;
            if self.sub_frames == self.sub_len {
                self.finish_sub_block();
            }
        }
    }

    fn finish_sub_block(&mut self) {
        self.subs[self.subs_next] = self.sub_acc;
        self.subs_next = (self.subs_next + 1) % 4;
        self.subs_filled = (self.subs_filled + 1).min(4);
        self.sub_acc = 0.0;
        self.sub_frames = 0;
        if self.subs_filled == 4 {
            let z = self.subs.iter().sum::<f64>() / (4 * self.sub_len) as f64;
            if lufs(z) > ABSOLUTE_GATE_LUFS {
                self.audible_blocks += 1;
            }
            self.blocks.push(z);
        }
    }

    /// Forgets the filter state and the partial block, keeping the
    /// blocks already measured.
    ///
    /// Called on a seek, so no block straddles the discontinuity.
    pub fn reset(&mut self) {
        for [shelf, hp] in self.filters.iter_mut() {
            shelf.reset();
            hp.reset();
        }
        self.sub_acc = 0.0;
        self.sub_frames = 0;
        self.subs_filled = 0;
        self.subs_next = 0;
    }

    /// Seconds of audio that passed the absolute gate.
    ///
    /// Blocks overlap by 75%, so each one stands for one 100 ms hop.
    pub fn audible_seconds(&self) -> f64 {
        self.audible_blocks as f64 * 0.1
    }

    /// The gated integrated loudness, or `None` when nothing audible has
    /// been measured.
    pub fn integrated_lufs(&self) -> Option<f64> {
        let (sum, n) = self
            .blocks
            .iter()
            .filter(|z| lufs(**z) > ABSOLUTE_GATE_LUFS)
            .fold((0.0, 0usize), |(s, n), z| (s + z, n + 1));
        if n == 0 {
            return None;
        }
        let relative_gate = lufs(sum / n as f64) - RELATIVE_GATE_LU;
        let (sum, n) = self
            .blocks
            .iter()
            .filter(|z| {
                let l = lufs(**z);
                l > ABSOLUTE_GATE_LUFS && l > relative_gate
            })
            .fold((0.0, 0usize), |(s, n), z| (s + z, n + 1));
        if n == 0 {
            return None;
        }
        Some(lufs(sum / n as f64))
    }
}

/// What a track's loudness is known to be before it is measured.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum LoudnessHint {
    /// The decoded signal's integrated loudness is known exactly.
    Trusted { lufs: f32 },
    /// A best guess, replaced by the measurement once there is one.
    Estimate { lufs: f32 },
    /// Nothing is known; the meter decides.
    Unknown,
}

impl LoudnessHint {
    /// Builds the hint from what the stream (or its cache sidecar)
    /// reported, falling back to a cached full-track scan and a ReplayGain
    /// tag on the file.
    pub fn from_sources(
        stream: Option<(f64, crate::stream::LoudnessMode)>,
        tag_replay_gain_db: Option<f32>,
        known_lufs: Option<f32>,
    ) -> Self {
        use crate::stream::LoudnessMode;
        match stream {
            // YouTube boosted the stream by `db` to reach -14 LUFS, so the
            // decoded signal sits `db` above it.
            Some((db, LoudnessMode::UndoAppliedBoost)) if db.is_finite() => Self::Trusted {
                lufs: YOUTUBE_REFERENCE_LUFS + db as f32,
            },
            // A cached BS.1770 scan of the whole file is authoritative.
            _ => match known_lufs {
                Some(l) if l.is_finite() => Self::Trusted { lufs: l },
                _ => match tag_replay_gain_db {
                    Some(db) if db.is_finite() => Self::Trusted {
                        lufs: REPLAYGAIN_REFERENCE_LUFS - db,
                    },
                    _ => match stream {
                        Some((db, LoudnessMode::ApplyReplayGain)) if db.is_finite() => {
                            Self::Estimate {
                                lufs: REPLAYGAIN_REFERENCE_LUFS - db as f32,
                            }
                        }
                        _ => Self::Unknown,
                    },
                },
            },
        }
    }
}

/// Applies the per-track loudness gain (see the module docs).
pub struct Normalizer {
    sample_rate: u32,
    hint: LoudnessHint,
    /// `None` once the gain is frozen or the hint is trusted.
    meter: Option<LoudnessMeter>,
    measured_lufs: Option<f32>,
    /// The gain applied when normalization is off: the provider's own
    /// level correction (the `f0049b3` YouTube fix), unchanged.
    correction_db: f32,
    enabled: bool,
    target_lufs: f32,
    /// The gain currently applied, in dB. `None` until the first buffer,
    /// which snaps straight to the target instead of ramping.
    applied_db: Option<f32>,
}

impl Normalizer {
    pub fn new(sample_rate: u32, channels: usize, hint: LoudnessHint, correction_db: f32) -> Self {
        let meter = match hint {
            LoudnessHint::Trusted { .. } => None,
            _ => Some(LoudnessMeter::new(sample_rate, channels)),
        };
        Self {
            sample_rate: sample_rate.max(1),
            hint,
            meter,
            measured_lufs: None,
            correction_db,
            enabled: false,
            target_lufs: -14.0,
            applied_db: None,
        }
    }

    /// Updates the user's setting. Takes effect through the slew, so a
    /// live toggle fades rather than jumps.
    pub fn set_config(&mut self, enabled: bool, target_lufs: f32) {
        self.enabled = enabled;
        self.target_lufs = if target_lufs.is_finite() {
            target_lufs.clamp(-40.0, 0.0)
        } else {
            -14.0
        };
    }

    /// Upgrades an untrusted hint (or a provider estimate) to a measured
    /// full-track loudness, dropping the live meter so the gain slews to
    /// the new value at 10 dB/s.
    ///
    /// An already-trusted hint (YouTube's boost or a ReplayGain tag) wins,
    /// and `correction_db` / `applied_db` stay intact so toggling
    /// normalization off still returns to the provider's own correction.
    pub fn set_trusted_lufs(&mut self, lufs: f32) {
        if !lufs.is_finite() || matches!(self.hint, LoudnessHint::Trusted { .. }) {
            return;
        }
        self.hint = LoudnessHint::Trusted { lufs };
        self.measured_lufs = Some(lufs);
        self.meter = None;
    }

    /// The decoded signal's loudness as best known right now.
    fn source_lufs(&self) -> Option<f32> {
        match self.hint {
            LoudnessHint::Trusted { lufs } => Some(lufs),
            LoudnessHint::Estimate { lufs } => self.measured_lufs.or(Some(lufs)),
            LoudnessHint::Unknown => self.measured_lufs,
        }
    }

    /// The gain the track should be at, in dB.
    pub fn target_gain_db(&self) -> f32 {
        if !self.enabled {
            return self.correction_db;
        }
        match self.source_lufs() {
            Some(l) => (self.target_lufs - l).clamp(MIN_GAIN_DB, MAX_GAIN_DB),
            // Nothing measured yet: keep the provider correction until the
            // meter has something.
            None => self.correction_db,
        }
    }

    /// The gain currently applied, in dB.
    pub fn applied_gain_db(&self) -> f32 {
        self.applied_db.unwrap_or_else(|| self.target_gain_db())
    }

    /// Whether the meter is still integrating.
    pub fn measuring(&self) -> bool {
        self.meter.is_some()
    }

    /// The integrated loudness the meter settled on, if any.
    pub fn measured_lufs(&self) -> Option<f32> {
        self.measured_lufs
    }

    /// Resets the meter's filter state on a seek.
    pub fn reset(&mut self) {
        if let Some(m) = self.meter.as_mut() {
            m.reset();
        }
    }

    /// Measures `buffer` (the raw decoded signal, before the user's DSP)
    /// and updates the measurement.
    ///
    /// The meter runs whether normalization is on or not, so turning it
    /// on mid-track already has a reading.
    pub fn measure(&mut self, buffer: &[f32]) {
        let Some(meter) = self.meter.as_mut() else {
            return;
        };
        meter.push_interleaved(buffer);
        let audible = meter.audible_seconds();
        if audible >= MIN_MEASURE_SECS {
            if let Some(l) = meter.integrated_lufs() {
                self.measured_lufs = Some(l as f32);
            }
        }
        if audible >= FREEZE_AFTER_SECS {
            crate::flog!(
                1,
                "loudness: measured {:.1} LUFS over {:.0} s, frozen",
                self.measured_lufs.unwrap_or(f32::NAN),
                audible
            );
            self.meter = None;
        }
    }

    /// Applies the gain to `buffer` in place, ramping toward the target.
    pub fn apply(&mut self, buffer: &mut [f32], channels: usize) {
        let channels = channels.max(1);
        let frames = buffer.len() / channels;
        if frames == 0 {
            return;
        }
        let target = self.target_gain_db();
        let start = self.applied_db.unwrap_or(target);
        let max_step = SLEW_DB_PER_SEC * frames as f32 / self.sample_rate as f32;
        let end = start + (target - start).clamp(-max_step, max_step);
        self.applied_db = Some(end);

        if start.abs() <= f32::EPSILON && end.abs() <= f32::EPSILON {
            return;
        }
        let g0 = 10f32.powf(start / 20.0);
        let g1 = 10f32.powf(end / 20.0);
        if (g1 - g0).abs() <= f32::EPSILON {
            for s in buffer.iter_mut() {
                *s *= g0;
            }
            return;
        }
        let step = (g1 - g0) / frames as f32;
        for (i, frame) in buffer.chunks_exact_mut(channels).enumerate() {
            let g = g0 + step * (i + 1) as f32;
            for s in frame.iter_mut() {
                *s *= g;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::stream::LoudnessMode;

    fn stereo_sine(freq: f32, amplitude: f32, sr: u32, secs: f32) -> Vec<f32> {
        let frames = (sr as f32 * secs) as usize;
        let mut out = Vec::with_capacity(frames * 2);
        for i in 0..frames {
            let v = amplitude * (2.0 * std::f32::consts::PI * freq * i as f32 / sr as f32).sin();
            out.push(v);
            out.push(v);
        }
        out
    }

    fn db_to_amp(db: f32) -> f32 {
        10f32.powf(db / 20.0)
    }

    /// EBU Tech 3341: a 1 kHz stereo sine at -23 dBFS reads -23 LUFS.
    #[test]
    fn sine_reads_reference_level() {
        for sr in [44_100, 48_000, 96_000] {
            let mut m = LoudnessMeter::new(sr, 2);
            m.push_interleaved(&stereo_sine(1000.0, db_to_amp(-23.0), sr, 5.0));
            let l = m.integrated_lufs().unwrap();
            assert!((l + 23.0).abs() < 0.1, "{sr} Hz read {l}");
        }
    }

    #[test]
    fn silence_has_no_reading() {
        let mut m = LoudnessMeter::new(48_000, 2);
        m.push_interleaved(&vec![0.0; 48_000 * 2 * 3]);
        assert_eq!(m.integrated_lufs(), None);
        assert_eq!(m.audible_seconds(), 0.0);
    }

    /// Silence between two loud passages is gated out, so it does not
    /// drag the reading down.
    #[test]
    fn gating_ignores_silence() {
        let sr = 48_000;
        let mut m = LoudnessMeter::new(sr, 2);
        m.push_interleaved(&stereo_sine(1000.0, db_to_amp(-20.0), sr, 3.0));
        m.push_interleaved(&vec![0.0; sr as usize * 2 * 6]);
        m.push_interleaved(&stereo_sine(1000.0, db_to_amp(-20.0), sr, 3.0));
        let l = m.integrated_lufs().unwrap();
        // Boundary 400 ms blocks at the sine/silence edges sit above the
        // -10 LU relative gate, pulling the mean down ~0.22 dB from -20,
        // whereas ungated silence would drop it to ~-24.8 LUFS.
        assert!((l + 20.0).abs() < 0.5, "read {l}");
    }

    /// A mono signal counts as dual mono: it reads like the same signal
    /// in both channels of a stereo file.
    #[test]
    fn mono_reads_as_dual_mono() {
        let sr = 48_000;
        let stereo = stereo_sine(1000.0, db_to_amp(-23.0), sr, 3.0);
        let mono: Vec<f32> = stereo.iter().step_by(2).copied().collect();
        let mut m = LoudnessMeter::new(sr, 1);
        m.push_interleaved(&mono);
        let l = m.integrated_lufs().unwrap();
        assert!((l + 23.0).abs() < 0.1, "read {l}");
    }

    #[test]
    fn hint_priority() {
        assert_eq!(
            LoudnessHint::from_sources(
                Some((6.69, LoudnessMode::UndoAppliedBoost)),
                Some(-3.0),
                Some(-11.42)
            ),
            LoudnessHint::Trusted { lufs: -14.0 + 6.69 }
        );
        assert_eq!(
            LoudnessHint::from_sources(None, None, Some(-11.42)),
            LoudnessHint::Trusted { lufs: -11.42 }
        );
        assert_eq!(
            LoudnessHint::from_sources(None, Some(-7.0), Some(-11.42)),
            LoudnessHint::Trusted { lufs: -11.42 }
        );
        assert_eq!(
            LoudnessHint::from_sources(
                Some((-4.0, LoudnessMode::ApplyReplayGain)),
                None,
                Some(-11.42)
            ),
            LoudnessHint::Trusted { lufs: -11.42 }
        );
        assert_eq!(
            LoudnessHint::from_sources(Some((-4.0, LoudnessMode::ApplyReplayGain)), None, None),
            LoudnessHint::Estimate { lufs: -14.0 }
        );
        assert_eq!(
            LoudnessHint::from_sources(None, Some(-7.0), None),
            LoudnessHint::Trusted { lufs: -11.0 }
        );
        assert_eq!(LoudnessHint::from_sources(None, None, None), LoudnessHint::Unknown);
    }

    #[test]
    fn known_lufs_overrides_estimate_and_unknown_but_not_youtube() {
        let yt = LoudnessHint::from_sources(Some((6.69, LoudnessMode::UndoAppliedBoost)), None, Some(-20.0));
        assert_eq!(yt, LoudnessHint::Trusted { lufs: -7.31 });
        let estimate = LoudnessHint::from_sources(Some((-4.0, LoudnessMode::ApplyReplayGain)), None, Some(-20.0));
        assert_eq!(estimate, LoudnessHint::Trusted { lufs: -20.0 });
        let unknown = LoudnessHint::from_sources(None, None, Some(-20.0));
        assert_eq!(unknown, LoudnessHint::Trusted { lufs: -20.0 });
    }

    #[test]
    fn set_trusted_lufs_upgrades_unknown_and_slews_gain() {
        let sr = 48_000;
        let mut n = Normalizer::new(sr, 2, LoudnessHint::Unknown, 0.0);
        n.set_config(true, -14.0);
        n.measure(&stereo_sine(1000.0, db_to_amp(-10.0), sr, 2.0));
        assert!((n.target_gain_db() + 4.0).abs() < 0.1);
        n.apply(&mut vec![1.0f32; sr as usize * 2], 2);
        assert!((n.applied_gain_db() + 4.0).abs() < 0.2);

        n.set_trusted_lufs(-20.0);
        assert!(!n.measuring());
        assert_eq!(n.measured_lufs(), Some(-20.0));
        assert_eq!(n.target_gain_db(), 6.0);
        n.apply(&mut vec![1.0f32; sr as usize * 2], 2);
        assert!((n.applied_gain_db() - 6.0).abs() < 0.2);

        // An already-trusted hint is not overwritten.
        let hint = LoudnessHint::from_sources(Some((6.69, LoudnessMode::UndoAppliedBoost)), None, None);
        let mut yt = Normalizer::new(sr, 2, hint, -6.69);
        yt.set_trusted_lufs(-20.0);
        assert_eq!(yt.target_gain_db(), -6.69);
    }

    #[test]
    fn set_trusted_lufs_preserves_disabled_correction_db() {
        let mut n = Normalizer::new(48_000, 2, LoudnessHint::Unknown, -6.69);
        n.set_config(false, -14.0);
        n.set_trusted_lufs(-20.0);
        assert!((n.target_gain_db() + 6.69).abs() < 1e-4);
    }

    /// Off, the gain is the provider correction alone — exactly what the
    /// engine applied before normalization existed.
    #[test]
    fn disabled_keeps_the_provider_correction() {
        let hint = LoudnessHint::from_sources(Some((6.69, LoudnessMode::UndoAppliedBoost)), None, None);
        let mut n = Normalizer::new(48_000, 2, hint, -6.69);
        n.set_config(false, -23.0);
        assert!((n.target_gain_db() + 6.69).abs() < 1e-4);
    }

    /// On, a trusted YouTube level lands at the target: at -14 it matches
    /// the correction, and a lower target lowers the gain by the same
    /// amount — never re-applying the boost.
    #[test]
    fn enabled_youtube_follows_target() {
        let hint = LoudnessHint::from_sources(Some((6.69, LoudnessMode::UndoAppliedBoost)), None, None);
        let mut n = Normalizer::new(48_000, 2, hint, -6.69);
        n.set_config(true, -14.0);
        assert!((n.target_gain_db() + 6.69).abs() < 1e-3);
        n.set_config(true, -20.0);
        assert!((n.target_gain_db() + 12.69).abs() < 1e-3);
    }

    /// An untagged local track is measured and brought to the target, and
    /// the output really changes when the toggle does.
    #[test]
    fn unknown_track_is_measured() {
        let sr = 48_000;
        let mut n = Normalizer::new(sr, 2, LoudnessHint::Unknown, 0.0);
        n.set_config(true, -23.0);
        assert_eq!(n.target_gain_db(), 0.0, "nothing measured yet");
        let loud = stereo_sine(1000.0, db_to_amp(-10.0), sr, 3.0);
        n.measure(&loud);
        let measured = n.measured_lufs().unwrap();
        assert!((measured + 10.0).abs() < 0.2, "measured {measured}");
        assert!((n.target_gain_db() + 13.0).abs() < 0.2);

        n.set_config(false, -23.0);
        assert_eq!(n.target_gain_db(), 0.0);
    }

    #[test]
    fn meter_freezes_after_the_window() {
        let sr = 8_000;
        let mut n = Normalizer::new(sr, 2, LoudnessHint::Unknown, 0.0);
        n.measure(&stereo_sine(440.0, 0.1, sr, 31.0));
        assert!(!n.measuring());
        assert!(n.measured_lufs().is_some());
    }

    #[test]
    fn gain_is_clamped() {
        let mut n = Normalizer::new(48_000, 2, LoudnessHint::Trusted { lufs: -60.0 }, 0.0);
        n.set_config(true, -6.0);
        assert_eq!(n.target_gain_db(), MAX_GAIN_DB);
        let mut n = Normalizer::new(48_000, 2, LoudnessHint::Trusted { lufs: 0.0 }, 0.0);
        n.set_config(true, -40.0);
        assert_eq!(n.target_gain_db(), MIN_GAIN_DB);
    }

    /// The first buffer snaps to the target; a later change ramps at the
    /// slew rate instead of stepping.
    #[test]
    fn apply_snaps_then_ramps() {
        let sr = 48_000;
        let mut n = Normalizer::new(sr, 2, LoudnessHint::Trusted { lufs: -8.0 }, 0.0);
        n.set_config(true, -14.0);
        let mut buf = vec![1.0f32; 480 * 2];
        n.apply(&mut buf, 2);
        assert!((n.applied_gain_db() + 6.0).abs() < 1e-4);
        assert!((buf[0] - db_to_amp(-6.0)).abs() < 1e-4);

        // Toggle off: 10 ms of audio moves the gain by at most 0.1 dB.
        n.set_config(false, -14.0);
        let mut buf = vec![1.0f32; 480 * 2];
        n.apply(&mut buf, 2);
        assert!((n.applied_gain_db() + 5.9).abs() < 1e-3);
        // A second of audio finishes the ramp.
        let mut buf = vec![1.0f32; 48_000 * 2];
        n.apply(&mut buf, 2);
        assert!(n.applied_gain_db().abs() < 1e-4);
    }
}
