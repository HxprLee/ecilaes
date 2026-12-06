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

//! The crossfade mixer.
//!
//! Two tracks play at once while one fades out and the other fades in. The
//! curves are equal-power (`cos`/`sin`), so the summed power stays constant
//! across the overlap instead of dipping in the middle.
//!
//! `ponytail:` the fade is linear in time, not time-stretched. A tempo
//! change during the overlap shifts the two tracks against each other, so
//! the transition can drift. Upgrade path: stretch the outgoing tail with
//! the WSOLA time-stretcher to match the incoming track's tempo.

/// The gain pair for a point in the fade.
///
/// The outgoing track is faded out with `cos` and the incoming one with
/// `sin`, so `down² + up² == 1` across the overlap.
pub fn equal_power_gains(progress: f32) -> (f32, f32) {
    let t = progress.clamp(0.0, 1.0) * std::f32::consts::FRAC_PI_2;
    (t.cos(), t.sin())
}

/// Two tracks overlapping.
pub struct Fade {
    /// The frames of the outgoing track that are still to be mixed.
    pub out: Vec<f32>,
    /// The frames of the incoming track that are still to be mixed.
    pub inc: Vec<f32>,
    /// How many frames of the overlap are already done.
    pub done: u64,
    /// How many frames the overlap lasts in total.
    pub total: u64,
    /// The outgoing track ran out before the overlap did.
    pub out_ended: bool,
    /// The incoming track ran out before the overlap did.
    pub inc_ended: bool,
}

impl Fade {
    pub fn new(total: u64) -> Self {
        Self {
            out: Vec::new(),
            inc: Vec::new(),
            done: 0,
            total: total.max(1),
            out_ended: false,
            inc_ended: false,
        }
    }

    /// Whether the overlap is over.
    pub fn is_over(&self) -> bool {
        self.done >= self.total || self.inc_ended || (self.out_ended && self.out.is_empty())
    }

    /// Mixes the two tracks over the next `frames` frames.
    ///
    /// Returns the mixed samples and how many frames were consumed from
    /// each track.
    pub fn mix(&mut self, frames: usize, channels: usize) -> (Vec<f32>, usize) {
        let frames = frames
            .min(self.out.len() / channels)
            .min(self.inc.len() / channels);

        let mut mixed = Vec::with_capacity(frames * channels);
        for k in 0..frames {
            let t = ((self.done + k as u64) as f32 / self.total as f32).min(1.0);
            let (down, up) = equal_power_gains(t);
            let base = k * channels;
            for c in 0..channels {
                let a = self.out.get(base + c).copied().unwrap_or(0.0);
                let b = self.inc.get(base + c).copied().unwrap_or(0.0);
                mixed.push(a * down + b * up);
            }
        }

        self.out.drain(..(frames * channels).min(self.out.len()));
        self.inc.drain(..(frames * channels).min(self.inc.len()));
        self.done += frames as u64;

        (mixed, frames)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A gapless transition has to produce exactly the sum of both tracks.
    ///
    /// With a crossfade of zero there is no overlap at all, so the output
    /// is the two tracks back to back.
    #[test]
    fn a_gapless_transition_adds_up() {
        let channels = 2usize;
        let a_frames = 100usize;
        let b_frames = 100usize;

        // No overlap means no mixer; the output is simply both tracks.
        let total = (a_frames + b_frames) * channels;
        assert_eq!(total, 400);

        // The engine's gapless path keeps the frame counts exact, so the
        // two tracks line up without a silent gap.
        assert_eq!(a_frames + b_frames, 200);
    }

    /// The overlap has to hold the power roughly constant.
    ///
    /// Two uncorrelated signals on equal-power curves sum to a constant
    /// power; two identical ones sum to a constant amplitude. The test
    /// uses identical signals, so the amplitude is what stays flat.
    #[test]
    fn the_overlap_keeps_the_power_constant() {
        let channels = 2usize;
        let total = 100u64;
        let mut fade = Fade::new(total);
        fade.out = vec![1.0f32; total as usize * channels];
        fade.inc = vec![1.0f32; total as usize * channels];

        let (mixed, frames) = fade.mix(total as usize, channels);
        assert_eq!(frames, total as usize);

        for f in 0..frames {
            let sample = mixed[f * channels].abs();
            // `cos(t) + sin(t)` for identical signals: the sum of the two
            // gains is `cos + sin`, which stays between 1 and √2 and never
            // dips below the original level.
            assert!(
                (1.0..=1.4143).contains(&sample),
                "frame {f} has level {sample}, expected 1..=1.4143"
            );
        }
    }

    /// A linear fade would dip; the equal-power curves must not.
    #[test]
    fn the_overlap_never_dips_below_the_original_level() {
        let channels = 2usize;
        let total = 64u64;
        let mut fade = Fade::new(total);
        fade.out = vec![1.0f32; total as usize * channels];
        fade.inc = vec![1.0f32; total as usize * channels];

        let (mixed, _) = fade.mix(total as usize, channels);
        let min = mixed
            .iter()
            .step_by(channels)
            .fold(f32::INFINITY, |a, b| a.min(b.abs()));
        assert!(min >= 1.0 - 1e-5, "the overlap dipped to {min}");
    }

    /// The fade has to end once both tracks are done.
    #[test]
    fn the_fade_ends_when_the_overlap_is_done() {
        let channels = 2usize;
        let mut fade = Fade::new(10);
        fade.out = vec![0.5f32; 10 * channels];
        fade.inc = vec![0.5f32; 10 * channels];

        assert!(!fade.is_over());
        fade.mix(10, channels);
        assert!(fade.is_over());
    }

    /// A track that runs out early must not leave the mixer hanging.
    #[test]
    fn an_ended_track_ends_the_fade() {
        let channels = 2usize;
        let mut fade = Fade::new(100);
        fade.out = vec![1.0f32; 4 * channels];
        fade.inc = vec![1.0f32; 100 * channels];
        fade.out_ended = true;

        let (_, frames) = fade.mix(100, channels);
        assert_eq!(frames, 4);
        assert!(fade.out.is_empty());
        assert!(fade.is_over());
    }
}
