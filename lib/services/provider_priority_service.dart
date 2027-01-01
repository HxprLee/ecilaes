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

import '../models/song.dart';
import '../models/song_extensions.dart';
import '../signals/settings_signal.dart';
import 'tidal_match_service.dart';

/// Which audio decision the priority list is being read for.
enum AudioIntent { stream, download }

/// Resolves a song to the audio assets that may serve it, in the user's
/// priority order.
///
/// A provider that cannot serve a song is skipped, never returned as null:
/// the caller gets a short list of concrete assets to try in turn, so one
/// provider's failure does not hide another one's working copy.
class ProviderPriorityService {
  ProviderPriorityService({this.matchService});

  final TidalMatchService? matchService;

  TidalMatchService get _matches => matchService ?? tidalMatchService;

  /// The current order for [intent].
  List<SongSource> order(AudioIntent intent) => List<SongSource>.from(
        intent == AudioIntent.stream
            ? settingsSignal.providerPriorityStream.value
            : settingsSignal.providerPriorityDownload.value,
      );

  /// Resolves in priority order.
  ///
  /// YouTube Music uses the original id. Monochrome needs a Tidal id: a
  /// known match supplies one, while an unmatched song spends only the
  /// 2 s budget on the search (which continues in the background) and
  /// yields no asset if it still has no id. A provider with no usable id
  /// is skipped, so the next provider gets its chance.
  Future<List<AudioAssetRef>> resolveStreaming(
    String id,
    String title,
    String artist,
    int durationMs,
  ) async {
    final assets = <AudioAssetRef>[];
    final match = _matches.get(id);

    for (final source in order(AudioIntent.stream)) {
      switch (source) {
        case SongSource.youtubeMusic:
          if (id.isYt) assets.add(AudioAssetRef(source, id.streamingId));
        case SongSource.monochrome:
          // An index hit needs no search, so it never pays the budget.
          final resolved = match != null
              ? TidalResolution(match)
              : await _matches.resolve(
                  id,
                  title: title,
                  artist: artist,
                  durationMs: durationMs,
                );
          if (resolved == null ||
              resolved.match.verdict == TidalVerdict.rejected ||
              resolved.match.tidalId.isEmpty) {
            continue;
          }
          assets.add(AudioAssetRef(source, resolved.match.tidalId));
        case SongSource.local:
          break;
      }
    }
    return assets;
  }

  /// The first asset the [AudioIntent.download] order would use.
  Future<AudioAssetRef?> firstForDownload(
    String id,
    String title,
    String artist,
    int durationMs, {
    Set<SongSource> exclude = const {},
  }) =>
      _firstForIntent(
        AudioIntent.download,
        id,
        title,
        artist,
        durationMs,
        exclude: exclude,
      );

  /// The first asset to pre-cache for upcoming playback. Defaults to
  /// [AudioIntent.stream] so pre-caching warms the same provider playback
  /// will actually use next.
  Future<AudioAssetRef?> firstForPreCache(
    String id,
    String title,
    String artist,
    int durationMs, {
    AudioIntent intent = AudioIntent.stream,
    Set<SongSource> exclude = const {},
  }) =>
      _firstForIntent(
        intent,
        id,
        title,
        artist,
        durationMs,
        exclude: exclude,
      );

  Future<AudioAssetRef?> _firstForIntent(
    AudioIntent intent,
    String id,
    String title,
    String artist,
    int durationMs, {
    Set<SongSource> exclude = const {},
  }) async {
    final ytId = id.streamingId;
    for (final source in order(intent)) {
      if (exclude.contains(source)) continue;
      switch (source) {
        case SongSource.youtubeMusic:
          if (id.isYt) return AudioAssetRef(source, ytId);
        case SongSource.monochrome:
          final cached = _matches.get(id);
          final resolved = cached != null
              ? TidalResolution(cached)
              : await _matches.resolve(
                  id,
                  title: title,
                  artist: artist,
                  durationMs: durationMs,
                );
          if (resolved == null ||
              resolved.match.verdict == TidalVerdict.rejected ||
              resolved.match.tidalId.isEmpty) {
            continue;
          }
          return AudioAssetRef(source, resolved.match.tidalId);
        case SongSource.local:
          break;
      }
    }
    return null;
  }
}

final providerPriorityService = ProviderPriorityService();
