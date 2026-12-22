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

//! The MediaStore bridge: a no-op off Android, one channel call on it.

import 'package:ecilaes/services/mediastore_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('org.hxprlee.ecilaes/mediastore');

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  test('off Android it is a no-op and never touches the channel', () async {
    // flutter_test reports android by default, so the desktop case has to be
    // stated explicitly.
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return 'content://unexpected';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final uri = await mediaStoreService.insertAudio(
      sourcePath: '/tmp/track.flac',
      displayName: 'track.flac',
      mimeType: 'audio/flac',
    );

    expect(uri, isNull);
    expect(calls, isEmpty);
  });

  test('on Android it forwards the row and returns the content URI', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    MethodCall? seen;
    messenger.setMockMethodCallHandler(channel, (call) async {
      seen = call;
      return 'content://media/external/audio/media/42';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final uri = await mediaStoreService.insertAudio(
      sourcePath: '/data/app/track.flac',
      displayName: 'track.flac',
      mimeType: 'audio/flac',
    );

    expect(uri, 'content://media/external/audio/media/42');
    expect(seen?.method, 'insertAudio');
    expect(seen?.arguments, {
      'sourcePath': '/data/app/track.flac',
      'displayName': 'track.flac',
      'mimeType': 'audio/flac',
      'relativePath': 'Music/ecilaes/',
    });
  });

  test('a build without the plugin falls back to null', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // No mock handler: the channel reports MissingPluginException.
    messenger.setMockMethodCallHandler(channel, null);

    final uri = await mediaStoreService.insertAudio(
      sourcePath: '/data/app/track.flac',
      displayName: 'track.flac',
      mimeType: 'audio/flac',
    );

    expect(uri, isNull);
  });
}
