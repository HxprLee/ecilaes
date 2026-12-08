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

import 'package:flutter/foundation.dart';

import '../../models/song.dart';
import '../fouca/fouca_engine.dart';
import 'streaming_stream_service.dart';

/// [StreamingStreamService] impl for YouTube Music.
///
/// The native engine carries its own InnerTube client, so it resolves the
/// stream and downloads it itself — there is no `yt-dlp` anywhere in the
/// path any more.
///
/// The download writes to a `.part` file and renames it when it finishes,
/// so the file's presence means it is complete.
class YoutubeStreamService implements StreamingStreamService {
  @override
  SongSource get source => SongSource.youtubeMusic;

  /// Info about the last successfully resolved audio stream.
  @override
  String? lastStreamMimeType;
  @override
  int? lastStreamBitrateKbps;

  /// Downloads the best audio format for [videoId] to [outputPath].
  ///
  /// Returns the [File] on success, or null on failure. The native writer
  /// picks the extension, so the caller passes a path without one and the
  /// file lands exactly there.
  @override
  Future<File?> downloadAudioToFile(
    String videoId,
    String outputPath, {
    bool preferHighQuality = false,
  }) async {
    try {
      await FoucaEngine.downloadToFile(
        videoId: videoId,
        preferHighQuality: preferHighQuality,
        outputPath: outputPath,
      );
    } catch (e) {
      debugPrint('YoutubeStreamService: download failed for $videoId: $e');
      return null;
    }

    final file = File(outputPath);
    if (!file.existsSync()) {
      debugPrint('YoutubeStreamService: $outputPath was not written');
      return null;
    }

    // The native client picks AAC in an MP4, which is what the badge shows.
    lastStreamMimeType = 'audio/mp4';

    return file;
  }

  /// Opens a progressive stream for [videoId] via the native InnerTube client.
  ///
  /// The engine asks YouTube where the audio lives and downloads it a
  /// megabyte at a time, so playback starts as soon as the first chunks
  /// arrive instead of after the whole track was fetched.
  ///
  /// Throws with the native reason when the resolution failed, so the
  /// caller can tell the user *why* the track will not play.
  @override
  Future<ProgressiveStream?> openStream(
    String videoId, {
    required bool preferHighQuality,
    String cachePath = '',
  }) async {
    final handle = await FoucaEngine.openStream(
      videoId: videoId,
      preferHighQuality: preferHighQuality,
      cachePath: cachePath,
    );

    // The native client picks AAC in an MP4, which is what the badge shows.
    lastStreamMimeType = 'audio/mp4';

    return ProgressiveStream(id: videoId, handle: handle);
  }
}

final youtubeStreamService = YoutubeStreamService();
