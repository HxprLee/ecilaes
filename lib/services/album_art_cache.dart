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

import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/foundation.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:path_provider/path_provider.dart';
import 'package:http/http.dart' as http;
import 'youtube_datasource.dart';
import 'song_cache.dart';
import '../models/song.dart';
import '../models/song_extensions.dart';

class _LruCache<K, V> {
  final int maxSize;
  final LinkedHashMap<K, V> _map = LinkedHashMap();

  _LruCache({required this.maxSize});

  V? get(K key) {
    final value = _map.remove(key);
    if (value != null) _map[key] = value;
    return value;
  }

  void put(K key, V value) {
    _map.remove(key);
    _map[key] = value;
    while (_map.length > maxSize) {
      _map.remove(_map.keys.first);
    }
  }

  void remove(K key) => _map.remove(key);
  void clear() => _map.clear();
}

/// LRU cache for album art - keeps only a limited number in memory
/// and loads from disk on-demand
class AlbumArtCache {
  static final AlbumArtCache _instance = AlbumArtCache._internal();
  factory AlbumArtCache() => _instance;
  AlbumArtCache._internal();

  // Pending loads to avoid duplicate concurrent requests
  final Map<String, Future<File?>> _pendingLoads = {};

  // In-memory LRU cache for decoded art bytes (~50 items, ~1MB each = ~50MB max)
  final _LruCache<String, Uint8List> _memoryCache =
      _LruCache(maxSize: 50);

  // In-memory cache for extracted metadata bytes (shared by getArt and getArtUri)
  final _LruCache<String, Uint8List> _metadataCache =
      _LruCache(maxSize: 50);

  // Directory paths
  String? _artDirPath;

  /// Initialize the cache directory
  Future<void> init() async {
    if (_artDirPath != null) return;
    final dir = await getApplicationDocumentsDirectory();
    _artDirPath = '${dir.path}/ecilaes_cache/album_art';
    final artDir = Directory(_artDirPath!);
    if (!await artDir.exists()) {
      await artDir.create(recursive: true);
    }
  }

  /// Get the file path for a song's album art
  String _getArtPath(String songPath) {
    return '$_artDirPath/${SongCache.artFileName(songPath)}';
  }

  /// Get the file path for a song's album art (synchronous check)
  String? getArtPathSync(String songPath) {
    if (_artDirPath == null) return null;
    final path = _getArtPath(songPath);
    if (File(path).existsSync()) {
      return path;
    }
    return null;
  }

  /// Check if album art exists on disk for a song
  Future<bool> hasArt(String songPath) async {
    await init();
    final file = File(_getArtPath(songPath));
    return file.exists();
  }

  /// Get album art file for a song (from memory / disk / network / extraction)
  Future<File?> getArt(String songPath, {Song? song}) async {
    await init();

    // Check if already loading
    if (_pendingLoads.containsKey(songPath)) {
      return _pendingLoads[songPath];
    }

    final loadFuture = _loadArt(songPath, song: song);
    _pendingLoads[songPath] = loadFuture;

    try {
      return await loadFuture;
    } finally {
      _pendingLoads.remove(songPath);
    }
  }

  /// Load art from disk or extract from audio file
  Future<File?> _loadArt(String songPath, {Song? song}) async {
    // Memory cache for decoded bytes
    final cached = _memoryCache.get(songPath);
    if (cached != null) {
      final artPath = _getArtPath(songPath);
      final artFile = File(artPath);
      if (!await artFile.exists()) {
        await artFile.writeAsBytes(cached);
      }
      return artFile;
    }

    final artPath = _getArtPath(songPath);
    final artFile = File(artPath);

    // Disk cache hit
    if (await artFile.exists()) {
      return artFile;
    }

    // Extract or download bytes
    final bytes = await _extractArtBytes(songPath, song: song);
    if (bytes != null) {
      _memoryCache.put(songPath, bytes);
      await _saveArtToDisk(songPath, bytes);
      return File(_getArtPath(songPath));
    }

    return null;
  }

  /// Get art file URI for MPRIS (returns file path, not bytes)
  Future<Uri?> getArtUri(String songPath, {Song? song}) async {
    if (songPath.isYt) {
      final url = song != null
          ? await youtubeDatasource.getSongArtworkUrl(song)
          : await youtubeDatasource.getArtworkUrl(songPath.streamingId);
      return url.isEmpty ? null : Uri.parse(url);
    }

    await init();
    final artPath = _getArtPath(songPath);
    final artFile = File(artPath);

    if (await artFile.exists()) {
      return artFile.uri;
    }

    final bytes = await _extractArtBytes(songPath, song: song);
    if (bytes != null) {
      _memoryCache.put(songPath, bytes);
      await _saveArtToDisk(songPath, bytes);
      return File(_getArtPath(songPath)).uri;
    }

    return null;
  }

  /// Extract art bytes from a song file or download YouTube thumbnail.
  /// Used by both getArt and getArtUri. Returns null if no art found.
  Future<Uint8List?> _extractArtBytes(String songPath, {Song? song}) async {
    // YouTube paths - download thumbnail
    if (songPath.isYt) {
      try {
        final url = song != null
            ? await youtubeDatasource.getSongArtworkUrl(song)
            : await youtubeDatasource.getArtworkUrl(songPath.streamingId);
        if (url.isEmpty) return null;

        final response = await http
            .get(Uri.parse(url))
            .timeout(const Duration(seconds: 10));
        if (response.statusCode == 200) {
          final bytes = response.bodyBytes;
          _memoryCache.put(songPath, bytes);
          return bytes;
        }
      } catch (e) {
        debugPrint('Error downloading YouTube art: $e');
      }
      return null;
    }

    // Check metadata cache first (for repeated explorer opens)
    final cached = _metadataCache.get(songPath);
    if (cached != null) return cached;

    // Extract from audio file
    try {
      final bytes = await Isolate.run(() => _parseArtBytes(songPath));
      if (bytes != null) {
        _metadataCache.put(songPath, bytes);
        return bytes;
      }
    } catch (e) {
      debugPrint('Error extracting art from $songPath: $e');
    }

    // Sidecar fallback – check for cover.jpg etc. in the same directory
    try {
      final sidecar = await Isolate.run(() => _findSidecarArt(songPath));
      if (sidecar != null) {
        final bytes = await sidecar.readAsBytes();
        _metadataCache.put(songPath, bytes);
        return bytes;
      }
    } catch (_) {}

    return null;
  }

  /// Save album art to disk cache
  Future<void> _saveArtToDisk(String songPath, Uint8List art) async {
    try {
      final artPath = _getArtPath(songPath);
      await File(artPath).writeAsBytes(art);
    } catch (e) {
      debugPrint('Error saving art to disk: $e');
    }
  }

  /// Preload art for a list of songs (e.g., visible songs)
  Future<void> preloadArt(List<String> songPaths) async {
    for (final path in songPaths.take(10)) {
      getArt(path);
    }
  }

  /// Clear all in-memory caches. Disk cache is preserved.
  void clearMemoryCache() {
    _memoryCache.clear();
    _metadataCache.clear();
    _pendingLoads.clear();
  }
}

/// Parses embedded art from an audio file in an isolate.
/// Returns raw image bytes or null.
Uint8List? _parseArtBytes(String songPath) {
  final file = File(songPath);
  if (!file.existsSync()) return null;

  try {
    final reader = file.openSync();
    try {
      if (MP3Parser.canUserParser(reader)) {
        final mp3Meta = MP3Parser(fetchImage: true).parse(reader);

        Picture? selectedPic;
        if (mp3Meta.pictures.isNotEmpty) {
          try {
            selectedPic = mp3Meta.pictures.firstWhere(
              (p) => p.pictureType == PictureType.coverFront,
            );
          } catch (_) {
            selectedPic = mp3Meta.pictures.first;
          }
        }

        // Fallback for ID3v2.2 PIC frame
        // Note: MP3Parser.parse() closes the reader, so re-open for fallback
        if (selectedPic == null) {
          try {
            final fallbackReader = File(songPath).openSync();
            try {
              fallbackReader.setPositionSync(0);
              final header = fallbackReader.readSync(10);
              if (header[3] == 2) {
              // ID3v2.2
              final bytes = fallbackReader.lengthSync() < 128000
                  ? fallbackReader.readSync(fallbackReader.lengthSync())
                  : fallbackReader.readSync(128000);
              int picIndex = -1;
              for (int j = 0; j < bytes.length - 3; j++) {
                if (bytes[j] == 80 &&
                    bytes[j + 1] == 73 &&
                    bytes[j + 2] == 67) {
                  picIndex = j;
                  break;
                }
              }
              if (picIndex != -1) {
                final size = (bytes[picIndex + 3] << 16) |
                    (bytes[picIndex + 4] << 8) |
                    bytes[picIndex + 5];
                if (size > 0 && picIndex + 6 + size <= bytes.length) {
                  final frameData =
                      bytes.sublist(picIndex + 6, picIndex + 6 + size);
                  int imgStart = -1;
                  for (int k = 0; k < frameData.length - 4; k++) {
                    if ((frameData[k] == 0xFF &&
                            frameData[k + 1] == 0xD8 &&
                            frameData[k + 2] == 0xFF) ||
                        (frameData[k] == 0x89 &&
                            frameData[k + 1] == 0x50 &&
                            frameData[k + 2] == 0x4E &&
                            frameData[k + 3] == 0x47)) {
                      imgStart = k;
                      break;
                    }
                  }
                  if (imgStart != -1) return frameData.sublist(imgStart);
                }
              }
            }
            } finally {
              fallbackReader.closeSync();
            }
          } catch (_) {}
        }

        if (selectedPic != null) {
          final bytes = selectedPic.bytes;
          int imgStart = -1;
          for (int k = 0; k < bytes.length - 4; k++) {
            if ((bytes[k] == 0xFF &&
                    bytes[k + 1] == 0xD8 &&
                    bytes[k + 2] == 0xFF) ||
                (bytes[k] == 0x89 &&
                    bytes[k + 1] == 0x50 &&
                    bytes[k + 2] == 0x4E &&
                    bytes[k + 3] == 0x47)) {
              imgStart = k;
              break;
            }
          }
          return imgStart != -1 ? bytes.sublist(imgStart) : bytes;
        }
        return null;
      } else if (FlacParser.canUserParser(reader)) {
        final vorbisMeta = FlacParser(fetchImage: true).parse(reader);
        if (vorbisMeta.pictures.isEmpty) return null;
        return (vorbisMeta.pictures.firstWhere(
          (p) => p.pictureType == PictureType.coverFront,
          orElse: () => vorbisMeta.pictures.first,
        )).bytes;
      } else if (MP4Parser.canUserParser(reader)) {
        final mp4Meta = MP4Parser(fetchImage: true).parse(reader);
        return mp4Meta.picture?.bytes;
      } else if (OGGParser.canUserParser(reader)) {
        final oggMeta = OGGParser(fetchImage: true).parse(reader);
        if (oggMeta.pictures.isEmpty) return null;
        return oggMeta.pictures.first.bytes;
      } else {
        reader.closeSync();
        final metadata = readMetadata(file, getImage: true);
        if (metadata.pictures.isEmpty) return null;
        return (metadata.pictures.firstWhere(
          (p) => p.pictureType == PictureType.coverFront,
          orElse: () => metadata.pictures.first,
        )).bytes;
      }
    } finally {
      try {
        reader.closeSync();
      } catch (_) {}
    }
  } catch (e) {
    // Final fallback
    try {
      final metadata = readMetadata(file, getImage: true);
      if (metadata.pictures.isEmpty) return null;
      return metadata.pictures.first.bytes;
    } catch (_) {
      return null;
    }
  }
}

File? _findSidecarArt(String audioPath) {
  try {
    final file = File(audioPath);
    final directory = file.parent;
    if (!directory.existsSync()) return null;

    const sidecarNames = [
      'cover.jpg',
      'cover.png',
      'cover.jpeg',
      'folder.jpg',
      'folder.png',
      'folder.jpeg',
      'album.jpg',
      'album.png',
      '.folder.jpg',
      '.folder.png',
    ];

    for (final name in sidecarNames) {
      final sidecar = File('${directory.path}/$name');
      if (sidecar.existsSync()) return sidecar;
    }

    // Case-insensitive fallback
    final list = directory.listSync();
    for (final entity in list) {
      if (entity is File) {
        final name = entity.path.split('/').last.toLowerCase();
        if (name == 'cover.jpg' ||
            name == 'cover.png' ||
            name == 'folder.jpg' ||
            name == 'folder.png' ||
            name == 'album.jpg' ||
            name == 'album.png') {
          return entity;
        }
      }
    }
  } catch (_) {}
  return null;
}

final albumArtCache = AlbumArtCache();
