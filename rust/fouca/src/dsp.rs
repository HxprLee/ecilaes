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

//! The DSP chain.
//!
//! v1 ships a bypassable chain: gain, 10-band EQ slots (bypassed by
//! default), reverb slot (bypassed by default), tempo and pitch. Later
//! phases fill in the slots; the parameter surface is frozen now so the
//! Dart facade does not need to change again.

use std::f32::consts::{FRAC_1_SQRT_2, PI};

use crate::dsee::DseeHx;
use crate::wsola::{cents_to_ratio, ratio_to_cents, Wsola};

/// Parameters that the Dart side can push into the chain.
///
/// Every field is a plain `f32`/`bool` so the FFI layer can pass it by
/// value without allocation.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct DspParams {
    /// Linear volume multiplier (1.0 = unity).
    pub volume: f32,
    /// ReplayGain-style track gain in dB.
    pub gain_db: f32,
    /// Master EQ enabled.
    pub eq_enabled: bool,
    /// 10 band gains in dB, ISO octave bands from 31 Hz to 16 kHz.
    pub eq_gains_db: [f32; 10],
    /// Preamp gain in dB applied before the EQ.
    pub eq_preamp_db: f32,
    /// Reverb enabled.
    pub reverb_enabled: bool,
    /// Reverb mix (0.0 = dry, 1.0 = fully wet).
    pub reverb_mix: f32,
    /// Reverb room size (0.0 - 1.0).
    pub reverb_room_size: f32,
    /// Reverb damping (0.0 - 1.0).
    pub reverb_damping: f32,
    /// Playback speed multiplier (tempo + pitch when `sync_pitch` is on).
    pub speed: f32,
    /// Independent pitch offset (cents).
    ///
    /// The meaning depends on `sync_pitch`:
    ///
    /// - Sync on: an *extra* offset applied on top of the pitch shift
    ///   the speed already produced (the decoder reads the source at a
    ///   different rate). Total pitch is
    ///   `speed × 2^(pitch_cents/1200)`, so a caller mirroring the
    ///   speed slider into the pitch slider must send `0` here.
    /// - Sync off: the *absolute* target pitch relative to the source.
    ///   The shifter cancels the speed's own shift, so the total pitch
    ///   is `2^(pitch_cents/1200)` regardless of speed.
    pub pitch_cents: f32,
    /// When true, speed changes also shift pitch (like a turntable).
    pub sync_pitch: bool,
    /// Whether the high-frequency restoration (DSEE HX) stage runs.
    pub dsee_enabled: bool,
    /// Whether per-track loudness normalization is on.
    ///
    /// The chain itself ignores this and `target_lufs`: the decode
    /// session's `Normalizer` reads them, so a live toggle never
    /// rebuilds a filter.
    pub normalization_enabled: bool,
    /// The loudness normalization aims for, in LUFS.
    pub target_lufs: f32,
}

impl Default for DspParams {
    fn default() -> Self {
        Self {
            volume: 1.0,
            gain_db: 0.0,
            eq_enabled: false,
            eq_gains_db: [0.0; 10],
            eq_preamp_db: 0.0,
            reverb_enabled: false,
            reverb_mix: 0.3,
            reverb_room_size: 0.5,
            reverb_damping: 0.5,
            speed: 1.0,
            pitch_cents: 0.0,
            sync_pitch: true,
            dsee_enabled: false,
            normalization_enabled: false,
            target_lufs: -14.0,
        }
    }
}

/// The 10 ISO octave band centre frequencies used by the EQ.
pub const EQ_BAND_FREQUENCIES: [f32; 10] = [
    31.0, 62.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0,
];

/// One biquad filter (peaking EQ, or the decoder's anti-alias lowpass).
#[derive(Debug, Clone, Copy)]
pub(crate) struct Biquad {
    b0: f32,
    b1: f32,
    b2: f32,
    a1: f32,
    a2: f32,
    z1: f32,
    z2: f32,
}

impl Biquad {
    /// A peaking EQ band.
    fn peaking(freq: f32, gain_db: f32, sample_rate: f32, q: f32) -> Self {
        let a = 10f32.powf(gain_db / 40.0);
        let omega = 2.0 * PI * freq / sample_rate;
        let sin_omega = omega.sin();
        let cos_omega = omega.cos();
        let alpha = sin_omega / (2.0 * q);

        let b0 = 1.0 + alpha * a;
        let b1 = -2.0 * cos_omega;
        let b2 = 1.0 - alpha * a;
        let a0 = 1.0 + alpha / a;
        let a1 = -2.0 * cos_omega;
        let a2 = 1.0 - alpha / a;

        Self {
            b0: b0 / a0,
            b1: b1 / a0,
            b2: b2 / a0,
            a1: a1 / a0,
            a2: a2 / a0,
            z1: 0.0,
            z2: 0.0,
        }
    }

    /// A Butterworth lowpass (Q = 1/√2). Used by the decoder stage as
    /// the anti-alias filter before decimation at speed > 1.
    pub(crate) fn lowpass(freq: f32, sample_rate: f32) -> Self {
        let omega = 2.0 * PI * freq / sample_rate;
        let cos_omega = omega.cos();
        let alpha = omega.sin() / (2.0 * FRAC_1_SQRT_2);
        let b0 = (1.0 - cos_omega) / 2.0;
        let b1 = 1.0 - cos_omega;
        let b2 = (1.0 - cos_omega) / 2.0;
        let a0 = 1.0 + alpha;
        let a1 = -2.0 * cos_omega;
        let a2 = 1.0 - alpha;
        Self {
            b0: b0 / a0,
            b1: b1 / a0,
            b2: b2 / a0,
            a1: a1 / a0,
            a2: a2 / a0,
            z1: 0.0,
            z2: 0.0,
        }
    }

    #[inline]
    pub(crate) fn process(&mut self, x: f32) -> f32 {
        let y = self.b0 * x + self.z1;
        self.z1 = self.b1 * x - self.a1 * y + self.z2;
        self.z2 = self.b2 * x - self.a2 * y;
        y
    }

    pub(crate) fn reset(&mut self) {
        self.z1 = 0.0;
        self.z2 = 0.0;
    }
}

/// A simple Schroeder/FreeVerb-style reverb.
///
/// `ponytail:` v1 uses a fixed 4 comb + 2 allpass topology with a 44.1 kHz
/// tuned delay line. Upgrade path: swap in a convolution IR loader when
/// user-supplied impulse responses land.
#[derive(Debug, Clone)]
struct Reverb {
    combs: [Comb; 4],
    allpasses: [AllPass; 2],
}

const COMB_TUNINGS: [usize; 4] = [1116, 1188, 1277, 1356];
const ALLPASS_TUNINGS: [usize; 2] = [556, 441];

#[derive(Debug, Clone)]
struct Comb {
    buffer: Vec<f32>,
    index: usize,
    feedback: f32,
    damp1: f32,
    damp2: f32,
}

impl Comb {
    fn new(size: usize, feedback: f32) -> Self {
        Self {
            buffer: vec![0.0; size],
            index: 0,
            feedback,
            damp1: 0.0,
            damp2: 0.0,
        }
    }

    #[inline]
    fn process(&mut self, input: f32) -> f32 {
        let output = self.buffer[self.index];
        self.damp1 = output * (1.0 - self.damp2) + self.damp2 * self.damp1;
        self.damp2 = output * self.damp2 + self.damp1 * 0.0;
        self.buffer[self.index] = input + self.damp1 * self.feedback;
        self.index = (self.index + 1) % self.buffer.len();
        output
    }
}

#[derive(Debug, Clone)]
struct AllPass {
    buffer: Vec<f32>,
    index: usize,
    feedback: f32,
}

impl AllPass {
    fn new(size: usize, feedback: f32) -> Self {
        Self {
            buffer: vec![0.0; size],
            index: 0,
            feedback,
        }
    }

    #[inline]
    fn process(&mut self, input: f32) -> f32 {
        let buffered = self.buffer[self.index];
        let output = -input + buffered;
        self.buffer[self.index] = input + buffered * self.feedback;
        self.index = (self.index + 1) % self.buffer.len();
        output
    }
}

impl Reverb {
    fn new(room_size: f32, damping: f32) -> Self {
        let feedback = 0.7 + room_size.clamp(0.0, 1.0) * 0.28;
        let damp = damping.clamp(0.0, 1.0) * 0.4;

        let mut combs = std::array::from_fn(|i| {
            let mut c = Comb::new(COMB_TUNINGS[i], feedback);
            c.damp2 = damp;
            c
        });
        let allpasses = std::array::from_fn(|i| AllPass::new(ALLPASS_TUNINGS[i], 0.5));

        // `std::array::from_fn` cannot capture mutable state, so rebuild the
        // comb damping explicitly.
        for c in combs.iter_mut() {
            c.damp2 = damp;
        }

        Self { combs, allpasses }
    }

    #[inline]
    fn process(&mut self, input: f32) -> f32 {
        let mut output = 0.0;
        for comb in self.combs.iter_mut() {
            output += comb.process(input);
        }
        output *= 0.25;

        for ap in self.allpasses.iter_mut() {
            output = ap.process(output);
        }
        output
    }

    fn reset(&mut self) {
        for c in self.combs.iter_mut() {
            c.buffer.fill(0.0);
            c.index = 0;
        }
        for a in self.allpasses.iter_mut() {
            a.buffer.fill(0.0);
            a.index = 0;
        }
    }
}

/// The full processing chain applied to decoded audio.
#[derive(Debug, Clone)]
pub struct DspChain {
    params: DspParams,
    filters: Vec<Biquad>,
    preamp: Option<Biquad>,
    reverb: Option<Reverb>,
    /// The pitch shifter.
    ///
    /// `None` when the pitch does not need shifting, so the common case
    /// (unity pitch) costs nothing.
    wsola: Option<Wsola>,
    /// The ratio the shifter was last configured with.
    /// The high-frequency restoration stage.
    ///
    /// Built on first use and kept across chunks, because its overlap-add
    /// and lattice state must survive chunk boundaries. `None` when it has
    /// never been enabled, so the common case costs nothing.
    dsee: Option<DseeHx>,
    /// The last enabled state that was logged, so only transitions print.
    dsee_last_enabled: bool,
    sample_rate: f32,
    channels: usize,
}

impl DspChain {
    /// Builds a chain for the given output format.
    pub fn new(sample_rate: f32, channels: usize) -> Self {
        Self {
            params: DspParams::default(),
            filters: Vec::new(),
            preamp: None,
            reverb: None,
            wsola: None,
            dsee: None,
            dsee_last_enabled: false,
            sample_rate,
            channels,
        }
    }

    /// Replaces the parameters and rebuilds any filter that depends on them.
    pub fn set_params(&mut self, params: DspParams) {
        // Boundary sanitization, mirroring the worker's: a non-finite
        // pitch would propagate NaN into the shifter ratio and poison
        // its positions permanently. The worker already sanitizes;
        // this keeps direct chain callers (tests, future paths) safe.
        let mut params = params;
        params.pitch_cents = if params.pitch_cents.is_finite() {
            params.pitch_cents.clamp(-2400.0, 2400.0)
        } else {
            0.0
        };
        params.speed = if params.speed.is_finite() {
            params.speed.clamp(0.25, 4.0)
        } else {
            1.0
        };
        let needs_rebuild = self.params.eq_enabled != params.eq_enabled
            || self.params.eq_gains_db != params.eq_gains_db
            || self.params.eq_preamp_db != params.eq_preamp_db
            || self.params.reverb_enabled != params.reverb_enabled
            || self.params.reverb_room_size != params.reverb_room_size
            || self.params.reverb_damping != params.reverb_damping;

        self.params = params;

        if needs_rebuild {
            self.rebuild();
        }

        self.sync_pitch_shifter();
        self.sync_dsee();
    }

    /// Builds the DSEE stage the first time it is enabled.
    ///
    /// The stage is kept once built, so toggling it back on does not
    /// discard the overlap-add history it accrued. Disabling it only
    /// bypasses the stage; `reset()` clears it on seek.
    fn sync_dsee(&mut self) {
        // Only a transition is worth a line: `set_params` runs for every
        // DSP push, and logging each one would flood the output.
        if self.params.dsee_enabled == self.dsee_last_enabled {
            return;
        }
        let was_enabled = self.dsee_last_enabled;
        self.dsee_last_enabled = self.params.dsee_enabled;
        if self.params.dsee_enabled {
            crate::flog!(1, "dsee: enabling at {:.0} Hz", self.sample_rate);
            match self.dsee.as_mut() {
                // Re-enabling: the stage was bypassed, so it did not advance
                // and its queue still holds audio from before the disable.
                // Splicing that in would be a jump backwards, so start clean.
                Some(d) if !was_enabled => d.reset(),
                Some(_) => {}
                None => {
                    self.dsee = Some(DseeHx::new(
                        self.sample_rate.round() as u32,
                        self.channels,
                    ))
                }
            }
        } else {
            crate::flog!(1, "dsee: disabled (bypassed, state kept)");
        }
    }

    /// Configures the pitch shifter for the current parameters.
    ///
    /// The decoder applies the speed by reading the source at a different
    /// rate, which shifts the pitch along with the tempo. That is the
    /// "sync" behaviour, and it is what the speed slider wants.
    ///
    /// The user's pitch request is a pitch control in its own right, so
    /// it is always applied. The difference is what happens to the
    /// speed's own pitch shift:
    ///
    /// - With sync off, the pitch has to be independent of the speed, so
    ///   the shifter undoes the pitch the speed produced and applies the
    ///   requested offset on top of the original pitch.
    /// - With sync on, the speed's pitch shift is kept — that is what
    ///   "sync" means — and the requested offset is applied on top of it.
    ///
    /// Zeroing the request when sync is on would make the pitch slider a
    /// no-op, because sync is on by default.
    fn sync_pitch_shifter(&mut self) {
        // The pitch the speed change already produced, in cents.
        // Sanitized defensively: `ratio_to_cents(0.0)` is `-inf`, which
        // would poison the shifter ratio for every later chunk.
        let speed = if self.params.speed.is_finite() {
            self.params.speed.clamp(0.25, 4.0)
        } else {
            1.0
        };
        let speed_pitch = ratio_to_cents(speed);

        // The offset the shifter still has to apply.
        let offset = if self.params.sync_pitch {
            self.params.pitch_cents
        } else {
            self.params.pitch_cents - speed_pitch
        };

        let ratio = cents_to_ratio(offset);
        if (ratio - 1.0).abs() < 1e-4 {
            self.wsola = None;
            return;
        }

        if self.wsola.is_none() {
            self.wsola = Some(Wsola::new(self.sample_rate, self.channels));
        }
        if let Some(w) = self.wsola.as_mut() {
            w.set_ratio(ratio);
        }
    }

    /// Current parameters.
    pub fn params(&self) -> DspParams {
        self.params
    }

    /// Rebuilds the EQ filters and reverb from the current parameters.
    pub fn rebuild(&mut self) {
        self.filters.clear();
        self.preamp = None;

        if self.params.eq_enabled {
            if self.params.eq_preamp_db.abs() > f32::EPSILON {
                self.preamp = Some(Biquad::peaking(
                    1000.0,
                    self.params.eq_preamp_db,
                    self.sample_rate,
                    0.707,
                ));
            }
            for (i, freq) in EQ_BAND_FREQUENCIES.iter().enumerate() {
                let gain = self.params.eq_gains_db[i];
                if gain.abs() <= f32::EPSILON {
                    continue;
                }
                self.filters.push(Biquad::peaking(*freq, gain, self.sample_rate, 1.41));
            }
        }

        self.reverb = if self.params.reverb_enabled {
            Some(Reverb::new(self.params.reverb_room_size, self.params.reverb_damping))
        } else {
            None
        };
    }

    /// How many frames the chain delays its input by.
    ///
    /// DSEE delays by its overlap-add queue and the pitch shifter by
    /// its analysis lookahead; both can be active at once, so the
    /// latencies add. The caller feeds this many frames of silence at
    /// end of stream so the tail is not dropped.
    pub fn latency_frames(&self) -> usize {
        let dsee = match self.dsee.as_ref() {
            Some(d) if self.params.dsee_enabled => d.latency_frames(),
            _ => 0,
        };
        let wsola = self.wsola.as_ref().map(|w| w.latency_frames()).unwrap_or(0);
        dsee + wsola
    }

    /// Clears all filter state (used on seek).
    pub fn reset(&mut self) {
        for f in self.filters.iter_mut() {
            f.reset();
        }
        if let Some(p) = self.preamp.as_mut() {
            p.reset();
        }
        if let Some(r) = self.reverb.as_mut() {
            r.reset();
        }
        if let Some(w) = self.wsola.as_mut() {
            w.reset();
        }
        if let Some(d) = self.dsee.as_mut() {
            d.reset();
        }
    }

    /// Processes an interleaved buffer in place.
    pub fn process_interleaved(&mut self, buffer: &mut [f32]) {
        if buffer.is_empty() || self.channels == 0 {
            return;
        }

        // The pitch shift happens first, so the EQ and the reverb see the
        // shifted signal.
        if let Some(w) = self.wsola.as_mut() {
            let shifted = w.process(buffer);
            // The shifter returns exactly as many frames as it was given.
            // On a mismatch, copy the shifted prefix and zero the tail:
            // leaving the input in place would play the suffix unshifted
            // (part-shifted audio), which is what the guard must prevent.
            let frames = (shifted.len() / self.channels).min(buffer.len() / self.channels);
            if frames > 0 {
                buffer[..frames * self.channels]
                    .copy_from_slice(&shifted[..frames * self.channels]);
            }
            if frames * self.channels < buffer.len() {
                buffer[frames * self.channels..].fill(0.0);
            }
        }

        // The high-frequency restoration runs after the pitch shift, so
        // it extends the signal the listener actually hears.
        if self.params.dsee_enabled {
            if let Some(d) = self.dsee.as_mut() {
                d.process_interleaved(buffer);
            }
        }

        let volume = self.params.volume.clamp(0.0, 4.0);
        let gain = 10f32.powf(self.params.gain_db.clamp(-60.0, 12.0) / 20.0);
        let makeup = volume * gain;

        // Per-channel gain state so the reverb can mix wet/dry.
        let wet = self.params.reverb_mix.clamp(0.0, 1.0);

        for frame in buffer.chunks_exact_mut(self.channels) {
            // Preamp -> EQ cascade (applied identically to each channel).
            if self.preamp.is_some() || !self.filters.is_empty() {
                for sample in frame.iter_mut() {
                    let mut v = *sample;
                    if let Some(p) = self.preamp.as_mut() {
                        v = p.process(v);
                    }
                    for f in self.filters.iter_mut() {
                        v = f.process(v);
                    }
                    *sample = v;
                }
            }

            if let Some(reverb) = self.reverb.as_mut() {
                // Mono-sum for the reverb input keeps the tail stable.
                let mono: f32 = frame.iter().sum::<f32>() / self.channels as f32;
                let wet_signal = reverb.process(mono);
                for sample in frame.iter_mut() {
                    *sample = *sample * (1.0 - wet) + wet_signal * wet;
                }
            }

            for sample in frame.iter_mut() {
                *sample *= makeup;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sine(freq: f32, sample_rate: f32, frames: usize, channels: usize) -> Vec<f32> {
        let mut out = Vec::with_capacity(frames * channels);
        for i in 0..frames {
            let t = i as f32 / sample_rate;
            let v = (2.0 * PI * freq * t).sin();
            for _ in 0..channels {
                out.push(v);
            }
        }
        out
    }

    #[test]
    fn bypass_chain_is_transparent() {
        let sr = 44100.0;
        let mut chain = DspChain::new(sr, 2);
        let mut data = sine(1000.0, sr, 512, 2);
        let original = data.clone();
        chain.process_interleaved(&mut data);
        for (a, b) in data.iter().zip(original.iter()) {
            assert!((a - b).abs() < 1e-6, "bypass changed the signal");
        }
    }

    #[test]
    fn volume_scales_amplitude() {
        let sr = 44100.0;
        let mut chain = DspChain::new(sr, 1);
        let mut params = chain.params();
        params.volume = 0.5;
        chain.set_params(params);

        let mut data = vec![1.0f32; 128];
        chain.process_interleaved(&mut data);
        assert!((data[0] - 0.5).abs() < 1e-6);
    }

    #[test]
    fn eq_boosts_target_band() {
        let sr = 44100.0;
        let mut chain = DspChain::new(sr, 1);
        let mut params = chain.params();
        params.eq_enabled = true;
        params.eq_gains_db = [0.0, 0.0, 0.0, 0.0, 0.0, 12.0, 0.0, 0.0, 0.0, 0.0];
        chain.set_params(params);

        let mut data = sine(1000.0, sr, 4096, 1);
        chain.process_interleaved(&mut data);
        let tail = &data[2048..];
        let peak = tail.iter().fold(0.0f32, |acc, v| acc.max(v.abs()));
        assert!(peak > 1.5, "1 kHz boost did not raise the peak: {peak}");
    }

    #[test]
    fn tempo_change_preserves_frame_count() {
        // Tempo is applied at the source level (file reader) in v1, so the
        // chain itself must not alter the buffer length.
        let sr = 44100.0;
        let mut chain = DspChain::new(sr, 2);
        let mut data = sine(440.0, sr, 1000, 2);
        chain.process_interleaved(&mut data);
        assert_eq!(data.len(), 2000);
    }

    #[test]
    fn independent_pitch_raises_the_frequency() {
        let sr = 44100.0;
        let mut chain = DspChain::new(sr, 1);
        let mut params = chain.params();
        // Sync off: the pitch is independent of the speed.
        params.sync_pitch = false;
        params.pitch_cents = 1200.0;
        chain.set_params(params);

        let mut data = sine(440.0, sr, 44100, 1);
        chain.process_interleaved(&mut data);

        // Count the zero crossings to estimate the fundamental.
        let window = &data[8192..];
        let mut crossings = 0usize;
        for i in 1..window.len() {
            if (window[i - 1] < 0.0) != (window[i] < 0.0) {
                crossings += 1;
            }
        }
        let measured = crossings as f32 * sr / 2.0 / window.len() as f32;

        assert!(
            (820.0..=940.0).contains(&measured),
            "expected ~880 Hz, measured {measured}"
        );
    }

    #[test]
    fn sync_pitch_keeps_the_users_pitch_request() {
        // With sync on, the speed multiplier shifts the pitch as well
        // (like a turntable). The user's pitch request is a pitch control
        // in its own right, so it is applied on top of that: an octave up
        // on top of the speed's own shift.
        //
        // The old behaviour threw the request away, which made the pitch
        // slider a no-op whenever sync was on — and sync is on by default.
        let sr = 44100.0;
        let mut chain = DspChain::new(sr, 1);
        let mut params = chain.params();
        params.sync_pitch = true;
        params.speed = 2.0;
        params.pitch_cents = 1200.0;
        chain.set_params(params);

        let mut data = sine(440.0, sr, 44100, 1);
        chain.process_interleaved(&mut data);

        let window = &data[8192..];
        let mut crossings = 0usize;
        for i in 1..window.len() {
            if (window[i - 1] < 0.0) != (window[i] < 0.0) {
                crossings += 1;
            }
        }
        let measured = crossings as f32 * sr / 2.0 / window.len() as f32;

        // The chain shifts by the requested octave: 440 -> 880.
        assert!(
            (820.0..=940.0).contains(&measured),
            "the chain must apply the requested pitch, measured {measured}"
        );
    }

    #[test]
    fn a_zero_pitch_request_leaves_the_pitch_alone_with_sync_on() {
        // The common case: sync is on and the slider sits at 1.0, so the
        // chain must not touch the pitch at all.
        let sr = 44100.0;
        let mut chain = DspChain::new(sr, 1);
        let mut params = chain.params();
        params.sync_pitch = true;
        params.speed = 2.0;
        params.pitch_cents = 0.0;
        chain.set_params(params);

        let mut data = sine(440.0, sr, 44100, 1);
        chain.process_interleaved(&mut data);

        let window = &data[8192..];
        let mut crossings = 0usize;
        for i in 1..window.len() {
            if (window[i - 1] < 0.0) != (window[i] < 0.0) {
                crossings += 1;
            }
        }
        let measured = crossings as f32 * sr / 2.0 / window.len() as f32;

        assert!(
            (400.0..=480.0).contains(&measured),
            "the chain must not shift the pitch, measured {measured}"
        );
    }

    #[test]
    fn independent_pitch_undoes_the_speed_pitch_shift() {
        // With sync off, the speed change shifts the pitch at the decoder
        // stage. The shifter undoes that and applies the requested
        // offset, so the pitch ends up where the user asked for it.
        let sr = 44100.0;
        let mut chain = DspChain::new(sr, 1);
        let mut params = chain.params();
        params.sync_pitch = false;
        params.speed = 2.0;
        params.pitch_cents = 0.0;
        chain.set_params(params);

        let mut data = sine(440.0, sr, 44100, 1);
        chain.process_interleaved(&mut data);

        let window = &data[8192..];
        let mut crossings = 0usize;
        for i in 1..window.len() {
            if (window[i - 1] < 0.0) != (window[i] < 0.0) {
                crossings += 1;
            }
        }
        let measured = crossings as f32 * sr / 2.0 / window.len() as f32;

        // Twice the speed doubled the pitch; the shifter has to undo
        // that, so the signal ends up an octave down.
        //
        // The zero-crossing count is coarse at low frequencies: at 220 Hz
        // one period spans 200 samples, so the measurement carries a few
        // percent of error.
        assert!(
            (205.0..=240.0).contains(&measured),
            "expected ~220 Hz, measured {measured}"
        );
    }

    #[test]
    fn dsee_off_is_transparent() {
        let sr = 44100.0;
        let mut chain = DspChain::new(sr, 2);
        assert!(!chain.params().dsee_enabled);
        let mut data = sine(1000.0, sr, 1024, 2);
        let original = data.clone();
        chain.process_interleaved(&mut data);
        for (a, b) in data.iter().zip(original.iter()) {
            assert!((a - b).abs() < 1e-6, "dsee off changed the signal");
        }
    }

    #[test]
    fn dsee_reenable_starts_from_clean_state() {
        let sr = 44100.0;
        let mut chain = DspChain::new(sr, 2);
        let mut on = chain.params();
        on.dsee_enabled = true;
        chain.set_params(on);
        chain.process_interleaved(&mut sine(1000.0, sr, 4096, 2));

        // Leave audio queued in the stage, then disable it.
        let mut off = chain.params();
        off.dsee_enabled = false;
        chain.set_params(off);
        let mut data = sine(1000.0, sr, 512, 2);
        chain.process_interleaved(&mut data);

        // Re-enabling must not splice the pre-disable queue back in.
        chain.set_params(on);
        assert!(chain.dsee.is_some());
        let mut after = vec![0.5f32; 512 * 2];
        chain.process_interleaved(&mut after);
        // A clean stage is primed with silence: the first hop of output is
        // the input's own dry path, with no stale tail on top.
        assert!(after.iter().all(|s| s.abs() <= 0.75), "a stale tail leaked in");
    }

    #[test]
    fn dsee_on_preserves_length_and_enables_the_stage() {
        let sr = 44100.0;
        let mut chain = DspChain::new(sr, 2);
        let mut params = chain.params();
        params.dsee_enabled = true;
        chain.set_params(params);
        assert!(chain.dsee.is_some(), "the stage was not built");

        let mut data = sine(1000.0, sr, 4096, 2);
        let frames = data.len() / 2;
        chain.process_interleaved(&mut data);
        assert_eq!(data.len() / 2, frames);
    }

    #[test]
    fn unity_pitch_keeps_the_signal_untouched() {
        let sr = 44100.0;
        let mut chain = DspChain::new(sr, 2);
        let mut params = chain.params();
        params.sync_pitch = false;
        params.pitch_cents = 0.0;
        chain.set_params(params);

        let mut data = sine(440.0, sr, 1024, 2);
        let original = data.clone();
        chain.process_interleaved(&mut data);

        for (a, b) in data.iter().zip(original.iter()) {
            assert!((a - b).abs() < 1e-6, "unity pitch must not change the signal");
        }
    }
}
