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
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Simple bounded LRU cache used for HTTP response caches. Oldest entry is
/// evicted once `maxSize` is exceeded.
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

  void clear() => _map.clear();
}

class AlbumArtService {
  static final AlbumArtService _instance = AlbumArtService._internal();
  factory AlbumArtService() => _instance;

  AlbumArtService._internal() : _client = http.Client();

  @visibleForTesting
  AlbumArtService.withClient(this._client);

  final http.Client _client;

  /// Bounded LRU cache so the artwork URL cache cannot grow forever.
  final _LruCache<String, String> _urlCache = _LruCache(maxSize: 2000);

  /// Lookups currently in flight, keyed the same way as [_urlCache]. A song
  /// change fires several presence refreshes at once; without this they each
  /// start their own HTTP chain and race to fill the cache.
  final Map<String, Future<String?>> _inFlight = <String, Future<String?>>{};

  // MusicBrainz requires a descriptive User-Agent
  static const String _userAgent =
      'Ecilaes/1.0.0 ( https://github.com/HxprLee/ecilaes )';

  /// Network timeout for each external artwork API call.
  static const Duration _httpTimeout = Duration(seconds: 10);

  /// Cache key for one release. Album art is cached per album, so every track
  /// on a release shares one lookup. Untagged files carry no album, and many
  /// single-per-file libraries tag the album with the artist name; in both
  /// cases fall back to the title — otherwise every song by the same artist
  /// would share the first cover.
  ///
  /// The key carries which of the two it used, so an album-less track cannot
  /// collide with a real release whose album happens to equal its title.
  String _cacheKey(String artist, String album, String songTitle) {
    final normalizedArtist = artist.trim().toLowerCase();
    final normalizedAlbum = album.trim();
    final byTitle = normalizedAlbum.isEmpty ||
        normalizedAlbum.toLowerCase() == normalizedArtist;
    final normalizedRelease =
        (byTitle ? songTitle : normalizedAlbum).trim().toLowerCase();
    return '${byTitle ? 't' : 'a'}:$normalizedArtist - $normalizedRelease';
  }

  Future<String?> getAlbumArtUrl(
    String artist,
    String album,
    String songTitle, {
    Duration timeout = _httpTimeout,
    Future<String?> Function()? fallback,
  }) {
    final cacheKey = _cacheKey(artist, album, songTitle);
    final cached = _urlCache.get(cacheKey);
    if (cached != null) return Future<String?>.value(cached);

    final pending = _inFlight[cacheKey];
    if (pending != null) return pending;

    final future = _lookup(artist, album, songTitle, timeout, fallback);
    _inFlight[cacheKey] = future;
    return future.whenComplete(() {
      if (identical(_inFlight[cacheKey], future)) {
        _inFlight.remove(cacheKey);
      }
    });
  }

  Future<String?> _lookup(
    String artist,
    String album,
    String songTitle,
    Duration timeout,
    Future<String?> Function()? fallback,
  ) async {
    final cacheKey = _cacheKey(artist, album, songTitle);

    // The strategies below chain several requests; `timeout` caps the whole
    // lookup, not each request, so a slow provider cannot starve the caller.
    final deadline = DateTime.now().add(timeout);

    Future<http.Response> fetch(Uri url, {Map<String, String>? headers}) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException('AlbumArtService: budget exhausted', timeout);
      }
      final requestTimeout = remaining < _httpTimeout
          ? remaining
          : _httpTimeout;
      return _client.get(url, headers: headers).timeout(requestTimeout);
    }

    /// What is left of the whole lookup's budget.
    Duration remainingBudget() => deadline.difference(DateTime.now());

    // Each provider is isolated: a failure or a timeout in one of them must
    // not end the chain, because the next one may still answer in budget.
    try {
      // Strategy 1: iTunes Search API (fast, per-release covers, no key)
      debugPrint('AlbumArtService: Trying iTunes for $artist - $songTitle');
      final iTunesQuery = Uri.encodeComponent('$artist $songTitle');
      final iTunesUrl = Uri.parse(
        'https://itunes.apple.com/search?term=$iTunesQuery&media=music&limit=1',
      );
      final iTunesResponse = await fetch(iTunesUrl);

      if (iTunesResponse.statusCode == 200) {
        final data = json.decode(iTunesResponse.body);
        final results = data['results'] as List?;
        if (results != null && results.isNotEmpty) {
          final artworkUrl = results[0]['artworkUrl100']?.replaceAll(
            '100x100',
            '1000x1000',
          );
          if (artworkUrl != null) {
            _urlCache.put(cacheKey, artworkUrl);
            debugPrint('AlbumArtService: Found artwork on iTunes: $artworkUrl');
            return artworkUrl;
          }
        }
      }
    } catch (e) {
      debugPrint('AlbumArtService: iTunes lookup failed: $e');
    }

    try {
      // Strategy 2: Deezer (Alternative)
      debugPrint(
        'AlbumArtService: iTunes failed, trying Deezer for $artist - $songTitle',
      );
      final deezerQuery = Uri.encodeComponent(
        'artist:"$artist" track:"$songTitle"',
      );
      final deezerUrl = Uri.parse(
        'https://api.deezer.com/search?q=$deezerQuery&limit=1',
      );
      final deezerResponse = await fetch(deezerUrl);

      if (deezerResponse.statusCode == 200) {
        final data = json.decode(deezerResponse.body);
        final results = data['data'] as List?;
        if (results != null && results.isNotEmpty) {
          final artworkUrl =
              results[0]['album']?['cover_xl'] ??
              results[0]['album']?['cover_big'];
          if (artworkUrl != null) {
            _urlCache.put(cacheKey, artworkUrl);
            debugPrint('AlbumArtService: Found artwork on Deezer: $artworkUrl');
            return artworkUrl;
          }
        }
      }
    } catch (e) {
      debugPrint('AlbumArtService: Deezer lookup failed: $e');
    }

    // Optional provider-specific lookup, inserted before MusicBrainz:
    // MusicBrainz is slow and frequently rate-limited, so a caller that
    // knows a better source (e.g. YouTube Music) should get there first.
    // It shares the one deadline: earlier requests have already spent part
    // of it.
    final fallbackBudget = remainingBudget();
    if (fallback != null && fallbackBudget > Duration.zero) {
      try {
        final extra = (await fallback().timeout(fallbackBudget))?.trim();
        if (extra != null && extra.isNotEmpty) {
          _urlCache.put(cacheKey, extra);
          debugPrint('AlbumArtService: Found artwork via fallback: $extra');
          return extra;
        }
      } catch (e) {
        debugPrint('AlbumArtService: fallback lookup failed: $e');
      }
    }

    try {
      debugPrint('AlbumArtService: Trying MusicBrainz for $artist - $album');

      // Strategy 3: MusicBrainz (Last resort)
      final searchStrategies = [
        'artist:"$artist" AND release:"$album"',
        'artist:"$artist" AND "$album"',
        '$artist $album',
      ];

      for (final queryText in searchStrategies) {
        // Out of budget: the remaining strategies cannot run.
        if (remainingBudget() <= Duration.zero) break;

        final query = Uri.encodeComponent(queryText);
        final searchUrl = Uri.parse(
          'https://musicbrainz.org/ws/2/release/?query=$query&fmt=json',
        );

        final searchResponse = await fetch(
          searchUrl,
          headers: {'User-Agent': _userAgent},
        );
        if (searchResponse.statusCode == 200) {
          final searchData = json.decode(searchResponse.body);
          final releases = searchData['releases'] as List?;

          if (releases != null && releases.isNotEmpty) {
            final mbid = releases[0]['id'];
            var caaJsonUrl = Uri.parse(
              'https://coverartarchive.org/release/$mbid',
            );
            var caaResponse = await fetch(
              caaJsonUrl,
              headers: {'User-Agent': _userAgent},
            );

            if (caaResponse.statusCode == 307 ||
                caaResponse.statusCode == 302 ||
                caaResponse.statusCode == 301) {
              final location = caaResponse.headers['location'];
              if (location != null) {
                caaResponse = await fetch(
                  Uri.parse(location),
                  headers: {'User-Agent': _userAgent},
                );
              }
            }

            if (caaResponse.statusCode == 200) {
              final caaData = json.decode(caaResponse.body);
              final images = caaData['images'] as List?;
              if (images != null && images.isNotEmpty) {
                final frontImage = images.firstWhere(
                  (img) => img['front'] == true,
                  orElse: () => images[0],
                );
                final artworkUrl =
                    frontImage['thumbnails']?['500'] ?? frontImage['image'];
                if (artworkUrl != null) {
                  _urlCache.put(cacheKey, artworkUrl);
                  debugPrint(
                    'AlbumArtService: Found artwork on MusicBrainz: $artworkUrl',
                  );
                  return artworkUrl;
                }
              }
            }
          }
        }
        // Be polite between strategies, but never wait past the deadline.
        final wait = remainingBudget();
        if (wait <= Duration.zero) break;
        await Future.delayed(
          wait < const Duration(milliseconds: 500)
              ? wait
              : const Duration(milliseconds: 500),
        );
      }
    } catch (e) {
      debugPrint('AlbumArtService: Error fetching artwork: $e');
    }

    return null;
  }
}
