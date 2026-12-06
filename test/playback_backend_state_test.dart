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

//! Checks the `just_audio` → `EnginePlaybackState` mapping.
//!
//! The mapping once ignored `state.playing`, so `EnginePlaybackState.playing`
//! was never emitted. `MyAudioHandler` derives `playbackState.playing` from
//! that enum, so the play/pause button stayed stuck on the play glyph and
//! could not pause a playing track.

import 'package:ecilaes/services/playback_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';

void main() {
  test('a ready player that is playing maps to playing', () {
    expect(
      mapJustAudioState(ProcessingState.ready, true),
      EnginePlaybackState.playing,
    );
  });

  test('a ready player that is paused maps to paused', () {
    expect(
      mapJustAudioState(ProcessingState.ready, false),
      EnginePlaybackState.paused,
    );
  });

  test('idle, loading, buffering and completed keep their own states', () {
    expect(
      mapJustAudioState(ProcessingState.idle, false),
      EnginePlaybackState.idle,
    );
    expect(
      mapJustAudioState(ProcessingState.loading, false),
      EnginePlaybackState.loading,
    );
    expect(
      mapJustAudioState(ProcessingState.buffering, false),
      EnginePlaybackState.loading,
    );
    expect(
      mapJustAudioState(ProcessingState.completed, false),
      EnginePlaybackState.completed,
    );
  });

  test('the playing flag survives every non-idle processing state', () {
    for (final processingState in ProcessingState.values) {
      // An idle player is idle no matter what the flag says.
      if (processingState == ProcessingState.idle) continue;
      final state = mapJustAudioState(processingState, true);
      expect(
        state,
        isNot(EnginePlaybackState.paused),
        reason: '$processingState must not swallow the playing flag',
      );
    }
  });
}
