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

import 'song.dart';

/// Helpers for [Song] that centralize provider-branching logic.
///
/// Use these instead of direct `path.startsWith('yt:')` checks so that
/// new streaming providers only need to update this file.
extension SongExt on Song {
  /// True when this is a YouTube Music stream (`yt:<videoId>`).
  bool get isYt => streamingSource == SongSource.youtubeMusic;

  /// True when this is a SoundCloud stream (`sc:<trackId>`).
  bool get isSc => streamingSource == SongSource.soundcloud;

  /// True when this is a streamed song (YouTube Music, SoundCloud, etc.).
  /// Alias for [isStreaming].
  bool get isStreamed => isStreaming;
}

/// Helpers for path [String]s that hold `yt:` / `sc:` prefixes.
/// Used in [MediaItem.id] and other contexts where only the path string
/// is available (not a full [Song]).
extension StringExt on String {
  /// True when this is a YouTube Music path (`yt:<videoId>`).
  bool get isYt => startsWith('yt:');

  /// True when this is a SoundCloud path (`sc:<trackId>`).
  bool get isSc => startsWith('sc:');

  /// True when this is any streaming-provider path.
  bool get isStreaming => isYt || isSc;
}
