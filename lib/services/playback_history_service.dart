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
import '../models/history_entry.dart';

class PlaybackHistoryService {
  static const String _fileName = 'playback_history.json';

  // Serializes read-modify-write and save operations so concurrent
  // recordPlay calls can't lose entries.
  static Future<void> _writeTail = Future.value();

  static Future<File> get _file async {
    final dir = await getApplicationDocumentsDirectory();
    final path = '${dir.path}/ecilaes_cache';
    final directory = Directory(path);
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    return File('$path/$_fileName');
  }

  static Future<List<HistoryEntry>> loadHistory() async {
    try {
      final file = await _file;
      if (!await file.exists()) return [];
      final content = await file.readAsString();
      final List<dynamic> jsonList = jsonDecode(content);
      return jsonList
          .whereType<Map<String, dynamic>>()
          .map(HistoryEntry.fromJson)
          .toList();
    } catch (e) {
      debugPrint('Error loading playback history: $e');
      return [];
    }
  }

  static Future<void> saveHistory(List<HistoryEntry> history) {
    final jsonList = history.map((e) => e.toJson()).toList();
    _writeTail = _writeTail.then((_) async {
      try {
        final file = await _file;
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(jsonEncode(jsonList));
        await tmp.rename(file.path);
      } catch (e) {
        debugPrint('Error saving playback history: $e');
      }
    });
    return _writeTail;
  }

  static Future<void> recordPlay(String songPath) {
    // The merge must happen *inside* the chain (without an intervening
    // await) so that two rapid recordPlay() calls don't both read the
    // pre-write cache and lose the first write. The chain itself is the
    // critical section.
    _writeTail = _writeTail.then((_) async {
      final history = await _readCacheForRecord();
      final index = history.indexWhere((e) => e.songPath == songPath);

      if (index != -1) {
        final entry = history[index];
        history[index] = entry.copyWith(
          playCount: entry.playCount + 1,
          lastPlayed: DateTime.now(),
        );
      } else {
        history.add(
          HistoryEntry(
            songPath: songPath,
            playCount: 1,
            lastPlayed: DateTime.now(),
          ),
        );
      }

      // Keep only the last 100 entries for performance
      history.sort((a, b) => b.lastPlayed.compareTo(a.lastPlayed));
      if (history.length > 100) {
        history.removeRange(100, history.length);
      }

      // Update the in-memory cache so future recordPlay() calls see the
      // same view of history we're about to write. Critical for closing
      // the read-modify-write race when records arrive faster than disk
      // writes complete.
      _cache = List<HistoryEntry>.from(history);
      _cacheReady = true;

      final jsonList = history.map((e) => e.toJson()).toList();
      try {
        final file = await _file;
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(jsonEncode(jsonList));
        await tmp.rename(file.path);
      } catch (e) {
        debugPrint('Error saving playback history: $e');
      }
    });
    return _writeTail;
  }

  /// In-memory copy used by [recordPlay]. Read once per process and kept
  /// in sync by applying the same mutation done to disk on every write.
  /// This avoids a per-call `loadHistory()` inside the `_writeTail`
  /// chain which previously caused a read-modify-write race: two rapid
  /// `recordPlay` calls would each load the pre-write file and the first
  /// write would be lost. The merge runs inside the chain's critical
  /// section (no intervening await between read and write) so the race
  /// is properly serialized.
  static List<HistoryEntry> _cache = const [];
  static bool _cacheReady = false;
  static Future<List<HistoryEntry>> _ensureCache() async {
    if (_cacheReady) return _cache;
    _cache = await loadHistory();
    _cacheReady = true;
    return _cache;
  }

  /// Returns a list that is a fresh copy of the cached history. The caller
  /// is expected to mutate this list; afterwards [recordPlay] mirrors it
  /// back into [_cache].
  static Future<List<HistoryEntry>> _readCacheForRecord() async {
    final cached = await _ensureCache();
    return List<HistoryEntry>.from(cached);
  }
}
