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

import 'dart:math' as math;

/// The pitch offset in cents to send to the engine for a UI pitch [ratio].
///
/// Cents are logarithmic (`1200 * log2(ratio)`), not linear: the old
/// `(ratio - 1) * 1200` formula made 1.5x come out as ~1.414x and 0.5x
/// as ~0.707x.
///
/// When sync is on, the decoder's speed change already shifts the pitch
/// (it reads the source at a different rate), so the extra offset is 0.
/// The UI mirrors the pitch slider to the speed in that mode, and
/// sending the mirrored value would shift the pitch twice (speed 2
/// would come out at ~4x pitch). When sync is off, [ratio] is the
/// absolute target pitch.
double playbackPitchCents(double ratio, {required bool syncWithSpeed}) {
  if (syncWithSpeed || !ratio.isFinite || ratio <= 0.0) return 0.0;
  return 1200.0 * math.log(ratio) / math.ln2;
}

/// The pitch offset the engine can actually play for a UI [ratio] at
/// [speed].
///
/// With sync off the shifter cancels the speed's own pitch shift and
/// applies `pitch - speed` in cents, but the result only works between
/// 0.25x and 4x. Outside that the WSOLA ratio is clamped and the pitch
/// silently stops following the slider: speed 2 with pitch 0.25 needs
/// 0.125x and plays 0.5x. Clamping the offset to +/- two octaves keeps
/// the slider honest: it saturates at the edge instead of lying.
double clampedPlaybackPitchCents(
  double ratio, {
  required bool syncWithSpeed,
  required double speed,
}) {
  if (syncWithSpeed) return 0.0;
  final cents = playbackPitchCents(ratio, syncWithSpeed: false);
  final speedCents = speed.isFinite && speed > 0
      ? 1200.0 * math.log(speed) / math.ln2
      : 0.0;
  return (cents - speedCents).clamp(-2400.0, 2400.0);
}
