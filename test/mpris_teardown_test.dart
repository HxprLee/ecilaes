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

//! Checks the MPRIS teardown behaviour.
//!
//! Switching the playback engine tears the outgoing engine down, which makes
//! the playback state dip to `idle`. `audio_service` reacts to that by
//! stopping the platform service, which closes the MPRIS D-Bus client. Any
//! property update that lands after the close used to throw an unhandled
//! `DBusClosedException`.
//!
//! The player therefore stops emitting once it is marked closed.

import 'package:audio_service_mpris/metadata.dart';
import 'package:dbus/dbus.dart';
import 'package:ecilaes/services/mpris_helper_native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the player emits before it is closed', () {
    final player = EcilaesMprisPlayer(identity: 'test');

    // The status is tracked locally, so a `playPause` request still sees
    // the right state.
    player.setPlaybackStatus('Playing');
    expect(player.playbackState, 'Playing');

    player.setPlaybackStatus('Paused');
    expect(player.playbackState, 'Paused');
  });

  test('the player stops emitting after it is closed', () {
    final player = EcilaesMprisPlayer(identity: 'test');

    player.setPlaybackStatus('Playing');
    player.markClosed();

    // None of these may throw: the D-Bus client is gone, so the emit would
    // land on a closed connection and raise a DBusClosedException.
    expect(() => player.setPlaybackStatus('Stopped'), returnsNormally);
    expect(
      () => player.setMetadata(Metadata(title: 'late update')),
      returnsNormally,
    );
  });

  test('an emit on a closed D-Bus client raises DBusClosedException', () async {
    // The guard above only matters because this is what an un-guarded emit
    // does once the bus is gone.
    final client = DBusClient.session();
    final probe = DBusObject(DBusObjectPath('/org/test/EcilaesProbe'));
    await client.registerObject(probe);
    await client.close();

    await expectLater(
      probe.emitPropertiesChanged(
        'org.test.EcilaesProbe',
        changedProperties: {'X': const DBusString('y')},
      ),
      throwsA(isA<DBusClosedException>()),
    );
  });

  test('a closed player keeps its last status', () {
    final player = EcilaesMprisPlayer(identity: 'test');

    player.setPlaybackStatus('Playing');
    player.markClosed();
    player.setPlaybackStatus('Stopped');

    expect(player.playbackState, 'Playing');
  });
}
