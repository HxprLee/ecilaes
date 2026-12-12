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
//! A pitch shift by a factor `r` is built from two steps:
//!
//! 1. **Time stretch by `r`.** The writer advances by `HOP` frames per
//!    analysis step, while the analysis reads `HOP / r` source frames per
//!    step. The stretched signal is therefore `r` times longer than the
//!    input, and the content plays `r` times slower — but the *tone*
//    stays at its own frequency, because the overlap-add blends two
//!    segments of the same pitch.
//! 2. **Read the stretched signal back at `r` times the rate.** That
//!    restores the duration and multiplies the pitch by `r`.
//!
//! # The stretch belongs in the analysis hop
//!
//! The synthesis hop is fixed at `HOP` and the analysis window is
//! `2 * HOP` frames long, so consecutive windows always overlap by
//! exactly half — the crossfade has a real overlap to work with at every
//! ratio. An earlier version scaled the *writer* with the ratio, which
//! left no overlap at all at an octave: every splice was a hard cut, and
//! that is what made a shifted track sound like a loop of short,
//! unrelated fragments.
//!
//! # The alignment
//!
//! The overlap region of the output carries two contributions: the tail of
//! the previous window and the head of the current one. They come from
//! different points of the source — that is what makes the output
//! stretched — so the splice only stays inaudible when the two waveforms
//! are *similar*. The previous window's tail is therefore the reference,
//! and the search looks for the source segment that matches it best.
//!
//! # The output is always exactly as long as the input
//!
//! The shifter needs a whole analysis window plus the search margin
//! before it can align anything, so the first frames cannot be shifted
//! yet. While the shifted queue is empty those frames are played
//! unshifted (counted in `fallback_frames`); once the shifter catches
//! up, output is shifted-only. The caller always gets exactly as many
//! frames back as it put in. `latency_frames()` reports the lookahead
//! the caller must feed as silence at end of stream (see `flush()`)
//! for the tail to come out shifted instead of being dropped.
//!
//! `ponytail:` the correlation search is O(window * search) per window,
//! which is the standard cost of WSOLA. Upgrade path: the search can be
//! narrowed to a correlation-based offset estimate (like the SOLA
//! implementation in `libsoxr`) if the CPU cost ever matters.

use std::collections::VecDeque;

/// The analysis window length, in frames.
///
/// 2048 frames is roughly 46 ms at 44.1 kHz: long enough for the
/// correlation search to find a good match, short enough that a change
/// is not audibly delayed.
const FRAME: usize = 2048;

/// The writer's advance per analysis step, in frames.
///
/// The overlap between consecutive windows is `FRAME - HOP` frames, and
/// the window is `2 * HOP` frames long, so the overlap is always half the
/// window.
const HOP: usize = 1024;

/// The overlap between consecutive windows, in frames.
const OVER: usize = FRAME - HOP;

/// How far the search looks for the best alignment, in frames.
const SEARCH: i64 = 512;

/// A WSOLA pitch shifter.
///
/// The shifter buffers the source, stretches it in the time domain and
/// reads the stretched signal back at the pitch ratio.
#[derive(Debug, Clone)]
pub struct Wsola {
    channels: usize,
    /// The source audio, waiting to be analysed.
    input: Vec<f32>,
    /// The source frame index that `input[0]` holds.
    input_base: usize,
    /// The number of source frames pushed so far.
    input_end: usize,
    /// The source position the previous window was read from.
    ///
    /// It is the reference for the correlation search.
    found: Option<usize>,
    /// The nominal source position the analysis reads next.
    nominal: f64,
    /// The stretched signal, waiting to be read back.
    stretched: Vec<f32>,
    /// The stretched frame index that `stretched[0]` holds.
    stretched_base: usize,
    /// The number of stretched frames produced so far.
    stretched_frames: usize,
    /// The stretched frame the writer writes next.
    write_pos: usize,
    /// The stretched frame the next output frame reads.
    ///
    /// It advances by the pitch ratio per output frame, so the pitch
    /// moves without a jump.
    read_position: f64,
    /// The output frames that are ready to be played.
    ///
    /// The queue holds interleaved samples, so the frame count is
    /// tracked separately.
    ready: VecDeque<f32>,
    /// The number of frames in `ready`.
    ready_frames: usize,
    /// The source frames that have not been shifted yet.
    ///
    /// The shifter runs behind the source by the analysis lookahead, so
    /// this queue is what keeps the output continuous.
    queue: VecDeque<f32>,
    /// The pitch ratio: `2^(cents / 1200)`.
    ratio: f32,
    /// The number of frames that had to be played unshifted.
    ///
    /// This is the shifter's startup latency, plus whatever the analysis
    /// could not keep up with. A non-zero count means the output mixes
    /// shifted and unshifted audio.
    fallback_frames: usize,
}

impl Wsola {
    /// Builds a shifter for the given format.
    pub fn new(_sample_rate: f32, channels: usize) -> Self {
        Self {
            channels: channels.max(1),
            input: Vec::new(),
            input_base: 0,
            input_end: 0,
            found: None,
            nominal: 0.0,
            stretched: Vec::new(),
            stretched_base: 0,
            stretched_frames: 0,
            write_pos: 0,
            read_position: 0.0,
            ready: VecDeque::new(),
            ready_frames: 0,
            queue: VecDeque::new(),
            ratio: 1.0,
            fallback_frames: 0,
        }
    }

    /// Sets the pitch ratio. `1.0` is the original pitch.
    ///
    /// A ratio above one raises the pitch, a ratio below one lowers it.
    /// A non-finite ratio falls back to 1.0: `NaN.clamp` propagates NaN,
    /// which would poison every later position update.
    pub fn set_ratio(&mut self, ratio: f32) {
        let ratio = if ratio.is_finite() {
            ratio.clamp(0.25, 4.0)
        } else {
            1.0
        };
        if (ratio - self.ratio).abs() < 1e-6 {
            return;
        }
        self.ratio = ratio;

        // The alignment was made for the old analysis hop, so it has to
        // go. The source and the output queue stay, so the audio does not
        // break.
        self.found = None;
    }

    /// The current pitch ratio.
    pub fn ratio(&self) -> f32 {
        self.ratio
    }

    /// The number of frames that had to be played unshifted.
    ///
    /// This is the shifter's startup latency. A non-zero count means the
    /// output mixes shifted and unshifted audio.
    pub fn fallback_frames(&self) -> usize {
        self.fallback_frames
    }

    /// The source frames still waiting in the unshifted fallback queue.
    ///
    /// Kept for tests and diagnostics: in steady state this is drained
    /// with every output frame, so it stays at most one chunk long.
    pub fn queued_frames(&self) -> usize {
        self.queue.len() / self.channels.max(1)
    }

    /// Frames withheld before the first shifted output frame.
    ///
    /// A window needs `FRAME + SEARCH` source frames of lookahead
    /// (`next_window`), so at end of stream the caller feeds this many
    /// frames of silence (or calls `flush()`) to push the real tail
    /// through shifted. Zero at unity ratio: pass-through has no lag.
    pub fn latency_frames(&self) -> usize {
        if (self.ratio - 1.0).abs() < 1e-4 {
            0
        } else {
            FRAME + SEARCH as usize
        }
    }

    /// Pushes the withheld tail out at end of stream.
    ///
    /// Feeds `latency_frames()` of silence through `process()`, which
    /// completes the final windows so the real tail is emitted shifted,
    /// followed by that much silence. Returns the drained samples.
    pub fn flush(&mut self) -> Vec<f32> {
        let frames = self.latency_frames();
        if frames == 0 {
            return Vec::new();
        }
        let silence = vec![0.0f32; frames * self.channels.max(1)];
        self.process(&silence)
    }

    /// Clears all internal state (used on seek).
    pub fn reset(&mut self) {
        self.input.clear();
        self.input_base = 0;
        self.input_end = 0;
        self.found = None;
        self.nominal = 0.0;
        self.stretched.clear();
        self.stretched_base = 0;
        self.stretched_frames = 0;
        self.write_pos = 0;
        self.read_position = 0.0;
        self.ready.clear();
        self.ready_frames = 0;
        self.queue.clear();
        self.fallback_frames = 0;
    }

    /// Appends interleaved samples to the source buffer.
    fn push(&mut self, samples: &[f32]) {
        self.input.extend_from_slice(samples);
        self.input_end += samples.len() / self.channels;
        self.queue.extend(samples.iter().copied());
    }

    /// The source frames at `pos`, if they are still in the buffer.
    fn input_at(&self, pos: usize, frames: usize) -> Option<&[f32]> {
        if pos < self.input_base {
            return None;
        }
        let start = (pos - self.input_base) * self.channels;
        let end = start + frames * self.channels;
        if end > self.input.len() {
            return None;
        }
        Some(&self.input[start..end])
    }

    /// The stretched frame at `pos`, if it has been produced.
    fn stretched_at(&self, pos: usize) -> Option<&[f32]> {
        if pos < self.stretched_base || pos >= self.stretched_frames {
            return None;
        }
        let start = (pos - self.stretched_base) * self.channels;
        Some(&self.stretched[start..start + self.channels])
    }

    /// The correlation between the previous window's tail and a candidate.
    ///
    /// The tail is the reference because it is what the candidate's head is
    /// blended with: the closer the two waveforms are, the quieter the
    /// splice.
    ///
    /// Only the first channel is correlated (strided by `channels` over
    /// the interleaved slices). That is enough to locate the alignment,
    /// and it cuts the cost by the channel count.
    fn correlation(&self, candidate: usize) -> f32 {
        let Some(previous) = self.found else {
            return f32::NEG_INFINITY;
        };

        // The tail of the previous window starts `HOP` frames into it.
        let Some(reference) = self.input_at(previous + HOP, OVER) else {
            return f32::NEG_INFINITY;
        };
        let Some(segment) = self.input_at(candidate, OVER) else {
            return f32::NEG_INFINITY;
        };

        let mut num = 0.0f32;
        let mut den_a = 0.0f32;
        let mut den_b = 0.0f32;
        let ch = self.channels.max(1);
        for i in 0..OVER {
            let (a, b) = (reference[i * ch], segment[i * ch]);
            num += a * b;
            den_a += a * a;
            den_b += b * b;
        }
        let den = (den_a * den_b).sqrt();
        if den > f32::EPSILON {
            num / den
        } else {
            0.0
        }
    }

    /// Produces one stretched window, if there is enough source for it.
    ///
    /// Returns `false` when the analysis has to wait for more source.
    fn next_window(&mut self) -> bool {
        let ch = self.channels;
        let nominal = self.nominal.round();
        if nominal < 0.0 {
            return false;
        }
        let nominal = nominal as usize;

        // The window and the search range both have to be there.
        if nominal + FRAME + SEARCH as usize > self.input_end {
            return false;
        }

        // Align the window with the previous one: pick the source segment
        // near the nominal position whose waveform matches the previous
        // window's tail the best.
        let position = if self.found.is_some() {
            let mut best = nominal;
            let mut best_score = f32::NEG_INFINITY;
            for candidate in (nominal as i64 - SEARCH)..=(nominal as i64 + SEARCH) {
                if candidate < 0 {
                    continue;
                }
                let score = self.correlation(candidate as usize);
                if score > best_score {
                    best_score = score;
                    best = candidate as usize;
                }
            }
            best
        } else {
            nominal
        };

        let Some(data) = self.input_at(position, FRAME) else {
            return false;
        };
        // The window is copied out, so the borrow of `self` does not stay
        // alive across the bookkeeping below.
        let data = data.to_vec();

        // The window is written at `write_pos`, which advances by `HOP`
        // frames per window. The window is `2 * HOP` frames long, so its
        // head overlaps the previous window's tail — that is where the two
        // are crossfaded.
        let start = self.write_pos - self.stretched_base;
        let needed = (start + FRAME) * ch;
        if self.stretched.len() < needed {
            self.stretched.resize(needed, 0.0);
        }
        let head = start * ch;

        // The crossfade blends the window's head over what the previous
        // window left there. The two cover the same stretch of the output
        // timeline, and the crossfade keeps the sum at unity, so the
        // splice stays inaudible.
        //
        // The blend is *written into the output* — computing it and
        // throwing it away (as an earlier version did) left a hard splice
        // at every window boundary, which is what made a shifted track
        // sound like a sequence of unrelated fragments.
        if self.found.is_some() {
            for i in 0..OVER * ch {
                let fade = i as f32 / (OVER * ch) as f32;
                self.stretched[head + i] =
                    self.stretched[head + i] * (1.0 - fade) + data[i] * fade;
            }
        }

        // The rest of the window is new output.
        self.stretched[head + OVER * ch..head + FRAME * ch].copy_from_slice(&data[OVER * ch..]);

        self.write_pos += HOP;
        self.stretched_frames = self.write_pos;

        // Remember this window for the next correlation.
        self.found = Some(position);

        // The reader advances by the analysis hop, which is the writer's
        // hop scaled by the pitch ratio. The ratio between the two is the
        // stretch factor.
        self.nominal += HOP as f64 / self.ratio as f64;

        true
    }

    /// Takes the next source frame out of the queue.
    ///
    /// The queue is what keeps the output continuous: the shifter runs
    /// behind the source by the analysis lookahead, so the frames it has
    /// not shifted yet are still in the queue.
    fn take_source_frame(&mut self) -> Vec<f32> {
        let ch = self.channels;
        if self.queue.len() < ch {
            return vec![0.0; ch];
        }
        self.queue.drain(..ch).collect()
    }

    /// Shifts the buffered audio and returns the shifted output.
    ///
    /// The output has the same number of frames as the input, so the
    /// duration does not change.
    pub fn process(&mut self, samples: &[f32]) -> Vec<f32> {
        let ch = self.channels;
        if ch == 0 || samples.is_empty() {
            return Vec::new();
        }

        let in_frames = samples.len() / ch;
        if in_frames == 0 {
            return Vec::new();
        }

        self.push(samples);

        // A ratio of 1.0 is a pass-through: the shifter would only add
        // latency, so the samples are returned untouched.
        if (self.ratio - 1.0).abs() < 1e-4 {
            for _ in 0..in_frames {
                self.take_source_frame();
            }
            return samples.to_vec();
        }

        // Analyse as far ahead of the signal allows.
        //
        // The output frame `k` reads the stretched frame `k * ratio`, so
        // the stretched signal has to reach that far before the frame can
        // be emitted.
        let needed = (self.read_position + self.ratio as f64 * in_frames as f64).ceil() as usize + 2;
        while self.stretched_frames < needed {
            if !self.next_window() {
                break;
            }
        }

        // Fill the queue with the shifted frames that are ready.
        while self.read_position.floor() as usize + 1 < self.stretched_frames {
            let base = self.read_position.floor().max(0.0) as usize;
            let fraction = (self.read_position - base as f64) as f32;

            let Some(a) = self.stretched_at(base).map(|f| f.to_vec()) else {
                break;
            };
            let Some(b) = self.stretched_at(base + 1).map(|f| f.to_vec()) else {
                break;
            };

            for c in 0..ch {
                self.ready.push_back(a[c] + (b[c] - a[c]) * fraction);
            }
            self.ready_frames += 1;
            self.read_position += self.ratio as f64;
        }

        // Hand out the frames the caller asked for.
        //
        // Steady-state frames come out of the shifted queue. The queue
        // runs one window behind the source, so at the very start of a
        // track (and after a seek or ratio change) it is still empty —
        // those frames are the source, played unchanged until the
        // shifter has caught up, and counted in `fallback_frames`.
        let mut out = Vec::with_capacity(in_frames * ch);
        for _ in 0..in_frames {
            if self.ready_frames > 0 {
                // Drain one unshifted source frame per output frame even
                // when the shifted frame is used. The queue then stays
                // aligned with the output position, does not grow for the
                // whole track, and a later fallback cannot replay audio
                // from the start of the track.
                self.take_source_frame();
                for _ in 0..ch {
                    if let Some(value) = self.ready.pop_front() {
                        out.push(value);
                    }
                }
                self.ready_frames -= 1;
            } else {
                let frame = self.take_source_frame();
                self.fallback_frames += 1;
                out.extend_from_slice(&frame);
            }
        }

        self.trim();
        out
    }

    /// Drops the audio that has been consumed.
    fn trim(&mut self) {
        // The source is needed for the correlation search and for the
        // window that is being assembled. The correlation reference is
        // the previous window's tail at `found + HOP`; for ratios below
        // ~2/3 the nominal position is more than `SEARCH` past that
        // point, so keeping only from `nominal - SEARCH` would drop the
        // reference and silently disable alignment. Keep from whichever
        // is earlier.
        let nominal = self.nominal.round() as i64;
        let keep = self
            .found
            .map(|found| (nominal - SEARCH).min(found as i64 + HOP as i64))
            .unwrap_or(nominal - SEARCH)
            .max(self.input_base as i64) as usize;
        if keep > self.input_base {
            let drop = (keep - self.input_base) * self.channels;
            self.input.drain(..drop.min(self.input.len()));
            self.input_base = keep;
        }

        // The stretched frames below the read position are spent, but the
        // writer still overwrites its own region, so the frames from
        // `write_pos` on have to stay.
        let keep = (self.read_position.floor().max(0.0) as usize)
            .min(self.write_pos)
            .max(self.stretched_base);
        if keep > self.stretched_base {
            let drop = (keep - self.stretched_base) * self.channels;
            self.stretched.drain(..drop.min(self.stretched.len()));
            self.stretched_base = keep;
        }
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

    /// Generates a sine wave.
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

    /// The output has to stay exactly as long as the input, whatever the
    /// ratio is.
    ///
    /// A length mismatch made the caller throw the shifted audio away and
    /// play the unshifted samples instead, which is what made the pitch
    /// sound like it was only applied to some of the audio.
    #[test]
    fn the_output_length_matches_the_input_for_every_ratio() {
        let sr = 44100.0;
        for ratio in [
            0.5946,
            std::f32::consts::FRAC_1_SQRT_2,
            0.840_896_4,
            1.189_207_1,
            1.334_839_9,
            1.498_307_1,
            2.0,
        ] {
            let mut wsola = Wsola::new(sr, 1);
            wsola.set_ratio(ratio);

            let data = sine(440.0, sr, 8192, 1);
            let out = wsola.process(&data);

            assert_eq!(
                out.len(),
                data.len(),
                "the output length must not depend on the ratio {ratio}"
            );
        }
    }

    /// The shifter works across chunk boundaries.
    ///
    /// The engine feeds the shifter one chunk at a time, so a length
    /// mismatch in the middle of a track would break it just as badly.
    #[test]
    fn the_output_length_matches_across_chunks() {
        let sr = 44100.0;
        let mut wsola = Wsola::new(sr, 2);
        wsola.set_ratio(1.3348);

        let data = sine(440.0, sr, 20000, 2);
        for chunk in data.chunks(4096 * 2) {
            let out = wsola.process(chunk);
            assert_eq!(out.len(), chunk.len());
        }
    }

    /// The pitch has to land on the requested ratio.
    ///
    /// The zero-crossing count is coarse, so the tolerance is generous,
    /// but a pitch that is off by a factor of two is not.
    #[test]
    fn pitch_shift_up_raises_the_frequency() {
        let sr = 44100.0;
        for ratio in [1.5f32, 2.0] {
        let mut wsola = Wsola::new(sr, 1);
            wsola.set_ratio(ratio);

        let data = sine(440.0, sr, 44100, 1);
        let out = wsola.process(&data);

            // The measurement window skips the algorithm's startup
            // latency.
        let measured = estimate_freq(&out[8192..], sr);
            let expected = 440.0 * ratio;
        assert!(
                (expected * 0.95..=expected * 1.05).contains(&measured),
                "ratio {ratio}: expected ~{expected} Hz, measured {measured}"
        );
        }
    }

    #[test]
    fn pitch_shift_down_lowers_the_frequency() {
        let sr = 44100.0;
        for ratio in [0.5f32, 0.75] {
        let mut wsola = Wsola::new(sr, 1);
            wsola.set_ratio(ratio);

        let data = sine(440.0, sr, 44100, 1);
        let out = wsola.process(&data);

        let measured = estimate_freq(&out[8192..], sr);
            let expected = 440.0 * ratio;
        assert!(
                (expected * 0.95..=expected * 1.05).contains(&measured),
                "ratio {ratio}: expected ~{expected} Hz, measured {measured}"
        );
        }
    }

    /// The unshifted fallback queue has to be drained with every output
    /// frame.
    ///
    /// It used to be consumed only by the fallback branch, so in steady
    /// state it grew for the whole track (~10 MB/min) and a later
    /// fallback would replay audio from the start of the track.
    #[test]
    fn the_fallback_queue_is_drained_every_call() {
        let sr = 44100.0;
        let mut wsola = Wsola::new(sr, 2);
        wsola.set_ratio(1.5);

        let data = sine(440.0, sr, 44100, 2);
        for chunk in data.chunks(4096 * 2) {
            let out = wsola.process(chunk);
            assert_eq!(out.len(), chunk.len());
            assert_eq!(
                wsola.queued_frames(),
                0,
                "the fallback queue must not accumulate across chunks"
            );
        }
    }

    /// At low ratios the trim must keep the correlation reference (the
    /// previous window's tail at `found + HOP`).
    ///
    /// Keeping only from `nominal - SEARCH` dropped that reference for
    /// ratios below ~2/3, so every correlation came back as -inf and
    /// alignment was silently disabled across chunks.
    #[test]
    fn low_ratio_keeps_the_correlation_reference_across_chunks() {
        let sr = 44100.0;
        let mut wsola = Wsola::new(sr, 1);
        wsola.set_ratio(0.5);

        let data = sine(440.0, sr, 44100, 1);
        for chunk in data.chunks(4096) {
            let _ = wsola.process(chunk);
            let Some(found) = wsola.found else {
                continue;
            };
            assert!(
                wsola.input_at(found + HOP, OVER).is_some(),
                "correlation reference at {} dropped (input_base {})",
                found + HOP,
                wsola.input_base
            );
        }
        assert!(wsola.found.is_some(), "no window was ever analysed");
    }

    /// Pitching down across chunk boundaries still lands on the ratio.
    #[test]
    fn pitch_shift_down_across_chunks() {
        let sr = 44100.0;
        let mut wsola = Wsola::new(sr, 1);
        wsola.set_ratio(0.5);

        let data = sine(440.0, sr, 44100, 1);
        let mut out = Vec::new();
        for chunk in data.chunks(4096) {
            out.extend_from_slice(&wsola.process(chunk));
        }
        assert_eq!(out.len(), data.len());

        let measured = estimate_freq(&out[out.len() - 8192..], sr);
        assert!(
            (209.0..=231.0).contains(&measured),
            "expected ~220 Hz, measured {measured}"
        );
    }

    #[test]
    fn flush_pushes_the_withheld_tail_out_shifted() {
        let sr = 44100.0;
        let mut wsola = Wsola::new(sr, 1);
        wsola.set_ratio(1.5);
        assert_eq!(wsola.latency_frames(), FRAME + SEARCH as usize);

        // Two seconds of tone, fed in chunks. Without a flush the last
        // lookahead-worth of frames would never be windowed.
        let data = sine(440.0, sr, 88200, 1);
        let mut out = Vec::new();
        for chunk in data.chunks(4096) {
            out.extend_from_slice(&wsola.process(chunk));
        }
        let tail = wsola.flush();
        assert_eq!(tail.len(), wsola.latency_frames());
        out.extend_from_slice(&tail);

        // The flushed tail is shifted audio (660 Hz), not silence and
        // not the unshifted fallback. The second half of the tail is
        // past the real signal (silence), so measure its first half.
        let half = tail.len() / 2;
        let tail_freq = estimate_freq(&tail[..half], sr);
        assert!(
            (tail_freq - 660.0).abs() < 40.0,
            "flush tail should be shifted to 660 Hz, measured {tail_freq}"
        );
        assert!(freq_energy(&tail[..half], sr, 660.0) > freq_energy(&tail[..half], sr, 440.0));
    }

    #[test]
    fn non_finite_ratio_falls_back_to_unity_instead_of_poisoning() {
        let sr = 44100.0;
        let mut wsola = Wsola::new(sr, 1);
        wsola.set_ratio(f32::NAN);
        assert_eq!(wsola.ratio(), 1.0);
        wsola.set_ratio(f32::INFINITY);
        assert_eq!(wsola.ratio(), 1.0);

        // And the shifter still works afterwards.
        wsola.set_ratio(1.5);
        let data = sine(440.0, sr, 16384, 1);
        let out = wsola.process(&data);
        assert_eq!(out.len(), data.len());
        assert!(out.iter().all(|s| s.is_finite()));
    }

    /// Goertzel energy at `freq` — used to tell shifted content from
    /// fallback content in the flush test.
    fn freq_energy(samples: &[f32], sample_rate: f32, freq: f32) -> f32 {
        let w = 2.0 * std::f32::consts::PI * freq / sample_rate;
        let (mut re, mut im) = (0.0f32, 0.0f32);
        for (n, s) in samples.iter().enumerate() {
            re += s * (w * n as f32).cos();
            im -= s * (w * n as f32).sin();
        }
        re * re + im * im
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
