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
/// Uses yt-dlp on desktop to download audio streams. The mobile path uses the
/// YouTube IFrame Player via just_audio's proxy (handled in audio_handler.dart).
///
/// The native engine carries its own InnerTube client, so it can also stream
/// progressively: see [openStream].
class YoutubeStreamService implements StreamingStreamService {
  @override
  SongSource get source => SongSource.youtubeMusic;

  /// Info about the last successfully resolved audio stream.
  @override
  String? lastStreamMimeType;
  @override
  int? lastStreamBitrateKbps;

  /// Downloads the best audio format for [videoId] to [outputPath]
  /// (e.g. `/tmp/ecilaes_stream_abc123.webm`).
  ///
  /// Returns the [File] on success, or null on failure. The output container
  /// is whatever yt-dlp picks — typically `webm` (Opus) or `mp4` (AAC).
  /// MPV plays both natively.
  @override
  Future<File?> downloadAudioToFile(String videoId, String outputPath) async {
    // yt-dlp chooses the output extension via the format code, so write to a
    // template path and let it pick the actual filename + extension.
    final templatePath = '$outputPath.%(ext)s';

    try {
      final result = await Process.run(
        'yt-dlp',
        [
          '--no-playlist',
          '--no-mtime',
          '--no-part',
          '-f', 'bestaudio/best',
          '-o', templatePath,
          '--',
          'https://music.youtube.com/watch?v=$videoId',
        ],
      );
      if (result.exitCode != 0) {
        debugPrint('yt-dlp: exit ${result.exitCode} for $videoId: ${result.stderr}');
        return null;
      }
      // yt-dlp wrote to `outputPath.<ext>`. Find the actual file by globbing
      // the parent directory.
      final dir = Directory(File(outputPath).parent.path);
      final matches = dir.listSync().where((f) {
        return f is File && f.path.startsWith('$outputPath.');
      });
      if (matches.isEmpty) {
        debugPrint('yt-dlp: exit 0 but no output file matching $outputPath.*');
        return null;
      }
      final file = matches.first as File;
      lastStreamMimeType = file.path.endsWith('.mp4') ? 'audio/mp4' : 'audio/webm';
      // yt-dlp doesn't expose bitrate cleanly; leave null and let the badge
      // hide the bitrate field when it's missing.
      return file;
    } catch (e) {
      debugPrint('yt-dlp: failed for $videoId: $e');
      return null;
    }
  }

  /// Opens a progressive stream for [videoId] via the native InnerTube client.
  ///
  /// The engine asks YouTube where the audio lives and downloads it a
  /// megabyte at a time, so playback starts as soon as the first chunks
  /// arrive instead of after the whole track was fetched.
  ///
  /// Returns null when the native library is missing or the resolution
  /// failed, so the caller falls back to the yt-dlp path.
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
    if (handle == null) return null;

    // The native client picks AAC in an MP4, which is what the badge shows.
    lastStreamMimeType = 'audio/mp4';

    return ProgressiveStream(id: videoId, handle: handle);
  }
}

final youtubeStreamService = YoutubeStreamService();
