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

//! Reads audio metadata through the fouca engine.
//!
//! fouca uses `lofty` on the Rust side, which handles every container the
//! app cares about (MP3, FLAC, MP4/M4A, OGG, Opus, WAV, WMA, AIFF, APE,
//! WavPack) with one code path. The Dart `audio_metadata_reader` package is
//! kept as a fallback for files lofty cannot open.

import 'dart:io';

import 'package:flutter/foundation.dart';

import 'fouca_engine.dart';

/// The metadata extracted for one track.
class TrackMetadata {
  final String? title;
  final String? artist;
  final String? album;
  final Duration? duration;
  final int? bitrateKbps;
  final double? replayGainTrackDb;
  final double? replayGainAlbumDb;

  const TrackMetadata({
    this.title,
    this.artist,
    this.album,
    this.duration,
    this.bitrateKbps,
    this.replayGainTrackDb,
    this.replayGainAlbumDb,
  });

  /// Whether anything useful was read.
  bool get isEmpty =>
      title == null &&
      artist == null &&
      album == null &&
      duration == null &&
      bitrateKbps == null;
}

/// Reads tags for local audio files.
class FoucaMetadataService {
  FoucaMetadataService._();

  static final FoucaMetadataService instance = FoucaMetadataService._();

  /// Whether the native engine is usable.
  ///
  /// When the native library failed to load (for example an unsupported
  /// platform), the caller should fall back to `audio_metadata_reader`.
  static bool get isAvailable => foucaNativeAvailable;

  /// Reads the metadata for `path`.
  ///
  /// Returns null when the file cannot be read at all.
  Future<TrackMetadata?> read(String path) async {
    if (!foucaNativeAvailable) return null;

    try {
      final info = await FoucaEngine.readTags(path);
      if (info == null) return null;

      return TrackMetadata(
        title: info.title,
        artist: info.artist,
        album: info.album,
        duration: info.duration,
        bitrateKbps: info.bitrateKbps,
      );
    } catch (e) {
      debugPrint('Fouca: metadata read failed for $path: $e');
      return null;
    }
  }

  /// Reads the embedded cover art for `path`.
  Future<Uint8List?> readCover(String path) async {
    if (!foucaNativeAvailable) return null;

    try {
      return await FoucaEngine.readCover(path);
    } catch (e) {
      debugPrint('Fouca: cover read failed for $path: $e');
      return null;
    }
  }

  /// Writes the cover art to `destination` when it does not exist yet.
  Future<bool> saveCover(String path, String destination) async {
    final bytes = await readCover(path);
    if (bytes == null || bytes.isEmpty) return false;

    final file = File(destination);
    if (await file.exists()) return true;

    try {
      await file.writeAsBytes(bytes, flush: true);
      return true;
    } catch (e) {
      debugPrint('Fouca: cover write failed for $destination: $e');
      return false;
    }
  }
}
