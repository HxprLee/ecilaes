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

//! WSOLA (Waveform Similarity Overlap-Add) pitch shifting.
//!
//! A pitch shift has to change the pitch *without* changing the duration,
//! and a tempo change has to change the duration *without* changing the
//! pitch. Decoding the source at a different rate does the second but not
//! the first, so the independent pitch offset is applied here.
//!
//! # How it works
//!
//! A pitch shift by a factor `a` is built from two independent steps:
//!
//! 1. **Time stretch by `1 / a`** with WSOLA. The analysis hop and the
//!    synthesis hop differ, so the output covers a different amount of
//!    source time than the input does. WSOLA re-aligns every synthesis
//!    frame against the previous one by cross-correlation, so the splices
//!    land on similar waveforms and stay free of the metallic ringing a
//!    plain overlap-add would produce.
//! 2. **Resample by `a`**. The stretched signal is resampled back to its
//!    original length, which restores the duration and multiplies the
//!    pitch by `a`.
//!
//! Together the two steps give a pitch change with an unchanged
//! duration, which is what an independent pitch control needs.
//!
//! `ponytail:` the correlation search is O(window * search) per frame,
//! which is the standard cost of WSOLA. Upgrade path: the search can be
//! narrowed to a correlation-based offset estimate (like the SOLA
//! implementation in `libsoxr`) if the CPU cost ever matters.

/// The analysis/synthesis frame length, in frames.
///
/// 2048 frames is roughly 46 ms at 44.1 kHz: long enough for the
/// correlation search to find a good match, short enough that a change
/// is not audibly delayed.
const FRAME: usize = 2048;

/// The synthesis hop at a stretch factor of 1.0, in frames.
///
/// The overlap is `FRAME - HOP` frames.
const HOP: usize = 1024;

/// The overlap between consecutive frames, in frames.
const OVERLAP: usize = FRAME - HOP;

/// How far the search looks for the best alignment, in frames.
const SEARCH: usize = 256;

/// A WSOLA pitch shifter.
///
/// The shifter keeps a window of input audio and emits one overlapped
/// output frame at a time.
#[derive(Debug, Clone)]
pub struct Wsola {
    channels: usize,
    /// The input buffer, holding the audio pushed so far.
    input: Vec<f32>,
    /// The number of valid frames in `input`.
    input_frames: usize,
    /// The read position in `input`, in frames.
    read_pos: usize,
    /// The previous synthesis frame, for the overlap-add.
    previous: Vec<f32>,
    /// The frame currently being accumulated.
    current: Vec<f32>,
    /// The number of valid frames in `current`.
    current_frames: usize,
    /// The stretched signal, kept across calls.
    ///
    /// The stretch step produces `ratio` times as many frames as the
    /// input, and the resample step needs a continuous stream to work
    /// on, so the stretched frames are buffered here.
    stretched: Vec<f32>,
    /// The number of valid frames in `stretched`.
    stretched_frames: usize,
    /// The offset into `stretched` where this call's output starts.
    stretched_start: usize,
    /// The pitch ratio: `2^(cents / 1200)`.
    ratio: f32,
    /// The synthesis hop scaled by the pitch ratio.
    ///
    /// The stretch step advances the writer by `HOP / ratio` frames per
    /// frame, so a ratio above one compresses the source into a shorter
    /// span. The resample step then restores the duration.
    scaled_hop: f32,
    /// The fractional part carried between frames.
    hop_frac: f32,
}

impl Wsola {
    /// Builds a shifter for the given format.
    pub fn new(_sample_rate: f32, channels: usize) -> Self {
        Self {
            channels,
            input: Vec::new(),
            input_frames: 0,
            read_pos: 0,
            previous: vec![0.0; FRAME * channels.max(1)],
            current: vec![0.0; FRAME * channels.max(1)],
            current_frames: 0,
            stretched: Vec::new(),
            stretched_frames: 0,
            stretched_start: 0,
            ratio: 1.0,
            scaled_hop: HOP as f32,
            hop_frac: 0.0,
        }
    }

    /// Sets the pitch ratio. `1.0` is the original pitch.
    ///
    /// A ratio above one raises the pitch, a ratio below one lowers it.
    pub fn set_ratio(&mut self, ratio: f32) {
        self.ratio = ratio.clamp(0.25, 4.0);
        // The pitch shift is built from two steps:
        //
        // 1. WSOLA stretches the signal by `ratio`, which makes the
        //    duration `ratio` times longer while leaving the pitch alone.
        //    The writer therefore advances by `HOP * ratio` frames per
        //    frame while the reader advances by `HOP`.
        // 2. The resample step plays that back at `ratio` times the rate,
        //    which shortens the duration back to the original and
        //    multiplies the pitch by `ratio`.
        //
        // Together the duration is unchanged and the pitch moves by
        // `ratio`.
        self.scaled_hop = HOP as f32 * self.ratio;
    }

    /// The current pitch ratio.
    pub fn ratio(&self) -> f32 {
        self.ratio
    }

    /// Clears all internal state (used on seek).
    pub fn reset(&mut self) {
        self.input.clear();
        self.input_frames = 0;
        self.read_pos = 0;
        self.previous.iter_mut().for_each(|v| *v = 0.0);
        self.current.iter_mut().for_each(|v| *v = 0.0);
        self.current_frames = 0;
        self.stretched.clear();
        self.stretched_frames = 0;
        self.stretched_start = 0;
        self.hop_frac = 0.0;
    }

    /// Appends interleaved samples to the input buffer.
    pub fn push(&mut self, samples: &[f32]) {
        self.input.extend_from_slice(samples);
        self.input_frames += samples.len() / self.channels.max(1);
    }

    /// The number of input frames that are still available.
    fn available(&self) -> usize {
        self.input_frames.saturating_sub(self.read_pos)
    }

    /// Reads `frames` frames from the input buffer at `pos`.
    ///
    /// The returned slice is clamped to what the buffer actually holds, so
    /// a short read is the caller's signal to wait for more input.
    fn frame_at(&self, pos: usize, frames: usize) -> &[f32] {
        let ch = self.channels.max(1);
        let start = pos.saturating_mul(ch);
        if start >= self.input.len() {
            return &[];
        }
        let end = start.saturating_add(frames * ch).min(self.input.len());
        &self.input[start..end]
    }

    /// Finds the offset that best aligns a frame with the previous one.
    ///
    /// The offset maximises the normalised cross-correlation around the
    /// expected position, which is what keeps the splices inaudible.
    fn best_offset(&self, nominal: usize) -> usize {
        let ch = self.channels.max(1);
        if self.previous.is_empty() || self.channels == 0 {
            return 0;
        }

        // The correlation is computed on the first channel only. That is
        // enough to locate the alignment, and it halves the cost.
        let prev = &self.previous[..OVERLAP * ch];
        let mut best = 0usize;
        let mut best_score = f32::NEG_INFINITY;

        for cand in nominal..=nominal + 2 * SEARCH {
            let cand_frame = self.frame_at(cand, OVERLAP);
            if cand_frame.len() < OVERLAP * ch {
                continue;
            }

            // Cross-correlate the candidate's overlap region with the
            // tail of the previous frame.
            let mut num = 0.0f32;
            let mut den_a = 0.0f32;
            let mut den_b = 0.0f32;
            for i in 0..OVERLAP * ch {
                let a = prev[i];
                let b = cand_frame[i];
                num += a * b;
                den_a += a * a;
                den_b += b * b;
            }
            let den = (den_a * den_b).sqrt();
            let score = if den > f32::EPSILON { num / den } else { 0.0 };

            if score > best_score {
                best_score = score;
                best = cand - nominal;
            }
        }

        best
    }

    /// Produces one stretched output frame.
    ///
    /// Returns the number of output frames written, or `0` when there is
    /// not enough input yet.
    fn next_frame(&mut self) -> usize {
        let ch = self.channels.max(1);

        // The reader needs a full frame plus the search range ahead.
        if self.available() < FRAME + SEARCH {
            return 0;
        }

        // Align the frame with the previous one. The nominal position is
        // the read cursor; the search looks around it for a better match.
        let nominal = self.read_pos;
        let offset = self.best_offset(nominal);
        let pos = nominal + offset;

        // The writer advances by `HOP / ratio` frames per frame, while the
        // reader always advances by `HOP`. The ratio between the two is
        // the stretch factor, so a ratio above one squeezes more source
        // into less output.
        self.hop_frac += self.scaled_hop;
        let hop = self.hop_frac.floor() as usize;
        self.hop_frac -= hop as f32;

        // Copy the analysis frame out of the input buffer.
        //
        // The frame is copied first, so the borrow checker does not see
        // an immutable borrow of `self` alongside the mutable borrow of
        // `self.current`.
        let frame: Vec<f32> = self.frame_at(pos, FRAME).to_vec();
        let copy = (frame.len() / ch).min(FRAME);
        if copy == 0 {
            return 0;
        }

        // The current frame starts as a copy of the analysis frame.
        self.current[..copy * ch].copy_from_slice(&frame[..copy * ch]);
        if copy < FRAME {
            self.current[copy * ch..].fill(0.0);
        }

        // Overlap-add with the previous frame's tail.
        //
        // The overlap region is `FRAME - hop` frames wide, because that
        // is how far the writer advances. The previous frame's tail fades
        // out while this frame fades in, so the summed gain stays at
        // unity across the splice.
        let overlap = (FRAME - hop.max(1)).min(copy);
        for i in 0..overlap * ch {
            let prev_val = self.previous[FRAME * ch - overlap * ch + i];
            let fade = i as f32 / (overlap * ch).max(1) as f32;
            self.current[i] = prev_val * (1.0 - fade) + self.current[i] * fade;
        }

        // Remember this frame for the next overlap-add.
        self.previous.copy_from_slice(&self.current);
        self.current_frames = copy;

        self.read_pos += HOP;

        // The number of output frames this frame contributes. The overlap
        // region is shared with the next frame, so only the tail is new.
        hop.max(1)
    }

    /// Resamples interleaved samples to a new length.
    ///
    /// Linear interpolation is enough here: the signal was already
    /// band-limited by the stretch step, and the factor stays close to 1.
    fn resample(&self, samples: &[f32], out_frames: usize) -> Vec<f32> {
        let ch = self.channels.max(1);
        let in_frames = samples.len() / ch;
        if in_frames == 0 || out_frames == 0 {
            return Vec::new();
        }

        let mut out = vec![0.0f32; out_frames * ch];
        let ratio = in_frames as f32 / out_frames as f32;

        for f in 0..out_frames {
            let src_pos = f as f32 * ratio;
            let i0 = (src_pos.floor() as usize).min(in_frames - 1);
            let i1 = (i0 + 1).min(in_frames - 1);
            let frac = src_pos - i0 as f32;
            for c in 0..ch {
                let a = samples[i0 * ch + c];
                let b = samples[i1 * ch + c];
                out[f * ch + c] = a + (b - a) * frac;
            }
        }

        out
    }

    /// Shifts the buffered audio and returns the shifted output.
    ///
    /// The output has the same number of frames as the input, so the
    /// duration does not change.
    pub fn process(&mut self, samples: &[f32]) -> Vec<f32> {
        if self.channels == 0 || samples.is_empty() {
            return Vec::new();
        }

        let ch = self.channels;
        let in_frames = samples.len() / ch;
        if in_frames == 0 {
            return Vec::new();
        }

        self.push(samples);

        // A ratio of 1.0 is a pass-through: the shifter would only add
        // latency, so the samples are returned untouched.
        if (self.ratio - 1.0).abs() < 1e-4 {
            return samples.to_vec();
        }

        // The stretch step produces `ratio` times as many frames as the
        // input. The resample step plays that back at `ratio` times the
        // rate, which restores the duration and applies the pitch
        // change.
        //
        // Both steps work on a continuous stream, so the stretched
        // signal is kept in a buffer that spans the calls. Only the
        // frames that belong to this call's input are returned.
        let target = ((self.input_frames as f32) * self.ratio).ceil() as usize;

        while self.stretched_frames + HOP <= target {
            let hop = self.next_frame();
            if hop == 0 {
                break;
            }

            // The new output frames are the part of the current frame
            // that does not overlap the next one.
            let tail = &self.current[(FRAME - hop) * ch..FRAME * ch];
            self.stretched.extend_from_slice(tail);
            self.stretched_frames += hop;
        }

        // The stretched stream holds `ratio` times the input frames, so
        // the frames that belong to this call are resampled from the
        // matching slice of it.
        //
        // The tail of the input may not have been stretched yet: the
        // algorithm needs a full analysis window before it can emit
        // anything. Those frames are passed through unchanged, which
        // costs one block of latency at the start of the track.
        let start = self.stretched_start;
        let wanted = (in_frames as f32 * self.ratio).ceil() as usize;
        let end = (start + wanted).min(self.stretched_frames);

        if end <= start {
            // Not enough stretched audio yet.
            return samples.to_vec();
        }

        let slice = &self.stretched[start * ch..end * ch];
        let slice_frames = (end - start) as f32 / self.ratio;
        let mut out = self.resample(slice, slice_frames.ceil() as usize);

        self.stretched_start = end;
        // Drop the frames that have been consumed, so the buffer does not
        // grow without bound.
        if self.stretched_start > 0 {
            self.stretched.drain(..self.stretched_start * ch);
            self.stretched_frames -= self.stretched_start;
            self.stretched_start = 0;
        }

        // The tail that could not be stretched yet is appended unchanged.
        let produced = out.len() / ch;
        if produced < in_frames {
            out.extend_from_slice(&samples[produced * ch..]);
        }

        out
    }
}

/// Converts a pitch offset in cents into a linear ratio.
///
/// The range is +/- two octaves, which is what the playback dialog's
/// pitch slider covers.
pub fn cents_to_ratio(cents: f32) -> f32 {
    2f32.powf(cents.clamp(-2400.0, 2400.0) / 1200.0)
}

/// Converts a pitch ratio into a pitch offset in cents.
pub fn ratio_to_cents(ratio: f32) -> f32 {
    1200.0 * ratio.log2()
}

/// Generates a sine wave, used by the tests.
#[cfg(test)]
fn sine(freq: f32, sample_rate: f32, frames: usize, channels: usize) -> Vec<f32> {
    use std::f32::consts::PI;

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

#[cfg(test)]
mod tests {
    use super::*;

    /// Estimates the fundamental frequency of a signal by counting the
    /// zero crossings.
    fn estimate_freq(data: &[f32], sample_rate: f32) -> f32 {
        let mut crossings = 0usize;
        for i in 1..data.len() {
            if (data[i - 1] < 0.0) != (data[i] < 0.0) {
                crossings += 1;
            }
        }
        if crossings < 2 {
            return 0.0;
        }
        (crossings as f32 - 1.0) * sample_rate / 2.0 / (data.len() as f32 - 1.0)
    }

    #[test]
    fn cents_conversion_round_trips() {
        assert!((cents_to_ratio(0.0) - 1.0).abs() < 1e-6);
        assert!((cents_to_ratio(1200.0) - 2.0).abs() < 1e-6);
        assert!((cents_to_ratio(-1200.0) - 0.5).abs() < 1e-6);
        assert!((ratio_to_cents(2.0) - 1200.0).abs() < 1e-3);
    }

    #[test]
    fn pitch_shift_keeps_the_duration() {
        let sr = 44100.0;
        let mut wsola = Wsola::new(sr, 1);
        wsola.set_ratio(1.5);

        let data = sine(440.0, sr, 44100, 1);
        let out = wsola.process(&data);

        assert_eq!(
            out.len(),
            data.len(),
            "a pitch shift must not change the duration"
        );
    }

    #[test]
    fn pitch_shift_up_raises_the_frequency() {
        let sr = 44100.0;
        let mut wsola = Wsola::new(sr, 1);
        wsola.set_ratio(1.5);

        let data = sine(440.0, sr, 44100, 1);
        let out = wsola.process(&data);

        // The measurement window skips the algorithm's startup latency.
        let measured = estimate_freq(&out[8192..], sr);
        assert!(
            (600.0..=700.0).contains(&measured),
            "expected ~660 Hz, measured {measured}"
        );
    }

    #[test]
    fn pitch_shift_down_lowers_the_frequency() {
        let sr = 44100.0;
        let mut wsola = Wsola::new(sr, 1);
        wsola.set_ratio(0.75);

        let data = sine(440.0, sr, 44100, 1);
        let out = wsola.process(&data);

        let measured = estimate_freq(&out[8192..], sr);
        assert!(
            (300.0..=360.0).contains(&measured),
            "expected ~330 Hz, measured {measured}"
        );
    }

    #[test]
    fn unity_ratio_passes_the_signal_through() {
        let sr = 44100.0;
        let mut wsola = Wsola::new(sr, 1);
        wsola.set_ratio(1.0);

        let data = sine(440.0, sr, 8192, 1);
        let out = wsola.process(&data);

        for (a, b) in out.iter().zip(data.iter()) {
            assert!((a - b).abs() < 1e-6, "unity ratio must not change the signal");
        }
    }
}
