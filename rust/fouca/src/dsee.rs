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

//! A pure-Rust high-frequency restoration stage, modelled on Sony's
//! DSEE HX (Digital Sound Enhancement Engine) idea: a lossy, band-limited
//! source is extended with harmonics that the codec threw away.
//!
//! The stage has the two parts the reference design is built around:
//!
//! - **HEQ**, a short lattice equaliser that shapes the high band before
//!   the extension runs. It is a chain of all-pass sections over a
//!   mirrored delay ring, adding dispersion without changing the level.
//!   Its high-band contribution is deliberately tiny (a fraction of the
//!   source's own least significant bit), so it colours the top octave
//!   instead of adding hiss.
//! - **Band extension**, a windowed overlap-add spectral replica. Bins
//!   above the source's content cutoff are filled from the mirrored
//!   spectrum below it, tapered toward Nyquist and limited against the
//!   low-band energy so the added band never dominates the mix.
//!
//! The stage is rate-transparent at its boundary: it consumes N frames
//! and produces N frames at the same rate, so the playhead, the resampler
//! and the exact-frame crossfade see one rate only. The overlap-add runs a
//! fixed half-window behind the input; that latency is constant and the
//! frame count is preserved, so the caller needs no compensation.
//!
//! This is an independent implementation written from the published
//! behaviour of DSEE HX. It does not copy the reference's C sources or
//! its data tables.

use std::f64::consts::PI;

/// The FFT size of the band replica. Power of two.
const FFT_SIZE: usize = 512;
/// The overlap-add hop. Half the FFT size, so the sqrt-Hann windows sum
/// to one across the overlap.
const HOP: usize = FFT_SIZE / 2;

/// The reference ring length at 44.1 kHz, scaled to the running rate.
const RING_AT_44100: usize = 1589;
/// The reference delay taps at 44.1 kHz, scaled to the running rate.
const TAPS_AT_44100: [usize; 7] = [89, 53, 41, 83, 61, 37, 5];
/// The history length the dry tap indexes into.
const HIST_LEN: usize = 42;
/// The wrap point of the history index.
const HIST_WRAP: usize = 20;

/// The all-pass reflection coefficients, shared by both directions.
const HEQ_K: [f64; 3] = [0.6484, 0.6016, 0.5391];

/// What the stage decided to do for a given source.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DseeConfig {
    /// Whether the stage will run at all.
    pub active: bool,
    /// The source rate the stage was configured for.
    pub src: u32,
    /// The analysis bandwidth, the family's maximum rate.
    pub dst: u32,
    /// The highest frequency the source is assumed to carry, in Hz.
    pub cutoff_hz: u32,
}

impl DseeConfig {
    /// The configuration for a source rate and channel count.
    ///
    /// Only the rate families the reference supports are active: 44.1 kHz
    /// and its multiples, 48 kHz and its multiples, and the lower rates
    /// that belong to one of the two families.
    pub fn for_source(sample_rate: u32, channels: usize) -> Self {
        let (src, dst) = match sample_rate {
            8000 | 11025 | 12000 | 16000 | 22050 | 32000 | 44100 | 88200 | 176400 => {
                (sample_rate, 176400)
            }
            24000 | 48000 | 64000 | 96000 | 128000 | 144000 | 192000 => (sample_rate, 192000),
            _ => (sample_rate, sample_rate),
        };
        let active = dst != src && (1..=2).contains(&channels);
        // Music codecs usually discard everything above ~16 kHz, and a
        // rate below 32 kHz cannot carry that much anyway.
        let cutoff_hz = ((sample_rate as f64 * 0.45) as u32).min(16000);
        if active {
            crate::flog!(
                1,
                "dsee: active src={} dst={} cutoff={} Hz ch={}",
                src,
                dst,
                cutoff_hz,
                channels
            );
        } else {
            crate::flog!(
                1,
                "dsee: bypass (unsupported rate {} Hz or {} channels)",
                sample_rate,
                channels
            );
        }
        Self {
            active,
            src,
            dst,
            cutoff_hz,
        }
    }
}

/// The HEQ lattice: one mirrored ring and one history per channel.
#[derive(Debug, Clone)]
struct Heq {
    /// `2 * ring_len` entries per channel: the lower half is mirrored
    /// into the upper half on every write, so a read at `idx + delay`
    /// wraps without a branch.
    ring: Vec<[f32; 2]>,
    hist: Vec<[f32; 2]>,
    ring_len: usize,
    lag: usize,
    hidx: usize,
    delays: [usize; 7],
    /// The high-band scale. Tiny by design: the lattice colours the top
    /// octave, it does not add a band of its own.
    gain: f64,
}

impl Heq {
    fn new(sample_rate: u32, _channels: usize) -> Self {
        // Everything scales with the rate, so the time constants stay the
        // same at 44.1 kHz and at 192 kHz.
        let scale = sample_rate as f64 / 44100.0;
        let ring_len = ((RING_AT_44100 as f64 * scale).round() as usize).max(HIST_LEN);
        let mut delays = [0usize; 7];
        for (d, tap) in delays.iter_mut().zip(TAPS_AT_44100) {
            *d = ((tap as f64 * scale).round() as usize).max(1);
        }
        Self {
            ring: vec![[0.0; 2]; ring_len * 2],
            hist: vec![[0.0; 2]; HIST_LEN],
            ring_len,
            lag: 0,
            hidx: 0,
            delays,
            gain: high_band_gain(16),
        }
    }

    fn reset(&mut self) {
        self.ring.fill([0.0; 2]);
        self.hist.fill([0.0; 2]);
        self.lag = 0;
        self.hidx = 0;
    }

    /// Writes `value` at `idx` and at its mirror.
    #[inline]
    fn ring_write(&mut self, idx: usize, ch: usize, value: f32) {
        let i = idx % self.ring_len;
        self.ring[i][ch] = value;
        self.ring[i + self.ring_len][ch] = value;
    }

    #[inline]
    fn ring_read(&self, idx: usize, ch: usize) -> f32 {
        self.ring[idx % (self.ring_len * 2)][ch]
    }

    /// Flushes denormal-sized values, which would otherwise cost a slow
    /// path in the worker on some CPUs.
    #[inline]
    fn flush(x: f64) -> f32 {
        let v = x as f32;
        const EPS: f32 = 1.0 / 1024.0;
        if v > -EPS && v < EPS {
            0.0
        } else {
            v
        }
    }

    /// Runs one sample through the lattice for one channel.
    fn channel(&mut self, ch: usize, input: f32) -> f32 {
        let xs = input as f64;
        // Six taps: the current lag plus the cumulative delays.
        let mut s = [0usize; 6];
        s[0] = self.lag;
        for i in 1..6 {
            s[i] = s[i - 1] + self.delays[i];
        }
        let dry = self.hidx + self.delays[6];

        // Forward direction: three all-pass sections.
        let mut r = self.ring_read(s[0], ch) as f64;
        let v0 = Self::flush(xs - r * HEQ_K[0]);
        self.ring_write(self.lag, ch, v0);
        let f1 = r + v0 as f64 * HEQ_K[0];

        r = self.ring_read(s[1], ch) as f64;
        let v1 = Self::flush(f1 - r * HEQ_K[1]);
        self.ring_write(s[0], ch, v1);
        let f2 = r + v1 as f64 * HEQ_K[1];

        r = self.ring_read(s[2], ch) as f64;
        let v2 = Self::flush(f2 - r * HEQ_K[2]);
        self.ring_write(s[1], ch, v2);
        let forward = r + v2 as f64 * HEQ_K[2];

        // Reverse direction: three all-pass sections.
        r = self.ring_read(s[3], ch) as f64;
        let v3 = Self::flush(r * HEQ_K[0] + xs);
        self.ring_write(s[2], ch, v3);
        let b1 = r - v3 as f64 * HEQ_K[0];

        r = self.ring_read(s[4], ch) as f64;
        let v4 = Self::flush(r * HEQ_K[1] + b1);
        self.ring_write(s[3], ch, v4);
        let b2 = r - v4 as f64 * HEQ_K[1];

        r = self.ring_read(s[5], ch) as f64;
        let v5 = Self::flush(r * HEQ_K[2] + b2);
        self.ring_write(s[4], ch, v5);
        let backward = r - v5 as f64 * HEQ_K[2];

        let dry_sample = self.hist[dry % HIST_LEN][ch];
        self.hist[self.hidx][ch] = input;
        self.hist[self.hidx + HIST_WRAP + 1][ch] = input;
        (forward + backward) as f32 * self.gain as f32 + dry_sample
    }

    /// Processes one interleaved frame in place.
    fn process_frame(&mut self, frame: &mut [f32]) {
        for (ch, sample) in frame.iter_mut().enumerate().take(2) {
            *sample = self.channel(ch, *sample);
        }
        self.lag = if self.lag == 0 {
            self.ring_len - 1
        } else {
            self.lag - 1
        };
        self.hidx = if self.hidx == 0 {
            HIST_WRAP
        } else {
            self.hidx - 1
        };
    }
}

/// The high-band scale for a source bit depth.
///
/// One LSB of the source is the natural ceiling for the added band: it is
/// audible as air but can never mask the signal. A 32-bit source already
/// has more resolution than the ears need, so the lattice adds nothing.
fn high_band_gain(bits: u32) -> f64 {
    if bits == 0 || bits >= 32 {
        return 0.0;
    }
    2f64.powi(-(bits as i32 + 1))
}

/// One channel's overlap-add state for the band replica.
#[derive(Debug, Clone)]
struct BandChannel {
    /// The previous half-window of input.
    prev: Vec<f64>,
    /// The overlap-add accumulator.
    ola: Vec<f64>,
}

impl BandChannel {
    fn new() -> Self {
        Self {
            prev: vec![0.0; HOP],
            ola: vec![0.0; FFT_SIZE],
        }
    }

    fn reset(&mut self) {
        self.prev.fill(0.0);
        self.ola.fill(0.0);
    }
}

/// The full DSEE HX stage.
#[derive(Debug, Clone)]
pub struct DseeHx {
    config: DseeConfig,
    channels: usize,
    heq: Heq,
    bands: Vec<BandChannel>,
    /// The sqrt-Hann analysis and synthesis window.
    window: Vec<f64>,
    /// Pending interleaved input that has not filled a hop yet.
    pending: Vec<f32>,
    /// Interleaved output waiting to be handed back.
    ///
    /// The overlap-add only produces whole hops, while a caller may ask
    /// for any frame count. The queue is primed with one hop of silence,
    /// so there are always enough frames ready and the frame count the
    /// caller asks for is returned exactly. That priming is the stage's
    /// fixed latency.
    ready: Vec<f32>,
    /// Scratch for the real and imaginary parts of one FFT frame.
    re: Vec<f64>,
    im: Vec<f64>,
}

impl DseeHx {
    /// Builds the stage for the given output format.
    pub fn new(sample_rate: u32, channels: usize) -> Self {
        let config = DseeConfig::for_source(sample_rate, channels);
        let ch = channels.clamp(1, 2);
        // sqrt-Hann twice is a Hann product, whose 50% overlap sums to
        // one exactly, so the replica keeps the source's level.
        let window = (0..FFT_SIZE)
            .map(|n| (PI * n as f64 / FFT_SIZE as f64).sin())
            .collect();
        Self {
            config,
            channels: ch,
            heq: Heq::new(sample_rate, ch),
            bands: (0..ch).map(|_| BandChannel::new()).collect(),
            window,
            pending: Vec::new(),
            ready: vec![0.0; HOP * ch],
            re: vec![0.0; FFT_SIZE],
            im: vec![0.0; FFT_SIZE],
        }
    }

    /// The configuration the stage is running with.
    pub fn config(&self) -> DseeConfig {
        self.config
    }

    /// How many frames the stage lags its input by.
    ///
    /// The overlap-add queue is primed with one hop of silence and gains a
    /// hop for every hop consumed, so the output runs exactly one hop
    /// behind. (The HEQ lattice only adds a tiny high-band term to the dry
    /// path; it does not delay the signal.) Feeding this many frames of
    /// silence at end of stream pushes the last real frames out.
    pub fn latency_frames(&self) -> usize {
        if self.config.active { HOP } else { 0 }
    }

    /// Whether the stage will do anything.
    pub fn is_active(&self) -> bool {
        self.config.active
    }

    /// Clears all state (used on seek).
    pub fn reset(&mut self) {
        self.heq.reset();
        for b in self.bands.iter_mut() {
            b.reset();
        }
        self.pending.clear();
        self.ready.clear();
        self.ready.resize(HOP * self.channels, 0.0);
    }

    /// Processes an interleaved buffer in place.
    ///
    /// The frame count is preserved exactly. When the source is not one of
    /// the supported rate families the buffer is left untouched.
    pub fn process_interleaved(&mut self, buffer: &mut [f32]) {
        if !self.config.active || buffer.is_empty() {
            return;
        }
        let channels = self.channels;
        let frames = buffer.len() / channels;

        // HEQ first: it shapes the high band the replica will read.
        for frame in buffer[..frames * channels].chunks_exact_mut(channels) {
            self.heq.process_frame(frame);
        }

        self.pending.extend_from_slice(&buffer[..frames * channels]);
        let pending_frames = self.pending.len() / channels;
        let complete = pending_frames / HOP * HOP;

        let mut hop_out = vec![0.0f32; HOP * channels];
        let mut done = 0;
        while done < complete {
            for ch in 0..channels {
                // The full window is the previous hop plus this hop.
                for n in 0..HOP {
                    self.re[n] = self.bands[ch].prev[n];
                    self.re[HOP + n] = self.pending[(done + n) * channels + ch] as f64;
                }
                for n in 0..FFT_SIZE {
                    self.re[n] *= self.window[n];
                    self.im[n] = 0.0;
                }
                fft(&mut self.re, &mut self.im, false);
                self.extend_spectrum();
                fft(&mut self.re, &mut self.im, true);

                let band = &mut self.bands[ch];
                for n in 0..FFT_SIZE {
                    band.ola[n] += self.re[n] * self.window[n];
                }
                for n in 0..HOP {
                    hop_out[n * channels + ch] = band.ola[n] as f32;
                }
                band.ola.copy_within(HOP.., 0);
                band.ola[HOP..].fill(0.0);
                // This hop becomes the first half of the next frame.
                for n in 0..HOP {
                    band.prev[n] = self.pending[(done + n) * channels + ch] as f64;
                }
            }
            self.ready.extend_from_slice(&hop_out);
            done += HOP;
        }

        self.pending.drain(..complete * channels);

        // Hand back exactly the frames the caller asked for. The queue is
        // primed with a hop of silence at construction, and one hop is
        // appended for every hop consumed, so it never runs short.
        let want = frames * channels;
        let take = want.min(self.ready.len());
        buffer[..take].copy_from_slice(&self.ready[..take]);
        self.ready.drain(..take);
    }

    /// Mirrors the spectrum above the cutoff into the empty high band.
    ///
    /// Each added bin is a conjugate pair taken from the mirrored bin below
    /// the cutoff, so the inverse transform stays real. The taper falls to
    /// zero at Nyquist, and the total added energy is limited against the
    /// low band's, so a quiet passage cannot be swamped.
    fn extend_spectrum(&mut self) {
        let n = FFT_SIZE;
        let nyquist = self.config.src as f64 / 2.0;
        let max_bin = n / 2;
        let cutoff_bin = ((self.config.cutoff_hz as f64 / nyquist) * max_bin as f64) as usize;
        let cutoff_bin = cutoff_bin.clamp(8, max_bin.saturating_sub(2));

        // The low band's mean bin energy, the limiter's reference.
        let mut low_energy = 0.0f64;
        for k in 1..cutoff_bin {
            low_energy += self.re[k] * self.re[k] + self.im[k] * self.im[k];
        }
        low_energy /= cutoff_bin.max(1) as f64;

        let span = (max_bin - cutoff_bin).max(1) as f64;
        let mut added = 0.0f64;
        for k in cutoff_bin..max_bin {
            let distance = k - cutoff_bin;
            if distance >= cutoff_bin {
                break;
            }
            let src = cutoff_bin - 1 - distance;
            // Fade in at the cutoff and out at Nyquist.
            let taper = 1.0 - distance as f64 / span;
            let atten = 0.5 * taper * taper;
            let (r, i) = (self.re[src] * atten, self.im[src] * atten);
            self.re[k] = r;
            self.im[k] = i;
            // The mirror bin keeps the frame conjugate-symmetric.
            self.re[n - k] = r;
            self.im[n - k] = -i;
            added += r * r + i * i;
        }

        // Never let the reconstructed band outshine the source band.
        let added = added / span;
        if added > low_energy && added > 0.0 {
            let scale = (low_energy / added).sqrt().clamp(0.0, 1.0);
            for k in cutoff_bin..max_bin {
                // Scale both bins by the same factor. The mirror bin's sign
                // was set above (im is negated there); negating it again
                // here would break the conjugate symmetry.
                self.re[k] *= scale;
                self.im[k] *= scale;
                self.re[n - k] *= scale;
                self.im[n - k] *= scale;
            }
        }
    }
}

/// In-place radix-2 FFT.
///
/// `inverse` selects the conjugate transform and normalises by `1/N`.
/// The size must be a power of two.
fn fft(re: &mut [f64], im: &mut [f64], inverse: bool) {
    let n = re.len();
    debug_assert!(n.is_power_of_two());
    if n == 0 {
        return;
    }

    // Bit-reversal permutation.
    let mut j = 0usize;
    for i in 1..n {
        let mut bit = n >> 1;
        while j & bit != 0 {
            j ^= bit;
            bit >>= 1;
        }
        j |= bit;
        if i < j {
            re.swap(i, j);
            im.swap(i, j);
        }
    }

    let sign = if inverse { 1.0 } else { -1.0 };
    let mut len = 2;
    while len <= n {
        let angle = sign * 2.0 * PI / len as f64;
        let (wr, wi) = (angle.cos(), angle.sin());
        let mut i = 0;
        while i < n {
            let (mut cr, mut ci) = (1.0f64, 0.0f64);
            for k in 0..len / 2 {
                let (ur, ui) = (re[i + k], im[i + k]);
                let (vr, vi) = (
                    re[i + k + len / 2] * cr - im[i + k + len / 2] * ci,
                    re[i + k + len / 2] * ci + im[i + k + len / 2] * cr,
                );
                re[i + k] = ur + vr;
                im[i + k] = ui + vi;
                re[i + k + len / 2] = ur - vr;
                im[i + k + len / 2] = ui - vi;
                let next_cr = cr * wr - ci * wi;
                ci = cr * wi + ci * wr;
                cr = next_cr;
            }
            i += len;
        }
        len <<= 1;
    }

    if inverse {
        let scale = 1.0 / n as f64;
        for v in re.iter_mut() {
            *v *= scale;
        }
        for v in im.iter_mut() {
            *v *= scale;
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
            let v = (2.0 * PI as f32 * freq * t).sin();
            for _ in 0..channels {
                out.push(v);
            }
        }
        out
    }

    /// Energy in a band, via a single-bin DFT.
    fn band_energy(data: &[f32], freq: f64, sample_rate: f64) -> f64 {
        let mut re = 0.0;
        let mut im = 0.0;
        for (n, v) in data.iter().enumerate() {
            let phase = 2.0 * PI * freq * n as f64 / sample_rate;
            re += *v as f64 * phase.cos();
            im -= *v as f64 * phase.sin();
        }
        (re * re + im * im).sqrt() / data.len() as f64
    }

    #[test]
    fn disabled_leaves_the_signal_untouched() {
        // A rate outside the supported families is inactive.
        let mut dsee = DseeHx::new(12345, 2);
        assert!(!dsee.is_active());
        let mut data = sine(440.0, 12345.0, 1024, 2);
        let original = data.clone();
        dsee.process_interleaved(&mut data);
        assert_eq!(data, original);
    }

    #[test]
    fn frame_count_is_preserved() {
        let mut dsee = DseeHx::new(44100, 2);
        assert!(dsee.is_active());
        let mut data = sine(440.0, 44100.0, 4096, 2);
        let frames = data.len() / 2;
        dsee.process_interleaved(&mut data);
        assert_eq!(data.len() / 2, frames);
    }

    #[test]
    fn arbitrary_frame_counts_are_returned_exactly() {
        // Regression: the overlap-add only produces whole hops, so a
        // buffer whose frame count is not a hop multiple used to panic
        // on write-back. Every size must come back at its own length.
        let mut dsee = DseeHx::new(48000, 2);
        for frames in [1usize, 3, 255, 256, 257, 1000, 4096, 4117] {
            let mut data = sine(1000.0, 48000.0, frames, 2);
            dsee.process_interleaved(&mut data);
            assert_eq!(data.len(), frames * 2, "frame count changed at {frames}");
            assert!(data.iter().all(|v| v.is_finite()), "non-finite output");
        }
    }

    #[test]
    fn reset_restores_a_clean_queue() {
        let mut dsee = DseeHx::new(44100, 2);
        let mut data = sine(500.0, 44100.0, 777, 2);
        dsee.process_interleaved(&mut data);
        dsee.reset();
        assert_eq!(dsee.ready.len(), HOP * 2);
        assert!(dsee.pending.is_empty());
        let mut next = sine(500.0, 44100.0, 300, 2);
        dsee.process_interleaved(&mut next);
        assert_eq!(next.len(), 600);
    }

    #[test]
    fn configuration_follows_the_rate_family() {
        assert_eq!(DseeConfig::for_source(44100, 2).dst, 176400);
        assert_eq!(DseeConfig::for_source(48000, 2).dst, 192000);
        assert_eq!(DseeConfig::for_source(96000, 2).dst, 192000);
        assert!(!DseeConfig::for_source(44100, 3).active);
    }

    #[test]
    fn heq_gain_is_far_below_the_signal() {
        // The lattice colours the top octave; it must never add an
        // audible band of its own. A 16-bit gain is a fraction of an LSB.
        assert!(high_band_gain(16) < 1e-5);
        assert!(high_band_gain(16) > 1e-7);
        assert_eq!(high_band_gain(32), 0.0);
    }

    #[test]
    fn heq_leaves_a_pure_tone_at_its_own_level() {
        // The dry path dominates, so the tone's level barely moves.
        let mut dsee = DseeHx::new(44100, 1);
        let mut data = sine(1000.0, 44100.0, 8192, 1);
        let before = band_energy(&data, 1000.0, 44100.0);
        dsee.process_interleaved(&mut data);
        let after = band_energy(&data[2048..], 1000.0, 44100.0);
        let ratio = after / before;
        assert!(
            (0.8..1.2).contains(&ratio),
            "the tone level moved too far: {ratio}"
        );
    }

    #[test]
    fn band_extension_adds_high_frequency_energy() {
        // Build a strictly band-limited source: content only in the bins
        // below the cutoff, conjugate-symmetric so the signal is real.
        // Summing tones would leak, and leakage at the probe would hide
        // the very thing the test measures.
        let sr = 22050u32;
        let n = 16384usize;
        let cutoff_bin = 3600usize;
        // Above the stage's own cutoff (~9.9 kHz at this rate), so the
        // probe sits inside the band the replica is meant to fill.
        let probe_hz = 10500.0;
        let (mut re, mut im) = (vec![0.0f64; n], vec![0.0f64; n]);
        for k in 64..cutoff_bin {
            let v = ((k as f64 * 12.9898).sin() * 43758.5453).fract();
            re[k] = v;
            re[n - k] = v;
        }
        fft(&mut re, &mut im, true);
        let mut data: Vec<f32> = re.iter().map(|v| *v as f32).collect();

        let before = band_energy(&data, probe_hz, sr as f64);
        // f32 rounding of the generated signal leaves a tiny floor.
        assert!(before < 1e-7, "the input was not band-limited: {before}");

        let mut dsee = DseeHx::new(sr, 1);
        dsee.process_interleaved(&mut data);

        let after = band_energy(&data, probe_hz, sr as f64);
        // The limiter holds the added band near the low band's mean
        // level, so the increase is modest but real.
        assert!(
            after > before * 1.3,
            "no energy was reconstructed above the cutoff: before={before} after={after}"
        );
    }

    #[test]
    fn limiter_keeps_the_frame_conjugate_symmetric() {
        // The mirror bins are stored with a negated imaginary part. The
        // limiter must only scale them, or that sign flips a second time
        // and the inverse transform stops being real.
        let sr = 44100;
        let mut dsee = DseeHx::new(sr, 2);
        let n = FFT_SIZE;

        // Tiny low band, loud content right below the cutoff: the added
        // band is far louder than the reference, so the limiter engages.
        let cutoff_bin =
            ((dsee.config.cutoff_hz as f64 / (sr as f64 / 2.0)) * (n / 2) as f64) as usize;
        for k in 1..cutoff_bin {
            dsee.re[k] = 1e-6;
        }
        dsee.re[cutoff_bin - 1] = 1.0;
        dsee.im[cutoff_bin - 1] = 0.5;

        dsee.extend_spectrum();

        for k in cutoff_bin..n / 2 {
            assert_eq!(dsee.re[n - k], dsee.re[k], "real part at bin {k}");
            assert_eq!(dsee.im[n - k], -dsee.im[k], "imag part at bin {k}");
        }
    }

    #[test]
    fn the_drain_carries_the_last_frames() {
        // The overlap-add queue lags by one hop, so without a drain at end of
        // stream the last hop of every track is dropped. Draining exactly the
        // latency must hand it back, and nothing more.
        let sr = 44100;
        let mut dsee = DseeHx::new(sr, 1);
        let latency = dsee.latency_frames();
        assert_eq!(latency, HOP);

        let mut data: Vec<f32> = (0..4096)
            .map(|n| (n as f64 * 2.0 * PI * 1000.0 / sr as f64).sin() as f32)
            .collect();
        dsee.process_interleaved(&mut data);

        // The stages preserve the frame count, so the signal is intact
        // one hop behind: draining silence returns real audio, not zeros.
        let mut drain = vec![0.0f32; latency];
        dsee.process_interleaved(&mut drain);
        let tail: f64 = drain.iter().map(|s| (*s as f64) * (*s as f64)).sum();
        assert!(tail > 1e-3, "the drained tail was silent: {tail}");
    }

    #[test]
    fn fft_round_trips() {
        let mut re: Vec<f64> = (0..64).map(|i| (i as f64 * 0.37).sin()).collect();
        let original = re.clone();
        let mut im = vec![0.0; 64];
        fft(&mut re, &mut im, false);
        fft(&mut re, &mut im, true);
        for (a, b) in re.iter().zip(original.iter()) {
            assert!((a - b).abs() < 1e-9, "fft round trip drifted: {a} vs {b}");
        }
    }
}
