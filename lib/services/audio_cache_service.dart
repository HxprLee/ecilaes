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
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/song.dart';
import '../models/song_extensions.dart';
import '../signals/settings_signal.dart';
import 'streaming/provider_registry.dart';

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

  /// In-memory set of known-cached keys (`source.name:providerId`).
  final Set<String> _cachedKeys = {};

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
      _activeDownloads.containsKey(_makeKey(source, providerId));

  /// Cache an audio stream for [source] + [providerId].
  ///
  /// Delegates to `providerRegistry.streamService(source)` to download the file.
  /// Deduplicates concurrent requests for the same key.
  /// Returns the cached [File] on success, or null on failure.
  Future<File?> cacheStream(SongSource source, String providerId) async {
    if (!settingsSignal.enablePreCaching.value) return null;
    await init();
    if (!settingsSignal.enablePreCaching.value) return null;

    final key = _makeKey(source, providerId);

    // Already cached
    final existing = getCachedPath(source, providerId);
    if (existing != null) return File(existing);

    // Already downloading
    if (_activeDownloads.containsKey(key)) {
      return _activeDownloads[key];
    }

    final future = _downloadStream(source, providerId);
    _activeDownloads[key] = future;

    try {
      return await future;
    } finally {
      _activeDownloads.remove(key);
    }
  }

  Future<File?> _downloadStream(SongSource source, String providerId) async {
    try {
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
        return null;
      }

      debugPrint(
        'AudioCache: ✓ Cached $providerId (${(bytes / 1024 / 1024).toStringAsFixed(2)} MB, '
        '${streamService.lastStreamMimeType ?? "?"})',
      );
      return file;
    } catch (e) {
      debugPrint('AudioCache: Error caching $providerId: $e');
      return null;
    }
  }

  /// Cancel all active downloads (e.g. on dispose).
  void cancelAll() => _activeDownloads.clear();

  /// Get all cached provider IDs for [source].
  Future<List<String>> getDownloadedIds(SongSource source) async {
    await init();
    final dir = Directory(await _sourceDir(source));
    if (!await dir.exists()) return [];

    final List<String> ids = [];
    try {
      await for (final entity in dir.list()) {
        if (entity is File && entity.path.endsWith('.audio')) {
          final filename = entity.path.split('/').last;
          ids.add(filename.substring(0, filename.length - 4));
        }
      }
    } catch (e) {
      debugPrint('Error listing downloads: $e');
    }
    return ids;
  }

  /// Pre-fetch audio streams for a batch of YTM songs. Only processes [SongSource.youtubeMusic]
  /// songs and skips songs that are already cached or in-flight. Uses [unawaited]
  /// internally so it never blocks the caller.
  void prefetchRadioSongs(List<Song> songs, {int limit = 5}) {
    if (!settingsSignal.enablePreCaching.value) return;
    int fetched = 0;
    for (final song in songs) {
      if (!song.isYt) continue;
      if (fetched >= limit) break;
      final videoId = song.streamingId;
      if (videoId == null) continue;
      if (getCachedPath(SongSource.youtubeMusic, videoId) != null) continue;
      if (isCaching(SongSource.youtubeMusic, videoId)) continue;
      unawaited(cacheStream(SongSource.youtubeMusic, videoId));
      fetched++;
    }
  }
}

final audioCacheService = AudioCacheService();
