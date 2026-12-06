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

import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/playlist.dart';

class PlaylistService {
  static const String _fileName = 'playlists.json';

  // Serializes writes so concurrent saves can't interleave or invert order.
  static Future<void> _writeTail = Future.value();

  static Future<String> get _cacheDir async {
    final dir = await getApplicationDocumentsDirectory();
    return '${dir.path}/ecilaes_cache';
  }

  static Future<String> get _filePath async {
    final cache = await _cacheDir;
    return '$cache/$_fileName';
  }

  static Future<List<Playlist>> loadPlaylists() async {
    try {
      final file = File(await _filePath);
      if (!await file.exists()) {
        return [];
      }

      final content = await file.readAsString();
      final List<dynamic> jsonList = jsonDecode(content);
      return jsonList
          .whereType<Map<String, dynamic>>()
          .map(Playlist.fromJson)
          .toList();
    } catch (e) {
      debugPrint('Error loading playlists: $e');
      return [];
    }
  }

  static Future<void> savePlaylists(List<Playlist> playlists) {
    final jsonList = playlists.map((p) => p.toJson()).toList();
    _writeTail = _writeTail.then((_) async {
      try {
        final file = File(await _filePath);
        final dir = Directory(await _cacheDir);
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(jsonEncode(jsonList));
        await tmp.rename(file.path);
      } catch (e) {
        debugPrint('Error saving playlists: $e');
      }
    });
    return _writeTail;
  }
}
