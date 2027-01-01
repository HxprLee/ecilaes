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

import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'fouca/fouca_engine.dart';
import 'loudness_cache_service.dart';

/// Single-flight, concurrency-bounded background scanner that computes
/// full-track integrated LUFS via `fouca` and caches the result.
class LoudnessScanService {
  final Future<double?> Function(String path) _measureFn;
  final LoudnessCacheService _cache;
  final int _maxConcurrent;

  final Map<String, Future<double?>> _inFlight = {};
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();
  int _active = 0;

  LoudnessScanService({
    Future<double?> Function(String path)? measureFn,
    LoudnessCacheService? cache,
    int? maxConcurrent,
  })  : _measureFn = measureFn ?? FoucaEngine.measureFileLufs,
        _cache = cache ?? loudnessCacheService,
        _maxConcurrent = (maxConcurrent ??
                ((Platform.isAndroid || Platform.isIOS) ? 1 : 2))
            .clamp(1, 8);

  Future<void> _acquire() {
    if (_active < _maxConcurrent) {
      _active++;
      return Future.value();
    }
    final completer = Completer<void>();
    _waiters.addLast(completer);
    return completer.future;
  }

  void _release() {
    if (_waiters.isNotEmpty) {
      final next = _waiters.removeFirst();
      next.complete();
    } else {
      _active--;
    }
  }

  /// Returns `true` when [audioPath] has a non-`rg:` `.loudness` sidecar,
  /// which means it is a cached YouTube stream whose boost is already
  /// trusted by the engine.
  static Future<bool> hasTrustedYouTubeSidecar(String audioPath) async {
    try {
      final sidecar = File(p.setExtension(audioPath, '.loudness'));
      if (!await sidecar.exists()) return false;
      final text = (await sidecar.readAsString()).trim();
      if (text.isEmpty || text.startsWith('rg:')) return false;
      return double.tryParse(text)?.isFinite ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Scans [path] for its full-track integrated LUFS and caches the result.
  ///
  /// Concurrent calls for the same [path] share a single scan. Returns `null`
  /// when the track already has a trusted YouTube sidecar, is silent, or
  /// cannot be decoded.
  Future<double?> scanAndCache(String path) {
    final existing = _inFlight[path];
    if (existing != null) return existing;

    final future = _runScan(path);
    _inFlight[path] = future;
    future.whenComplete(() => _inFlight.remove(path));
    return future;
  }

  Future<double?> _runScan(String path) async {
    final cached = await _cache.get(path);
    if (cached != null) return cached;

    if (await hasTrustedYouTubeSidecar(path)) return null;

    await _acquire();
    try {
      final double? lufs = await _measureFn(path);
      if (lufs != null && lufs.isFinite) {
        await _cache.put(path, lufs);
        return lufs;
      }
      return null;
    } catch (e) {
      debugPrint('LoudnessScanService: scan failed for $path: $e');
      return null;
    } finally {
      _release();
    }
  }
}

final loudnessScanService = LoudnessScanService();
