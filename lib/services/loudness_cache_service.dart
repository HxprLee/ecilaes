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

import 'cache_service.dart';
import 'song_cache.dart';

class _LoudnessEntry {
  final double lufs;
  final int size;
  final int mtimeMs;

  const _LoudnessEntry({
    required this.lufs,
    required this.size,
    required this.mtimeMs,
  });

  factory _LoudnessEntry.fromJson(Map<String, dynamic> json) {
    return _LoudnessEntry(
      lufs: (json['lufs'] as num).toDouble(),
      size: (json['size'] as num).toInt(),
      mtimeMs: (json['mtimeMs'] as num).toInt(),
    );
  }

  Map<String, dynamic> toJson() => {
        'lufs': lufs,
        'size': size,
        'mtimeMs': mtimeMs,
      };
}

/// Persistent cache of full-track BS.1770 integrated LUFS measurements,
/// validated against each file's size and modification timestamp.
class LoudnessCacheService {
  static const String _cacheFileName = 'loudness_cache.json';

  final Future<String> Function()? _cacheFilePathOverride;

  Map<String, _LoudnessEntry>? _entries;
  Future<Map<String, _LoudnessEntry>>? _loadFuture;
  Future<void> _writeTail = Future.value();

  LoudnessCacheService({String? cacheFilePath})
      : _cacheFilePathOverride =
            cacheFilePath != null ? (() async => cacheFilePath) : null;

  Future<String> _resolveFilePath() async {
    final override = _cacheFilePathOverride;
    if (override != null) return override();
    final dir = await SongCache.cacheDir;
    return '$dir/$_cacheFileName';
  }

  Future<Map<String, _LoudnessEntry>> _ensureLoaded() {
    final loaded = _entries;
    if (loaded != null) return Future.value(loaded);
    return _loadFuture ??= _loadFromDisk();
  }

  Future<Map<String, _LoudnessEntry>> _loadFromDisk() async {
    final map = <String, _LoudnessEntry>{};
    try {
      final file = File(await _resolveFilePath());
      if (await file.exists()) {
        final raw = jsonDecode(await file.readAsString());
        if (raw is Map<String, dynamic>) {
          for (final entry in raw.entries) {
            final value = entry.value;
            if (value is Map<String, dynamic>) {
              final lufs = value['lufs'];
              final size = value['size'];
              final mtimeMs = value['mtimeMs'];
              if (lufs is num &&
                  lufs.toDouble().isFinite &&
                  size is num &&
                  mtimeMs is num) {
                map[entry.key] = _LoudnessEntry.fromJson(value);
              }
            }
          }
        }
      }
    } catch (e) {
      debugPrint('LoudnessCacheService: failed to load cache: $e');
    }
    _entries = map;
    _loadFuture = null;
    return map;
  }

  Future<void> _scheduleSave(Map<String, _LoudnessEntry> snapshot) {
    final payload = jsonEncode(
      snapshot.map((key, value) => MapEntry(key, value.toJson())),
    );
    _writeTail = _writeTail.then((_) async {
      try {
        final file = File(await _resolveFilePath());
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(payload);
        await tmp.rename(file.path);
      } catch (e) {
        debugPrint('LoudnessCacheService: failed to save cache: $e');
      }
    });
    return _writeTail;
  }

  /// Returns the cached LUFS for [path] if the file's size and mtime match,
  /// or `null` on a miss / stale entry.
  Future<double?> get(String path) async {
    final map = await _ensureLoaded();
    final entry = map[path];
    if (entry == null) return null;

    try {
      final stat = await File(path).stat();
      if (stat.type != FileSystemEntityType.file) return null;
      if (stat.size != entry.size ||
          stat.modified.millisecondsSinceEpoch != entry.mtimeMs) {
        return null;
      }
      return entry.lufs;
    } catch (_) {
      return null;
    }
  }

  /// Records a measured full-track [lufs] value for [path].
  Future<void> put(String path, double lufs) async {
    if (!lufs.isFinite) return;
    final FileStat stat;
    try {
      stat = await File(path).stat();
      if (stat.type != FileSystemEntityType.file) return;
    } catch (_) {
      return;
    }

    final map = await _ensureLoaded();
    map[path] = _LoudnessEntry(
      lufs: lufs,
      size: stat.size,
      mtimeMs: stat.modified.millisecondsSinceEpoch,
    );
    await _scheduleSave(Map<String, _LoudnessEntry>.from(map));
  }

  /// Returns disk usage stats for the loudness cache file.
  Future<CacheStats> getStats() async {
    try {
      final file = File(await _resolveFilePath());
      if (await file.exists()) {
        return CacheStats(sizeBytes: await file.length(), fileCount: 1);
      }
    } catch (e) {
      debugPrint('LoudnessCacheService: failed to stat cache: $e');
    }
    return CacheStats(sizeBytes: 0, fileCount: 0);
  }

  /// Clears all cached loudness measurements from memory and disk.
  Future<void> clear() async {
    _entries = {};
    _loadFuture = null;
    _writeTail = _writeTail.then((_) async {
      try {
        final file = File(await _resolveFilePath());
        if (await file.exists()) {
          await file.delete();
        }
      } catch (e) {
        debugPrint('LoudnessCacheService: failed to clear cache: $e');
      }
    });
    await _writeTail;
  }
}

final loudnessCacheService = LoudnessCacheService();
