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

import 'dart:io';
import '../../models/song.dart';

/// A handle to a track that is still downloading.
///
/// The bytes arrive a chunk at a time and the player reads them as they
/// land, so playback starts long before the download ends.
class ProgressiveStream {
  /// The provider-specific id of the track.
  final String id;

  /// The handle the engine plays.
  final int handle;

  const ProgressiveStream({required this.id, required this.handle});
}

/// Abstract interface for a streaming provider's audio-playback layer.
///
/// Handles direct stream URL resolution and download-to-cache.
abstract class StreamingStreamService {
  /// The source this service handles.
  SongSource get source;

  /// The MIME type of the most recently downloaded stream
  /// (e.g., 'audio/mp4', 'audio/aac').
  String? get lastStreamMimeType;

  /// The bitrate in kbps of the most recently downloaded stream.
  /// May be null if the resolver doesn't expose bitrate.
  int? get lastStreamBitrateKbps;

  /// Downloads audio for [id] (provider-specific ID) to [outputPath].
  ///
  /// Returns the downloaded [File] on success, null on failure.
  ///
  /// [preferHighQuality] asks the provider for its best available format
  /// instead of the smallest one.
  Future<File?> downloadAudioToFile(
    String id,
    String outputPath, {
    bool preferHighQuality = false,
  });

  /// Opens a progressive stream for [id] instead of downloading it whole.
  ///
  /// Returns null when the provider has no progressive path, so the caller
  /// falls back to [downloadAudioToFile].
  ///
  /// [cachePath] is where the finished file is written, so the disk cache
  /// keeps working. Pass an empty string to skip the cache.
  Future<ProgressiveStream?> openStream(
    String id, {
    required bool preferHighQuality,
    String cachePath = '',
  }) async =>
      null;
}
