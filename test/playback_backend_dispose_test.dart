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

//! Checks that disposing the `just_audio` backend silences the shared player.
//!
//! The `AudioPlayer` is owned by `MyAudioHandler` and reused when switching
//! back to just_audio, so it outlives the backend that wraps it. The backend
//! used to cancel its subscriptions and close its controllers without ever
//! stopping the player — MPV kept playing while the incoming engine started,
//! so both engines produced audio at the same time.

import 'package:ecilaes/services/playback_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';

/// A player that records the transport calls instead of touching a platform.
class _FakeAudioPlayer extends AudioPlayer {
  bool stopCalled = false;
  bool playCalled = false;

  @override
  Future<void> stop() async {
    stopCalled = true;
  }

  @override
  Future<void> play() async {
    playCalled = true;
  }
}

void main() {
  // The AudioPlayer constructor registers an audio-session handler, which
  // needs the platform messenger.
  TestWidgetsFlutterBinding.ensureInitialized();

  test('disposing the backend stops the shared player', () async {
    final player = _FakeAudioPlayer();
    final backend = JustAudioBackend(player);

    await backend.dispose();

    expect(
      player.stopCalled,
      isTrue,
      reason: 'the backend must silence the player it does not own',
    );
  });

  test('the player is stopped before the subscriptions are cancelled', () async {
    final player = _FakeAudioPlayer();
    final backend = JustAudioBackend(player);

    // The backend listens to the player's state stream. Stopping the player
    // after cancelling the subscriptions would drop the state change, so the
    // order matters: the stop must happen while the subscription is live.
    final seen = <EnginePlaybackState>[];
    backend.stateStream.listen(seen.add);

    await backend.dispose();

    expect(player.stopCalled, isTrue);
    expect(
      seen,
      contains(EnginePlaybackState.idle),
      reason: 'the stop must happen before the subscriptions are cancelled',
    );
  });

  test('the shared player is silent before the next engine starts', () async {
    final player = _FakeAudioPlayer();
    final backend = JustAudioBackend(player);

    // Model the engine switch: the outgoing backend is torn down and only
    // then does the incoming engine start. The shared player must already be
    // silent at that point, otherwise both engines produce audio at once.
    var playerAudible = true;

    await backend.dispose();
    playerAudible = !player.stopCalled;

    // The incoming engine starts here.
    expect(
      playerAudible,
      isFalse,
      reason: 'the previous engine must be silent when the next one starts',
    );
  });
}
