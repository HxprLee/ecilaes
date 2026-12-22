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

import 'package:flutter/foundation.dart';

import '../models/song.dart';
import 'album_art_service.dart';
import 'streaming/provider_registry.dart';

/// Resolves the artwork URL advertised in Discord Rich Presence.
///
/// Discord renders artwork it can fetch itself, so an embedded cover cannot be
/// sent — the app has to find an online URL. Streaming songs already carry one;
/// local files go through [AlbumArtService] (iTunes → Deezer → MusicBrainz),
/// then a YouTube Music search, which often has a per-track cover when the
/// online metadata APIs only know the album.
///
/// Results are cached per song rather than per album: a single-per-file
/// library usually tags every track with the same album (often just the artist
/// name), and a per-album cache would pin the first cover to the whole set.
///
/// Misses expire after [_negativeTtl] instead of for the rest of the session so
/// a flaky network cannot keep the app icon until the next launch.
class DiscordArtworkResolver {
  static final DiscordArtworkResolver _instance =
      DiscordArtworkResolver._internal();
  factory DiscordArtworkResolver() => _instance;

  DiscordArtworkResolver._internal()
    : _localArtwork = _defaultLocalArtwork,
      _streamingArtwork = _defaultStreamingArtwork,
      _negativeTtl = _defaultNegativeTtl;

  @visibleForTesting
  DiscordArtworkResolver.withResolvers({
    required Future<String?> Function(Song song) localArtwork,
    required String? Function(Song song) streamingArtwork,
    Duration negativeTtl = _defaultNegativeTtl,
  }) : _localArtwork = localArtwork,
       _streamingArtwork = streamingArtwork,
       _negativeTtl = negativeTtl;

  final Future<String?> Function(Song song) _localArtwork;
  final String? Function(Song song) _streamingArtwork;
  final Duration _negativeTtl;

  static const int _maxEntries = 400;
  static const Duration _defaultNegativeTtl = Duration(minutes: 15);
  static const Duration _localTimeout = Duration(seconds: 3);
  static const Duration _providerSearchTimeout = Duration(seconds: 3);

  /// Insertion order doubles as recency: a read moves the entry to the end and
  /// the oldest entry is evicted once [_maxEntries] is exceeded.
  final LinkedHashMap<String, _ArtworkEntry> _entries =
      LinkedHashMap<String, _ArtworkEntry>();

  /// One in-flight lookup per song, shared by every caller.
  final Map<String, Future<String?>> _inFlight = <String, Future<String?>>{};

  /// The artwork known right now, without waiting on the network.
  ///
  /// Streaming providers answer synchronously, so their URL is cached here and
  /// callers get it on the first try — [resolve] would only repeat the work.
  String? artworkFor(Song song) {
    final entry = _entryFor(song);
    if (entry != null) return entry.url.isEmpty ? null : entry.url;
    if (song.streamingSource == null) return null;

    final url = _streamingArtwork(song)?.trim();
    if (url == null || url.isEmpty) return null;
    _put(song, url);
    return url;
  }

  /// Whether a lookup has already completed for [song].
  ///
  /// A resolved miss is still resolved: the caller must not start another
  /// lookup just because [artworkFor] returned null.
  bool isResolved(Song song) => _entryFor(song) != null;

  /// Resolve [song]'s artwork, sharing one lookup across concurrent callers.
  Future<String?> resolve(Song song) {
    final entry = _entryFor(song);
    if (entry != null) {
      return Future<String?>.value(entry.url.isEmpty ? null : entry.url);
    }

    final key = _key(song);
    final pending = _inFlight[key];
    if (pending != null) return pending;

    final future = _resolve(song);
    _inFlight[key] = future;
    return future.whenComplete(() {
      if (identical(_inFlight[key], future)) {
        _inFlight.remove(key);
      }
    });
  }

  Future<String?> _resolve(Song song) async {
    final isStreaming = song.streamingSource != null;
    String? url;
    try {
      url = isStreaming ? _streamingArtwork(song) : await _localArtwork(song);
    } catch (e) {
      debugPrint('DiscordArtworkResolver: artwork lookup failed: $e');
      return null;
    }

    final resolved = url?.trim();
    if (resolved == null || resolved.isEmpty) {
      // Provider URLs are cheap and synchronous, so a failure stays retryable;
      // only a completed local lookup is worth caching as a miss.
      if (!isStreaming) {
        _put(song, '', expiresAt: DateTime.now().add(_negativeTtl));
      }
      return null;
    }

    _put(song, resolved);
    return resolved;
  }

  String _key(Song song) =>
      '${song.path}|${song.title}|${song.artist}|${song.album ?? ''}';

  _ArtworkEntry? _entryFor(Song song) {
    final key = _key(song);
    final entry = _entries.remove(key);
    if (entry == null) return null;
    if (entry.isExpired) return null;
    _entries[key] = entry;
    return entry;
  }

  void _put(Song song, String url, {DateTime? expiresAt}) {
    final key = _key(song);
    _entries.remove(key);
    _entries[key] = _ArtworkEntry(url, expiresAt: expiresAt);
    while (_entries.length > _maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  static Future<String?> _defaultLocalArtwork(Song song) {
    return AlbumArtService().getAlbumArtUrl(
      song.artist,
      song.album ?? '',
      song.title,
      timeout: _localTimeout,
      fallback: () => _youtubeMusicArtwork(song),
    );
  }

  /// YouTube Music search is a better per-track source than MusicBrainz, which
  /// usually only knows the release. Kept anonymous: [YoutubeDatasource.init]
  /// already runs at startup and a signed-out search still works.
  static Future<String?> _youtubeMusicArtwork(Song song) async {
    if (!providerRegistry.has(SongSource.youtubeMusic)) return null;
    final query = '${song.artist} ${song.title}'.trim();
    if (query.isEmpty) return null;

    try {
      final results = await providerRegistry
          .datasource(SongSource.youtubeMusic)
          .searchSongs(query, limit: 5)
          .timeout(_providerSearchTimeout);
      for (final candidate in results) {
        if (!_matches(song, candidate)) continue;
        final url = candidate.thumbnailUrl?.trim();
        if (url != null && url.isNotEmpty) return url;
      }
    } catch (e) {
      debugPrint('DiscordArtworkResolver: YouTube Music lookup failed: $e');
    }
    return null;
  }

  static String? _defaultStreamingArtwork(Song song) {
    final source = song.streamingSource;
    if (source == null) return null;
    if (!providerRegistry.has(source)) return null;
    try {
      return providerRegistry.datasource(source).getSongArtworkUrl(song);
    } catch (e) {
      debugPrint('DiscordArtworkResolver: provider artwork failed: $e');
      return null;
    }
  }

  /// Reject search results that are not the same track. A thumbnail is only
  /// usable when the title matches and the artists overlap; otherwise a search
  /// for a rare track would advertise whatever the provider ranked first.
  static bool _matches(Song song, Song candidate) {
    final title = _normalize(candidate.title);
    if (title.isEmpty || title != _normalize(song.title)) return false;

    final artist = _normalize(song.artist);
    final candidateArtist = _normalize(candidate.artist);
    if (artist.isEmpty || candidateArtist.isEmpty) return true;
    return candidateArtist.contains(artist) || artist.contains(candidateArtist);
  }

  static final RegExp _bracketed = RegExp(r'[\(\[][^\)\]]*[\)\]]');
  static final RegExp _featuring = RegExp(
    r'\b(feat|ft|featuring)\b.*$',
    caseSensitive: false,
  );
  static final RegExp _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

  static String _normalize(String value) => value
      .toLowerCase()
      .replaceAll(_bracketed, ' ')
      .replaceAll(_featuring, ' ')
      .replaceAll(_nonWord, ' ')
      .trim();
}

class _ArtworkEntry {
  const _ArtworkEntry(this.url, {this.expiresAt});

  /// Empty marks a resolved miss, so a caller can tell it apart from an entry
  /// that was never looked up.
  final String url;
  final DateTime? expiresAt;

  bool get isExpired => expiresAt != null && DateTime.now().isAfter(expiresAt!);
}
