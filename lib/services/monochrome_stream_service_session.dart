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

import 'package:shared_preferences/shared_preferences.dart';

import 'streaming/providers/monochrome/hifi_client.dart';

/// SharedPreferences-backed Conductor traffic/session state.
class SharedPreferencesHifiStateStore implements HifiStateStore {
  const SharedPreferencesHifiStateStore(this._prefs);
  final SharedPreferences _prefs;

  @override
  String? get(String key) => _prefs.getString(key);

  @override
  Future<void> set(String key, String? value) => value == null
      ? _prefs.remove(key)
      : _prefs.setString(key, value);
}

/// Lazily creates the store/state resolver once SharedPreferences is ready.
Future<HifiStateStore> monochromeHifiStateStore() async =>
    SharedPreferencesHifiStateStore(await SharedPreferences.getInstance());
