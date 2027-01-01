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
import 'package:path_provider/path_provider.dart';
import '../models/song.dart';
import '../models/song_extensions.dart';
import '../signals/settings_signal.dart';
import 'provider_priority_service.dart';
import 'streaming/provider_registry.dart';
import 'streaming/providers/monochrome/hifi_client.dart';
import 'streaming/providers/monochrome/monochrome_stream_service.dart';
import 'tidal_match_service.dart';
import 'fouca/fouca_engine.dart';

/// Manages persistent disk caching of streaming audio.
///
/// Each provider gets its own subdirectory under `ecilaes_cache/songs/<source>/`.
/// Files are stored as `<providerId>.audio` (the actual container extension is
/// resolved at runtime from the on-disk file).
class AudioCacheService {
  static final AudioCacheService _instance = AudioCacheService._internal();
  factory AudioCacheService() => _instance;
  AudioCacheService._internal();

  String? _cacheDirPath;

  /// Active downloads keyed by `<source.name>:<providerId>`.
  final Map<String, Future<File?>> _activeDownloads = {};

  /// Cache paths reserved by an in-flight progressive playback, so
  /// pre-caching does not open the same `.part` file a second time.
  final Map<String, String> _reservedPaths = {};

  /// In-memory set of known-cached keys (`source.name:providerId`).
  final Set<String> _cachedKeys = {};

  /// Song ids currently being resolved/pre-cached via [preCacheSong], so
  /// radio prefetch and queue pre-cache don't duplicate work for the same song.
  final Set<String> _inFlightPreCaches = {};

  /// Overrides the cache root path in unit tests.
  @visibleForTesting
  void setCacheDirForTest(String? path) {
    _cacheDirPath = path;
  }

  /// Maximum number of concurrent background cache downloads.
  static const int maxConcurrentDownloads = 2;

  int _runningDownloads = 0;
  int _cancelGeneration = 0;

  @visibleForTesting
  Future<void> Function()? onCancelAllDownloads;
  final Queue<Completer<void>> _downloadWaiters = Queue<Completer<void>>();

  /// Runs [action] inside the bounded background-download semaphore.
  @visibleForTesting
  Future<T> runWithDownloadSlot<T>(Future<T> Function() action) async {
    while (_runningDownloads >= maxConcurrentDownloads) {
      final waiter = Completer<void>();
      _downloadWaiters.add(waiter);
      await waiter.future;
    }
    _runningDownloads++;
    try {
      return await action();
    } finally {
      _runningDownloads--;
      if (_downloadWaiters.isNotEmpty) {
        _downloadWaiters.removeFirst().complete();
      }
    }
  }

  /// Initialize the cache root directory.
  Future<void> init() async {
    if (_cacheDirPath != null) return;
    final dir = await getApplicationDocumentsDirectory();
    _cacheDirPath = '${dir.path}/ecilaes_cache/songs';
    final cacheDir = Directory(_cacheDirPath!);
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
  }

  /// Returns the cache root path (after init).
  Future<String> get cacheDirPath async {
    await init();
    return _cacheDirPath!;
  }

  /// The cache subdirectory for [source] (e.g. `.../songs/youtubeMusic`).
  Future<String> _sourceDir(SongSource source) async {
    final root = await cacheDirPath;
    return '$root/${source.name}';
  }

  /// The expected file path for a cached stream.
  ///
  /// The extension is `.audio` because the native writer picks the container
  /// (`.webm` for Opus, `.mp4` for AAC) but the cache key stays stable, so a
  /// cache hit never misses because of a container change.
  Future<String> _filePath(SongSource source, String providerId) async {
    final dir = await _sourceDir(source);
    return '$dir/$providerId.audio';
  }

  /// Returns the expected base path for a provider download.
  ///
  /// The native writer writes exactly to this path (through a `.part` file
  /// that is renamed when the download finishes), so the cache key and the
  /// file on disk always agree.
  Future<String> filePathFor(SongSource source, String providerId) =>
      _filePath(source, providerId);

  /// Minimum file size for a cached stream to be considered valid.
  /// Anything smaller is treated as a poison file and re-downloaded.
  static const int _minValidCacheBytes = 4096;

  String _makeKey(SongSource source, String providerId) =>
      '${source.name}:$providerId';

  /// Check if a song is cached. Returns the file path if cached and valid,
  /// null otherwise. Poison files (< 4 KB) are deleted and treated as missing.
  String? getCachedPath(SongSource source, String providerId) {
    if (_cacheDirPath == null) return null;
    final path = _filePathSync(source, providerId);
    if (path == null) return null;
    final file = File(path);
    if (!file.existsSync()) return null;
    final size = file.lengthSync();
    if (size < _minValidCacheBytes) {
      debugPrint(
        'AudioCache: dropping poison cache for $providerId (${size}B)',
      );
      try {
        file.deleteSync();
      } catch (_) {}
      _cachedKeys.remove(_makeKey(source, providerId));
      return null;
    }
    _cachedKeys.add(_makeKey(source, providerId));
    return path;
  }

  /// Synchronous file path lookup (called from hot paths like prefetch).
  String? _filePathSync(SongSource source, String providerId) {
    if (_cacheDirPath == null) return null;
    return '$_cacheDirPath/${source.name}/$providerId.audio';
  }

  /// Async version.
  Future<String?> getCachedPathAsync(
    SongSource source,
    String providerId,
  ) async {
    await init();
    return getCachedPath(source, providerId);
  }

  /// Whether a download is currently in progress for the given key.
  bool isCaching(SongSource source, String providerId) =>
      _activeDownloads.containsKey(_makeKey(source, providerId)) ||
      _reservedPaths.containsKey(_makeKey(source, providerId));

  /// Reserves [path] while a progressive playback writes to it, so
  /// [cacheStream] does not start a second writer on the same `.part` file.
  void reservePlaybackPath(SongSource source, String providerId, String path) {
    _reservedPaths[_makeKey(source, providerId)] = path;
  }

  /// Releases a reservation once progressive playback has stopped.
  void releasePlaybackPath(SongSource source, String providerId) {
    _reservedPaths.remove(_makeKey(source, providerId));
  }

  /// Cache an audio stream for [source] + [providerId].
  ///
  /// Delegates to `providerRegistry.streamService(source)` to download the file.
  /// Deduplicates concurrent requests for the same key.
  /// Returns the cached [File] on success, or null on failure.
  Future<File?> cacheStream(
    SongSource source,
    String providerId, {
    void Function(Object error)? onError,
  }) async {
    if (!settingsSignal.enablePreCaching.value) return null;
    await init();
    if (!settingsSignal.enablePreCaching.value) return null;

    final key = _makeKey(source, providerId);

    // Already cached
    final existing = getCachedPath(source, providerId);
    if (existing != null) return File(existing);

    if (_reservedPaths.containsKey(key)) return null;

    // Already downloading
    if (_activeDownloads.containsKey(key)) {
      return _activeDownloads[key];
    }

    final future = _downloadStream(source, providerId, onError: onError);
    _activeDownloads[key] = future;

    try {
      return await future;
    } finally {
      _activeDownloads.remove(key);
    }
  }

  Future<File?> _downloadStream(
    SongSource source,
    String providerId, {
    void Function(Object error)? onError,
  }) {
    final gen = _cancelGeneration;
    final key = _makeKey(source, providerId);
    return runWithDownloadSlot(() async {
        try {
          if (gen != _cancelGeneration ||
              !settingsSignal.enablePreCaching.value ||
              _reservedPaths.containsKey(key)) {
            return null;
          }
          final existing = getCachedPath(source, providerId);
          if (existing != null) return File(existing);

          // Ensure source subdirectory exists.
          final sourceDir = Directory(await _sourceDir(source));
          if (!await sourceDir.exists()) {
            await sourceDir.create(recursive: true);
          }

          // Delegate to the registered stream service for this provider.
          final streamService = providerRegistry.streamService(source);
          final outputBase = await _filePath(source, providerId);
          if (!settingsSignal.enablePreCaching.value) return null;
          debugPrint('AudioCache: Downloading $providerId via ${source.name}...');
          final file = await streamService.downloadAudioToFile(
            providerId,
            outputBase,
          );

          if (file == null) {
            debugPrint('AudioCache: download failed for $providerId');
            onError?.call(Exception('download failed for $providerId'));
            return null;
          }

          final bytes = await file.length();
          if (bytes < _minValidCacheBytes) {
            debugPrint(
              'AudioCache: wrote $bytes bytes for $providerId, treating as poison',
            );
            try {
              await file.delete();
            } catch (_) {}
            onError?.call(
              Exception('poison cache for $providerId (${bytes}B)'),
            );
            return null;
          }

          debugPrint(
            'AudioCache: ✓ Cached $providerId (${(bytes / 1024 / 1024).toStringAsFixed(2)} MB, '
            '${streamService.lastStreamMimeType ?? "?"})',
          );
          return file;
        } catch (e) {
          debugPrint('AudioCache: Error caching $providerId: $e');
          onError?.call(e);
          return null;
        }
      });
  }

  /// Cancel all active downloads (e.g. on dispose).
  void cancelAll() {
    _cancelGeneration++;
    _activeDownloads.clear();
    _reservedPaths.clear();
    _inFlightPreCaches.clear();
    while (_downloadWaiters.isNotEmpty) {
      _downloadWaiters.removeFirst().complete();
    }
    unawaited((onCancelAllDownloads ?? FoucaEngine.cancelAllDownloads)());
  }

  /// Get all cached provider IDs for [source].
  Future<List<String>> getDownloadedIds(SongSource source) async {
    await init();
    final dir = Directory(await _sourceDir(source));
    if (!await dir.exists()) return [];

    final List<String> ids = [];
    const ext = '.audio';
    try {
      await for (final entity in dir.list()) {
        if (entity is File && entity.path.endsWith(ext)) {
          final filename = entity.uri.pathSegments.last;
          ids.add(filename.substring(0, filename.length - ext.length));
        }
      }
    } catch (e) {
      debugPrint('Error listing downloads: $e');
    }
    return ids;
  }

  /// Resolves the highest-priority streaming provider for a song (following
  /// [AudioIntent.stream] so pre-caching warms what playback will use next)
  /// and caches it. Handles Monochrome 404 re-matching with `excludeTidalIds`
  /// and falls back to the next provider (e.g. YouTube Music) on failure.
  Future<File?> preCacheSong({
    required String id,
    required String title,
    required String artist,
    required int durationMs,
    ProviderPriorityService? priorityService,
    TidalMatchService? matchService,
  }) async {
    if (!settingsSignal.enablePreCaching.value || !id.isStreaming) return null;
    if (!_inFlightPreCaches.add(id)) return null;
    try {
      await init();
      if (!settingsSignal.enablePreCaching.value) return null;
      final priority = priorityService ?? providerPriorityService;
      final matches = matchService ?? tidalMatchService;

      if (await matches.localTwinFor(id) != null) return null;

      final asset = await priority.firstForPreCache(
        id,
        title,
        artist,
        durationMs,
      );
      if (asset == null) return null;

      final existing = getCachedPath(asset.source, asset.providerId);
      if (existing != null) return File(existing);
      if (isCaching(asset.source, asset.providerId)) return null;

      Object? cacheError;
      final file = await cacheStream(
        asset.source,
        asset.providerId,
        onError: (e) => cacheError = e,
      );
      if (file != null || asset.source != SongSource.monochrome) {
        return file;
      }

      if (cacheError is HifiException && (cacheError as HifiException).isNotFound) {
        monochromeStreamService.playCache.invalidate(asset.providerId);
        final fresh = await matches.resolve(
          id,
          title: title,
          artist: artist,
          durationMs: durationMs,
          excludeTidalIds: {asset.providerId},
        );
        final freshId = fresh?.match.tidalId ?? '';
        if (fresh != null &&
            fresh.match.verdict != TidalVerdict.rejected &&
            freshId.isNotEmpty &&
            freshId != asset.providerId) {
          final existingFresh = getCachedPath(SongSource.monochrome, freshId);
          if (existingFresh != null) return File(existingFresh);
          if (!isCaching(SongSource.monochrome, freshId)) {
            Object? retryError;
            final retried = await cacheStream(
              SongSource.monochrome,
              freshId,
              onError: (e) => retryError = e,
            );
            if (retried != null) return retried;
            if (retryError is HifiException &&
                (retryError as HifiException).isNotFound) {
              await matches.markUnavailable(id);
            }
          }
        } else {
          await matches.markUnavailable(id);
        }
      }

      if (cacheError != null) {
        final fallback = await priority.firstForPreCache(
          id,
          title,
          artist,
          durationMs,
          exclude: const {SongSource.monochrome},
        );
        if (fallback == null) return null;
        final existingFallback =
            getCachedPath(fallback.source, fallback.providerId);
        if (existingFallback != null) return File(existingFallback);
        if (isCaching(fallback.source, fallback.providerId)) return null;
        return await cacheStream(fallback.source, fallback.providerId);
      }
      return null;
    } catch (e) {
      debugPrint('AudioCache: pre-cache failed for $id: $e');
      return null;
    } finally {
      _inFlightPreCaches.remove(id);
    }
  }

  /// Pre-fetch audio streams for upcoming radio songs using the active
  /// streaming priority order (Monochrome when prioritized, with YouTube
  /// fallback). Uses [unawaited] internally so it never blocks the caller.
  void prefetchRadioSongs(List<Song> songs, {int limit = 1}) {
    if (!settingsSignal.enablePreCaching.value) return;
    int queued = 0;
    for (final song in songs) {
      if (queued >= limit) break;
      if (!song.path.isStreaming) continue;
      if (_inFlightPreCaches.contains(song.path)) continue;
      unawaited(preCacheSong(
        id: song.path,
        title: song.title,
        artist: song.artist,
        durationMs: song.duration?.inMilliseconds ?? 0,
      ));
      queued++;
    }
  }
}

final audioCacheService = AudioCacheService();
