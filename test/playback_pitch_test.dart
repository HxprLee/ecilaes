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

import 'package:ecilaes/services/playback_pitch.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('playbackPitchCents', () {
    test('sends no extra offset when sync is on', () {
      for (final ratio in [0.25, 0.5, 1.0, 1.5, 2.0]) {
        expect(
          playbackPitchCents(ratio, syncWithSpeed: true),
          0.0,
          reason: 'ratio $ratio must not double-shift with sync on',
        );
      }
    });

    test('uses the logarithmic cents formula when sync is off', () {
      expect(playbackPitchCents(1.0, syncWithSpeed: false), closeTo(0.0, 1e-9));
      expect(
        playbackPitchCents(1.25, syncWithSpeed: false),
        closeTo(386.31, 0.01),
      );
      expect(
        playbackPitchCents(1.5, syncWithSpeed: false),
        closeTo(701.96, 0.01),
      );
      expect(
        playbackPitchCents(2.0, syncWithSpeed: false),
        closeTo(1200.0, 1e-9),
      );
      expect(
        playbackPitchCents(0.5, syncWithSpeed: false),
        closeTo(-1200.0, 1e-9),
      );
      expect(
        playbackPitchCents(0.25, syncWithSpeed: false),
        closeTo(-2400.0, 1e-9),
      );
    });

    test('round-trips through 2^(cents/1200)', () {
      for (final ratio in [0.25, 0.5, 0.75, 1.25, 1.5, 1.75, 2.0]) {
        final cents = playbackPitchCents(ratio, syncWithSpeed: false);
        expect(math.pow(2, cents / 1200).toDouble(), closeTo(ratio, 1e-9));
      }
    });

    test('rejects non-positive and non-finite ratios', () {
      expect(playbackPitchCents(0.0, syncWithSpeed: false), 0.0);
      expect(playbackPitchCents(-1.0, syncWithSpeed: false), 0.0);
      expect(playbackPitchCents(double.nan, syncWithSpeed: false), 0.0);
      expect(playbackPitchCents(double.infinity, syncWithSpeed: false), 0.0);
    });

    test('leaves every in-range sync-off combination untouched', () {
      // The shifter's reachable pitch is 0.25x..4x, which is exactly
      // speed * pitch in the supported corner.
      for (final speed in [1.0, 2.0]) {
        for (final pitch in [0.5, 1.0, 2.0]) {
          if (speed * pitch > 4.0 || speed * pitch < 0.25) continue;
          expect(
            clampedPlaybackPitchCents(
              pitch,
              syncWithSpeed: false,
              speed: speed,
            ),
            closeTo(
              playbackPitchCents(pitch, syncWithSpeed: false) -
                  1200.0 * math.log(speed) / math.ln2,
              1e-9,
            ),
            reason: 'speed $speed pitch $pitch is inside the range',
          );
        }
      }
    });

    test('saturates at the shifter limit instead of lying at the corners', () {
      // speed 2.0 with pitch 0.25 wants 0.125x total pitch; the shifter
      // cannot go below 0.25x, so the offset saturates at -2400 cents
      // (which the engine plays as 0.5x, the closest it can do).
      expect(
        clampedPlaybackPitchCents(0.25, syncWithSpeed: false, speed: 2.0),
        closeTo(-2400.0, 1e-9),
      );
      // speed 0.25 with pitch 2.0 wants 8x; it saturates at +2400 cents.
      expect(
        clampedPlaybackPitchCents(2.0, syncWithSpeed: false, speed: 0.25),
        closeTo(2400.0, 1e-9),
      );
      // Nothing ever exceeds the engine's +/- two-octave range.
      for (final speed in [0.25, 0.5, 1.0, 2.0]) {
        for (final ratio in [0.25, 0.5, 1.0, 2.0]) {
          final cents = clampedPlaybackPitchCents(
            ratio,
            syncWithSpeed: false,
            speed: speed,
          );
          expect(cents, inInclusiveRange(-2400.0, 2400.0));
        }
      }
    });

    test('sends no offset when sync is on, even at the corners', () {
      for (final ratio in [0.25, 2.0]) {
        expect(
          clampedPlaybackPitchCents(ratio, syncWithSpeed: true, speed: 2.0),
          0.0,
        );
      }
    });
  });
}
