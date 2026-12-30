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

/// Every streaming path scheme, mapped to the source that owns it.
///
/// `yt:` names a song's catalog identity. `mono:` names an audio asset (the
/// Tidal recording that serves a song's bytes); it is never stored on a
/// [Song], only in the audio cache, the match record and the resolver.
const _schemes = {
  'yt': SongSource.youtubeMusic,
  'mono': SongSource.monochrome,
};

/// A reference to one provider's audio for a song.
///
/// The source and the provider id travel together, so the cache key and the
/// playback path never disagree about which provider served a track.
class AudioAssetRef {
  final SongSource source;

  /// The provider-specific id: a video id for YouTube, a Tidal track id for
  /// Monochrome.
  final String providerId;

  const AudioAssetRef(this.source, this.providerId);

  /// Parses `<scheme>:<id>`. Returns null for a local path or an unknown
  /// scheme.
  static AudioAssetRef? fromPath(String path) {
    final idx = path.indexOf(':');
    if (idx == -1) return null;
    final source = _schemes[path.substring(0, idx)];
    if (source == null) return null;
    return AudioAssetRef(source, path.substring(idx + 1));
  }

  String get scheme => source == SongSource.monochrome ? 'mono' : 'yt';

  String get path => '$scheme:$providerId';

  @override
  bool operator ==(Object other) =>
      other is AudioAssetRef &&
      other.source == source &&
      other.providerId == providerId;

  @override
  int get hashCode => Object.hash(source, providerId);

  @override
  String toString() => path;
}

/// Helpers for [Song] that centralize provider-branching logic.
///
/// Use these instead of direct `path.startsWith('yt:')` checks so that
/// new streaming providers only need to update this file.
extension SongExt on Song {
  /// True when this is a YouTube Music stream (`yt:<videoId>`).
  bool get isYt => streamingSource == SongSource.youtubeMusic;
  bool get isYtMusic => isYt && !isYtVideo;

  /// True when this is a streamed song (YouTube Music, etc.).
  /// Alias for [isStreaming].
  bool get isStreamed => isStreaming;
}

/// Helpers for path [String]s that hold a provider scheme prefix.
/// Used in [MediaItem.id] and other contexts where only the path string
/// is available (not a full [Song]).
extension StringExt on String {
  /// The source named by this path's scheme, or null for a local path.
  SongSource? get streamingSource {
    final idx = indexOf(':');
    if (idx == -1) return null;
    return _schemes[substring(0, idx)];
  }

  /// True when this is a YouTube Music path (`yt:<videoId>`).
  bool get isYt => startsWith('yt:');

  /// True when this is any streaming-provider path (`yt:` or `mono:`).
  bool get isStreaming => streamingSource != null;

  /// The provider-specific id after the scheme prefix.
  ///
  /// Splits on the first `:` only, so a `mono:` path works the same as a
  /// `yt:` one. A string with no scheme is returned unchanged.
  String get streamingId {
    final idx = indexOf(':');
    return idx == -1 ? this : substring(idx + 1);
  }
}
