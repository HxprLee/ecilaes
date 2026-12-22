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

//! One-shot migration from the catalog toggles to the audio priority list.

import 'package:ecilaes/models/song.dart';
import 'package:ecilaes/services/provider_priority_service.dart';
import 'package:ecilaes/signals/settings_signal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.resetStatic());

  test('migration seeds default provider first and appends Monochrome', () async {
    SharedPreferences.setMockInitialValues({
      'enabledStreamingProviders': ['youtubeMusic'],
      'defaultStreamingProvider': 'youtubeMusic',
      'hifiInstances': ['https://hifi.example.test'],
      'providerPriorityMigrated': false,
    });

    await settingsSignal.loadSettings();

    expect(settingsSignal.providerPriorityStream.value, [
      SongSource.youtubeMusic,
      SongSource.monochrome,
    ]);
    expect(settingsSignal.providerPriorityDownload.value, [
      SongSource.youtubeMusic,
      SongSource.monochrome,
    ]);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('providerPriorityMigrated'), isTrue);
  });

  test('a saved order is not overwritten by a later load', () async {
    SharedPreferences.setMockInitialValues({
      'enabledStreamingProviders': ['youtubeMusic'],
      'hifiInstances': ['https://hifi.example.test'],
      'providerPriorityMigrated': false,
    });
    await settingsSignal.loadSettings();

    await settingsSignal.updateProviderPriority(AudioIntent.stream, [
      SongSource.monochrome,
      SongSource.youtubeMusic,
    ]);
    await settingsSignal.loadSettings();

    expect(settingsSignal.providerPriorityStream.value, [
      SongSource.monochrome,
      SongSource.youtubeMusic,
    ]);
  });
}
