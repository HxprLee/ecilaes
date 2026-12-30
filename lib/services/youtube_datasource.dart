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
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:crypto/crypto.dart';
import 'package:ytmusicapi_dart/ytmusicapi_dart.dart' as ytmusic;
import 'package:ytmusicapi_dart/enums.dart' as ytmusic_enums;
export 'streaming/search_filter_type.dart' show SearchFilterType;
import 'package:ytmusicapi_dart/navigation.dart';
import 'package:ytmusicapi_dart/parsers/browsing.dart';
import 'package:ytmusicapi_dart/parsers/songs.dart';
import 'package:flutter/foundation.dart';
import '../models/song.dart';
import '../models/song_extensions.dart';
import '../signals/settings_signal.dart';
import 'curl_service.dart';
import 'yt_cache_helper.dart';
import 'streaming/streaming_datasource.dart';
import 'yt_catalog_rust.dart';
import 'streaming/search_filter_type.dart';

/// Simple bounded LRU cache. Oldest entry is evicted once `maxSize`
/// is exceeded.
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

  bool containsKey(K key) => _map.containsKey(key);
  void remove(K key) => _map.remove(key);
  void clear() => _map.clear();
  Iterable<MapEntry<K, V>> get entries => _map.entries;
}

class YoutubeDatasource implements StreamingDatasource {
  static final YoutubeDatasource _instance = YoutubeDatasource._internal();
  factory YoutubeDatasource() => _instance;
  YoutubeDatasource._internal();

  @override
  SongSource get source => SongSource.youtubeMusic;

  @override
  String get displayName => 'YouTube Music';

  @override
  String get iconName => 'youtube';

  @override
  bool get isAuthenticated => _cookies != null && _cookies!.isNotEmpty;

  ytmusic.YTMusic? _ytm;
  String? _cacheDir;

  /// In-memory LRU cache of radio song lists keyed by videoId. Bounded so
  /// power-radio users don't accumulate unbounded memory.
  final _LruCache<String, List<Song>> _radioCache = _LruCache(maxSize: 100);
  Timer? _persistDebounce;
  bool _initialized = false;
  bool _initializing = false;
  String? _cookies;
  Completer<void>? _initCompleter;

  /// Cache: videoId → high-res YouTube Music thumbnail URL (square).
  /// Bounded so the URL cache cannot grow forever across the session.
  final _LruCache<String, String> _thumbnailCache = _LruCache(maxSize: 500);
  final Map<String, Future<String>> _artworkLookups = {};

  static const _ytFrameFallback = 'https://i.ytimg.com/vi/';

  static String _ytVideoFrame(String videoId) =>
      videoId.isEmpty ? '' : '$_ytFrameFallback$videoId/sddefault.jpg';

  static bool _isYtVideoThumbnail(String? url) {
    if (url == null || url.isEmpty) return false;
    final uri = Uri.tryParse(url.startsWith('//') ? 'https:$url' : url);
    final host = uri?.host.toLowerCase() ?? '';
    return host == 'img.youtube.com' || host == 'i.ytimg.com';
  }

  /// Returns cached YTM square artwork for [videoId], fetching it once via
  /// YTM search on a miss. Falls back to a YouTube video frame so a genuine
  /// video always has thumbnail art.
  Future<String> _ytmArtworkFor(String videoId) async {
    if (videoId.isEmpty) return '';
    final cached = _thumbnailCache.get(videoId);
    if (cached != null && !_isYtVideoThumbnail(cached)) return cached;

    final pending = _artworkLookups[videoId];
    if (pending != null) return pending;

    final lookup = _fetchYtmArtwork(videoId).whenComplete(
      () => _artworkLookups.remove(videoId),
    );
    _artworkLookups[videoId] = lookup;
    return lookup;
  }

  Future<String> _fetchYtmArtwork(String videoId) async {
    try {
      final results = await _sendRequest('search', {
        'query': videoId,
        'params': 'EgWKAQIIAWoMEA4QChADEAQQCRAF',
      });
      final sections = nav(results, [
        ...SINGLE_COLUMN_TAB,
        ...SECTION_LIST,
      ], nullIfAbsent: true) as List?;
      if (sections != null) {
        for (final section in sections) {
          final contents = (section as Map)['contents'] ?? section['items'];
          if (contents is! List) continue;
          for (final raw in contents) {
            if (raw is! Map) continue;
            final item = _normalizeYtmItem(Map<String, dynamic>.from(raw));
            if (item['videoId'] == videoId) {
              final song = mapToSong(item);
              final url = song?.thumbnailUrl;
              if (url != null && url.isNotEmpty && !_isYtVideoThumbnail(url)) {
                _thumbnailCache.put(videoId, url);
                return url;
              }
            }
          }
        }
      }
    } catch (e) {
      debugPrint('YTM artwork lookup error for $videoId: $e');
    }
    return _ytVideoFrame(videoId);
  }

  /// Get the cached YouTube Music artwork URL for a video ID.
  /// Resolves uncached IDs through YTM, falling back to a YT video frame.
  @override
  Future<String> getArtworkUrl(String videoId) => _ytmArtworkFor(videoId);

  /// Synchronous cache-only lookup for UI builders. Returns a YT video frame
  /// on miss; await [getArtworkUrl] to try the YTM square artwork lookup.
  String getCachedArtworkUrl(String videoId) {
    final cached = _thumbnailCache.get(videoId);
    if (cached != null && !_isYtVideoThumbnail(cached)) return cached;
    return _ytVideoFrame(videoId);
  }

  /// Get the artwork URL for a Song.
  /// Returns [song.thumbnailUrl] when it is YTM artwork or a video frame,
  /// otherwise falls back to the cached/looked-up artwork.
  @override
  Future<String> getSongArtworkUrl(Song song) async {
    if (!song.isYt) return '';
    final url = song.thumbnailUrl;
    if (url != null &&
        url.isNotEmpty &&
        (song.isYtVideo || !_isYtVideoThumbnail(url))) {
      return url;
    }
    return getArtworkUrl(song.path.streamingId);
  }

  /// Synchronous cache-only variant of [getSongArtworkUrl] for UI builders.
  String getCachedSongArtworkUrl(Song song) {
    if (!song.isYt) return '';
    final url = song.thumbnailUrl;
    if (url != null &&
        url.isNotEmpty &&
        (song.isYtVideo || !_isYtVideoThumbnail(url))) {
      return url;
    }
    return getCachedArtworkUrl(song.path.streamingId);
  }

  @override
  String getSongShareUrl(Song song) {
    if (song.isYt) {
      return 'https://music.youtube.com/watch?v=${song.streamingId}';
    }
    return '';
  }

  // --- Cache Getters ---
  @override
  Future<List<Map<String, dynamic>>?> getCachedHomeSections() async {
    final cached = await YTCacheHelper.readStampedCache('home_sections', maxAge: const Duration(minutes: 30));
    if (cached == null) return null;
    final data = cached.data;
    if (data is! List) return null;
    final sections = <Map<String, dynamic>>[];
    for (final rawSection in data) {
      final section = Map<String, dynamic>.from(rawSection);
      final items = section['items'] as List? ?? [];
      section['items'] = items.map((item) {
        if (item is Map) {
          return _normalizeYtmItem(item);
        }
        return <String, dynamic>{};
      }).toList();
      sections.add(section);
    }
    return sections;
  }

  @override
  Future<Map<String, dynamic>?> getCachedMoodCategories() async {
    final cached = await YTCacheHelper.readStampedCache('mood_categories', maxAge: const Duration(minutes: 30));
    if (cached == null) return null;
    if (cached.data is Map) return Map<String, dynamic>.from(cached.data);
    return null;
  }

  @override
  Future<List<Map<String, dynamic>>?> getCachedMoodPlaylists(String params) async {
    final safeParams = params.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
    final cached = await YTCacheHelper.readCache('mood_playlists_$safeParams');
    if (cached is List) return cached.map((e) => Map<String, dynamic>.from(e)).toList();
    return null;
  }

  @override
  Future<List<Map<String, dynamic>>?> getCachedLibraryPlaylists() async {
    final cached = await YTCacheHelper.readCache('library_playlists');
    if (cached is List) return cached.map((e) => Map<String, dynamic>.from(e)).toList();
    return null;
  }

  @override
  Future<List<Map<String, dynamic>>?> getCachedLibraryAlbums() async {
    final cached = await YTCacheHelper.readCache('library_albums');
    if (cached is List) return cached.map((e) => Map<String, dynamic>.from(e)).toList();
    return null;
  }

  @override
  Future<List<Map<String, dynamic>>?> getCachedLibraryArtists() async {
    final cached = await YTCacheHelper.readCache('library_artists');
    if (cached is List) return cached.map((e) => Map<String, dynamic>.from(e)).toList();
    return null;
  }

  @override
  Future<Map<String, dynamic>?> getCachedExplore() async {
    final cached = await YTCacheHelper.readStampedCache('explore', maxAge: const Duration(minutes: 30));
    if (cached == null) return null;
    if (cached.data is Map) return Map<String, dynamic>.from(cached.data);
    return null;
  }

  // ---------------------
  @override
  Future<void> init({bool force = false}) async {
    if (_initialized && !force) return;
    if (_initializing) {
      await _initCompleter?.future;
      return;
    }
    
    _initialized = false;
    _initCompleter = Completer<void>();
    _initializing = true;

    // Set up the cache directory for radio persistence.
    try {
      final dir = await getApplicationDocumentsDirectory();
      _cacheDir = '${dir.path}/ecilaes_cache';
      await _loadRadioCache();
    } catch (_) {}

    try {
      if (settingsSignal.useRustYtCatalog.value) {
        await ytCatalogRust.init(force: true);
        _cookies = settingsSignal.ytAuthCookie.value;
        _initialized = true;
        _initializing = false;
        debugPrint('YouTube Music Datasource initialized with Rust catalog.');
        _initCompleter!.complete();
        return;
      }
      debugPrint('YouTube Music Datasource: Starting initialization...');
      
      final rawAuthCookie = settingsSignal.ytAuthCookie.value;
      final authCookie = rawAuthCookie?.replaceAll(RegExp(r'[^\x20-\x7E]'), '');
      
      // Create a custom Dio interceptor to force the correct Cookie and Authorization headers
      final customDio = Dio();
      customDio.interceptors.add(InterceptorsWrapper(
        onRequest: (options, handler) {
          final headers = options.headers;
          final realCookie = (authCookie != null && authCookie.isNotEmpty) 
              ? authCookie 
              : headers['cookie']?.toString().replaceAll(RegExp(r'[^\x20-\x7E]'), '');
              
          if (realCookie != null) {
            headers.remove('cookie');
            headers.remove('Cookie');
            headers['Cookie'] = realCookie;
            
            // Calculate and inject proper SAPISIDHASH
            try {
              final cookies = <String, String>{};
              for (final pair in realCookie.replaceAll('"', '').split(';')) {
                final idx = pair.indexOf('=');
                if (idx != -1) {
                  final key = pair.substring(0, idx).trim();
                  final val = pair.substring(idx + 1).trim();
                  if (key.isNotEmpty) cookies[key] = val;
                }
              }
              final sapisid = cookies['SAPISID'] ?? cookies['__Secure-3PAPISID'] ?? cookies['__Secure-1PAPISID'];
              if (sapisid != null) {
                final unixTimestamp = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
                final bytes = utf8.encode('$unixTimestamp $sapisid https://music.youtube.com');
                final hash = sha1.convert(bytes).toString();
                headers['authorization'] = 'SAPISIDHASH ${unixTimestamp}_$hash';
              } else {
                // Cookie is set but contains no SAPISID/*PAPISID — auth
                // calls will run anonymously and may 401/403. Surface
                // the warning so the user can re-login from
                // Settings → YouTube.
                debugPrint(
                  'YoutubeDatasource: ytAuthCookie is set but no SAPISID or '
                  '__Secure-*PAPISID found — auth requests will be anonymous. '
                  'Re-login from Settings → YouTube.',
                );
              }
            } catch (_) {}
          }
          return handler.next(options);
        }
      ));

      if (authCookie != null && authCookie.isNotEmpty) {
        // Pass authType = browser by including SAPISIDHASH; the interceptor will
        // overwrite the Authorization header with the properly computed value on each
        // request so the library's initial sapisidFromCookie(authorization) doesn't matter.
        final authContent = jsonEncode({
          'cookie': authCookie,
          'authorization': 'SAPISIDHASH dummy_value',
          'origin': 'https://music.youtube.com'
        });
        _ytm = await ytmusic.YTMusic.create(auth: authContent, requestsSession: customDio);
        debugPrint('YouTube Music Datasource initialized with user provided cookie.');
      } else {
        _ytm = await ytmusic.YTMusic.create(requestsSession: customDio);
        
        try {
          final response = await CurlService.get(
            'https://music.youtube.com/',
            userAgent: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
          );
          _cookies = response.headers['set-cookie'];
          if (_cookies != null) {
             // Same: authType = browser; interceptor computes correct SAPISIDHASH per request.
             final authContent = jsonEncode({
               'cookie': _cookies,
               'authorization': 'SAPISIDHASH dummy_value',
               'origin': 'https://music.youtube.com'
             });
             _ytm = await ytmusic.YTMusic.create(auth: authContent, requestsSession: customDio);
             debugPrint('YouTube Music Datasource established session with cookies.');
          }
        } catch (e) {
          debugPrint('YouTube Music session establishment failed (not critical): $e');
        }
      }

      _initialized = true;
      _initializing = false;
      debugPrint('YouTube Music Datasource initialized successfully.');
      _initCompleter!.complete();
    } catch (e) {
      debugPrint('YouTube Music Datasource CRITICAL initialization error: $e');
      // Leave _initialized false so the next call retries instead of
      // returning early with a null _ytm and crashing on use.
      _initialized = false;
      _initializing = false;
      _initCompleter!.complete();
    }
  }

  @override
  String transformThumbnail(String? url, {bool isYtVideo = false}) {
    if (url == null || url.isEmpty) return '';

    // Fix protocol-relative URLs (e.g. //lh3.googleusercontent.com/...).
    if (url.startsWith('//')) {
      url = 'https:$url';
    }

    if (_isYtVideoThumbnail(url)) {
      // YTM video results carry sqp/rs tokens that can reset the connection.
      final uri = Uri.tryParse(url);
      if (uri != null && uri.hasQuery) {
        final safe = uri.queryParameters.entries
            .where((e) => e.key != 'sqp' && e.key != 'rs')
            .map((e) => '${e.key}=${e.value}')
            .join('&');
        url = safe.isEmpty
            ? '${uri.scheme}://${uri.host}${uri.path}'
            : '${uri.scheme}://${uri.host}${uri.path}?$safe';
      }
      // Upgrade lower-res frames only; never downgrade maxresdefault.jpg.
      return url.replaceAll(RegExp(r'/(hq|mq)default\.jpg$'), '/sddefault.jpg');
    }

    // Upgrade Google-hosted image size parameters to high-res.
    return url
        .replaceAll(RegExp(r'w\d+-h\d+'), 'w600-h600')
        .replaceAll('=s60', '=s600')
        .replaceAll('=s120', '=s600')
        .replaceAll('=s68', '=s600');
  }

  /// Pick the highest-resolution thumbnail URL from a raw item.
  /// Prefers YTM square art for music; video frames only for video items.
  static String? _pickThumbnailUrl(Map<String, dynamic> dItem, {bool isYtVideo = false}) {
    for (final key in ['thumbnails', 'thumbnail']) {
      final dynamic value = dItem[key];
      if (value is List) {
        for (var i = value.length - 1; i >= 0; i--) {
          final url = value[i]['url']?.toString();
          if (url != null && url.isNotEmpty &&
              (isYtVideo || !_isYtVideoThumbnail(url))) {
            return url;
          }
        }
      } else if (value is Map) {
        final nested = value['thumbnails'];
        final candidates = nested is List
            ? nested.reversed
            : [value];
        for (final entry in candidates) {
          final url = entry is Map ? entry['url']?.toString() : null;
          if (url != null && url.isNotEmpty &&
              (isYtVideo || !_isYtVideoThumbnail(url))) {
            return url;
          }
        }
      }
    }
    return null;
  }

  static String? _staticNavString(dynamic node, List<String> path) {
    dynamic current = node;
    for (final key in path) {
      if (current is! Map) return null;
      current = current[key];
    }
    return current is String ? current : null;
  }

  static bool _isVideoItem(dynamic item) {
    if (item is! Map) return false;
    final resultType = (item['resultType'] ?? item['result_type'])?.toString().toLowerCase();
    if (resultType == 'video') return true;
    if (resultType == 'song') return false;
    final videoType = (item['videoType'] ?? item['video_type'])?.toString();
    if (videoType != null && videoType.isNotEmpty) {
      return videoType != 'MUSIC_VIDEO_TYPE_ATV';
    }
    final category = (item['category'] ?? item['type'])?.toString().toLowerCase();
    if (category == 'videos' || category == 'video') return true;
    // Raw YTM home/browse renderers mark official music videos with
    // MUSIC_VIDEO_TYPE_OMV / MUSIC_VIDEO_TYPE_UGC instead of ATV.
    final raw = item['musicResponsiveListItemRenderer'] ??
        item['musicTwoRowItemRenderer'];
    if (raw is Map) {
      final mvType = _staticNavString(raw, [
        'overlay', 'musicItemThumbnailOverlayRenderer', 'content',
        'musicPlayButtonRenderer', 'playNavigationEndpoint',
        'watchEndpointMusicSupportedConfigs', 'watchEndpointMusicConfig',
        'musicVideoType',
      ]) ?? _staticNavString(raw, [
        'navigationEndpoint', 'watchEndpointMusicSupportedConfigs',
        'watchEndpointMusicConfig', 'musicVideoType',
      ]);
      if (mvType != null && mvType.isNotEmpty) {
        return mvType != 'MUSIC_VIDEO_TYPE_ATV';
      }
    }
    return false;
  }

  @override
  Song? mapToSong(dynamic item) {
    try {
      // ytmusicapi_dart returns maps
      final Map<String, dynamic> dItem = item is Map ? Map<String, dynamic>.from(item) : {};

      final String videoId = (dItem['videoId'] ?? '').toString();
      if (videoId.isEmpty) {
        debugPrint('YTM mapToSong: skipping item without videoId (${dItem['title']})');
        return null;
      }
      final String title = dItem['title'] ?? dItem['name'] ?? 'Unknown Title';

      final List<dynamic> artists = dItem['artists'] ?? [];
      final String artistName = artists.isNotEmpty
          ? artists.map((a) => (a as Map)['name'] ?? 'Unknown').join(', ')
          : 'Unknown Artist';

      final dynamic album = dItem['album'];
      String? albumName;
      if (album != null) {
        if (album is Map) {
          albumName = album['name'];
        } else if (album is String) {
          albumName = album;
        }
      }

      final int? durationMs = dItem['durationMs'] ??
          (dItem['durationSeconds'] is num
              ? (dItem['durationSeconds'] as num).toInt() * 1000
              : null);

      final isYtVideo = _isVideoItem(dItem);
      final rawUrl = _pickThumbnailUrl(dItem, isYtVideo: isYtVideo);
      final transformed = transformThumbnail(rawUrl, isYtVideo: isYtVideo);
      final String? thumbnailUrl = transformed.isNotEmpty
          ? transformed
          : (isYtVideo ? _ytVideoFrame(videoId) : _thumbnailCache.get(videoId));
      if (thumbnailUrl != null && !isYtVideo) {
        _thumbnailCache.put(videoId, thumbnailUrl);
      }

      return Song(
        path: 'yt:$videoId',
        title: title,
        artist: artistName,
        album: albumName,
        duration: durationMs != null && durationMs > 0 ? Duration(milliseconds: durationMs) : null,
        hasAlbumArt: thumbnailUrl != null,
        thumbnailUrl: thumbnailUrl,
        isYtVideo: isYtVideo,
      );
    } catch (e) {
      // Fallback for malformed track data (e.g. watch playlist items with non-standard structure)
      final Map<String, dynamic> dItem = item is Map ? Map<String, dynamic>.from(item) : {};
      final videoId = dItem['videoId']?.toString() ?? '';
      if (videoId.isEmpty) return null;
      final title = dItem['title']?.toString() ?? dItem['name']?.toString() ?? 'Unknown Title';
      debugPrint('mapToSong fallback for videoId=$videoId: $e');
      return Song(
        path: 'yt:$videoId',
        title: title,
        hasAlbumArt: true,
        thumbnailUrl: _isVideoItem(dItem) ? _ytVideoFrame(videoId) : null,
        isYtVideo: _isVideoItem(dItem),
      );
    }
  }

  /// Get search suggestions for a query string.
  @override
  Future<List<String>> getSearchSuggestions(String query) async {
    await init();
    if (settingsSignal.useRustYtCatalog.value) {
      try {
        return await ytCatalogRust.getSearchSuggestions(query);
      } catch (e) {
        debugPrint('YTM getSearchSuggestions (Rust) error: $e');
        return [];
      }
    }
    if (_ytm == null) return [];
    try {
      final results = await _ytm!.getSearchSuggestions(query);
      if (results is List) {
        return results.map((e) => e.toString()).toList();
      }
      return [];
    } catch (e) {
      debugPrint('YTM getSearchSuggestions error: $e');
      return [];
    }
  }

  /// Generic search with optional filter. Returns raw maps.
  /// Set [limit] to request more results (uses continuation to fill up to limit).
  @override
  Future<List<Map<String, dynamic>>> search(String query, {SearchFilterType? filter, int limit = 20}) async {
    await init();
    if (settingsSignal.useRustYtCatalog.value) {
      try {
        final page = await ytCatalogRust.searchPage(
          query,
          filter: filter,
        );
        final results = page.items;
        // Only follow continuations when a caller asks for more than the
        // first page; the UI loads extra pages incrementally instead.
        var token = page.continuation;
        var remaining = limit - results.length;
        while (token != null && token.isNotEmpty && remaining > 0) {
          final next = await ytCatalogRust.searchContinuation(
            token,
            filter: filter,
          );
          final items = next.items;
          if (items.isEmpty) break;
          results.addAll(items.take(remaining));
          token = next.continuation;
          remaining -= items.length;
        }
        return results;
      } catch (e) {
        debugPrint('YTM search (Rust) error ($filter): $e');
        return [];
      }
    }
    if (_ytm == null) {
      debugPrint('YTM search error: YTMusic is not initialized.');
      return [];
    }
    try {
      final results = await _ytm!.search(
        query,
        filter: filter == null ? null : ytmusic_enums.SearchFilterType.values.byName(filter.name),
        limit: limit,
      );
      return results.map((r) {
        final map = r is Map ? Map<String, dynamic>.from(r) : <String, dynamic>{};
        if (filter == SearchFilterType.videos && map['resultType'] == null) {
          map['resultType'] = 'video';
        }
        return map;
      }).toList();
    } catch (e) {
      debugPrint('YTM search error ($filter): $e');
      return [];
    }
  }

  /// Convenience: search songs only and return Song models.
  @override
  Future<List<Song>> searchSongs(String query, {int limit = 20}) async {
    final results = await search(query, filter: SearchFilterType.songs, limit: limit);
    return results.map(mapToSong).whereType<Song>().toList();
  }

  /// Fetch metadata for a single YouTube/YTMusic videoId.
  ///
  /// Best-effort: uses YTM search filtered by videoId. When the lookup fails
  /// (offline, videoId not indexed, etc.) returns a Song with the raw
  /// `yt:<id>` path so callers can still attempt playback.
  Future<Song> getSongByVideoId(String videoId) async {
    if (videoId.isEmpty) {
      return Song.fromPath('yt:$videoId');
    }
    try {
      final results = await _sendRequest('search', {
        'query': videoId,
        'params': 'EgWKAQIIAWoMEA4QChADEAQQCRAF',
      });
      final sections = nav(results, [
        ...SINGLE_COLUMN_TAB,
        ...SECTION_LIST,
      ]) as List;
      for (final section in sections) {
        final contents = (section as Map)['contents'] ?? section['items'];
        if (contents is! List) continue;
        for (final raw in contents) {
          if (raw is! Map) continue;
          final item = _normalizeYtmItem(Map<String, dynamic>.from(raw));
          if (item['videoId'] == videoId) {
            final song = mapToSong(item);
            if (song?.thumbnailUrl != null && song!.thumbnailUrl!.isNotEmpty) {
              _thumbnailCache.put(videoId, song.thumbnailUrl!);
            }
            return song ?? Song.fromPath('yt:$videoId');
          }
        }
      }
    } catch (e) {
      debugPrint('YTM getSongByVideoId error: $e');
    }
    return Song.fromPath('yt:$videoId');
  }

  /// StreamingDatasource.id-based wrapper: takes a [providerId] (e.g., `dQw4w9WgXcQ`)
  /// without the `yt:` prefix and delegates to [getSongByVideoId].
  @override
  Future<Song> getSongById(String id) async => getSongByVideoId(id);

  /// Cache thumbnails from a raw YTM item map (song, album, artist, playlist).
  /// Call this on every item to ensure the thumbnail cache is populated.
  void cacheThumbnailsFromItem(Map<String, dynamic> item) {
    final videoId = item['videoId'];
    if (videoId is String && videoId.isNotEmpty) {
      final rawUrl = _pickThumbnailUrl(item, isYtVideo: _isVideoItem(item));
      if (rawUrl != null && rawUrl.isNotEmpty) {
        final url = transformThumbnail(rawUrl);
        if (url.isNotEmpty) _thumbnailCache.put(videoId, url);
      }
    }
  }

  @visibleForTesting
  List<Map<String, dynamic>> parseWatchPlaylistSafeForTest(List<dynamic> contents) =>
      _parseWatchPlaylistSafe(contents);

  @visibleForTesting
  dynamic homeContinuation(Map<String, dynamic> response) => nav(response, [
        ...SINGLE_COLUMN_TAB,
        'sectionListRenderer',
        'continuations',
        0,
      ], nullIfAbsent: true);

  @override
  Future<List<Map<String, dynamic>>> getHomeSections() async {
    await init();
    if (settingsSignal.useRustYtCatalog.value) {
      try {
        final sections = await ytCatalogRust.getHomeSections();
        final mapped = sections.map((section) {
          final items = (section['items'] as List? ?? []).map((item) {
            if (item is! Map) return <String, dynamic>{};
            final normalized = Map<String, dynamic>.from(item);
            if (_isVideoItem(item)) normalized['resultType'] = 'video';
            final browseId = normalized['browseId']?.toString() ?? '';
            if (browseId.startsWith('VL')) {
              normalized['browseId'] = browseId.substring(2);
            }
            return normalized;
          }).toList();
          return <String, dynamic>{'title': section['title'], 'items': items};
        }).toList();
        YTCacheHelper.writeStampedCache('home_sections', mapped);
        return mapped;
      } catch (e) {
        debugPrint('YTM getHomeSections (Rust) error: $e');
        return [];
      }
    }
    try {
      final body = <String, dynamic>{'browseId': 'FEmusic_home'};
      final response = await _sendRequest('browse', body);
      final results = nav(response, [...SINGLE_COLUMN_TAB, ...SECTION_LIST]);
      final home = parseMixedContent(List<Map<String, dynamic>>.from(results as List));

      // Rust get_home follows sectionListContinuation up to the section
      // limit; mirror that so both catalog paths show the same sections.
      const maxSections = 40;
      const maxContinuations = 20;
      dynamic continuation = homeContinuation(response);
      for (var page = 0;
          page < maxContinuations && home.length < maxSections && continuation != null;
          page++) {
        String? token;
        if (continuation is Map) {
          token = continuation['continuationCommand']?['token']?.toString() ??
              continuation['nextContinuationData']?['continuation']?.toString() ??
              continuation['nextContinuationData']?['token']?.toString();
        }
        if (token == null || token.isEmpty) break;
        final encoded = Uri.encodeComponent(token);
        final Map<String, dynamic> next;
        try {
          next = await _sendRequest(
            'browse',
            {'browseId': 'FEmusic_home'},
            additionalParams: '&ctoken=$encoded&continuation=$encoded',
          );
        } catch (e) {
          debugPrint('YTM getHome continuation error: $e');
          break;
        }
        final rows = nav(next, [
          'continuationContents',
          'sectionListContinuation',
          'items',
        ], nullIfAbsent: true) as List?;
        if (rows == null || rows.isEmpty) break;
        home.addAll(parseMixedContent(List<Map<String, dynamic>>.from(rows)));
        continuation = nav(next, [
          'continuationContents',
          'sectionListContinuation',
          'continuations',
          0,
        ], nullIfAbsent: true);
      }

      final mapped = home.take(maxSections).map((section) {
        final contents = section['contents'] as List? ?? [];
        final normalizedContents = contents.map((item) {
          if (item is Map) {
            return _normalizeYtmItem(item);
          }
          return <String, dynamic>{};
        }).toList();
        return <String, dynamic>{
          'title': section['title'],
          'items': normalizedContents,
        };
      }).toList();
      YTCacheHelper.writeStampedCache('home_sections', mapped);
      return mapped;
    } catch (e) {
      debugPrint('YTM getHome error: $e');
      return [];
    }
  }

  @override
  Future<Map<String, dynamic>> getMoodCategories() async {
    await init();
    try {
      final response = await _sendRequest('browse', {'browseId': 'FEmusic_moods_and_genres'});
      
      final sections = <String, dynamic>{};
      final results = response['contents']?['singleColumnBrowseResultsRenderer']?['tabs']?[0]?['tabRenderer']?['content']?['sectionListRenderer']?['contents'];
      
      if (results is List) {
        for (final section in results) {
          final grid = section['gridRenderer'];
          if (grid == null) continue;
          
          final title = grid['header']?['gridHeaderRenderer']?['title']?['runs']?[0]?['text'];
          if (title == null) continue;
          
          final items = grid['items'];
          if (items is! List) continue;
          
          final categoryList = <Map<String, dynamic>>[];
          for (final item in items) {
            final cat = item['musicNavigationButtonRenderer'];
            if (cat == null) continue;
            categoryList.add({
              'title': cat['buttonText']?['runs']?[0]?['text'] ?? '',
              'params': cat['clickCommand']?['browseEndpoint']?['params'] ?? '',
            });
          }
          sections[title] = categoryList;
        }
      }
      YTCacheHelper.writeStampedCache('mood_categories', sections);
      return sections;
    } catch (e) {
      debugPrint('YTM getMoodCategories error: $e');
      return {};
    }
  }

  @override
  Future<List<Map<String, dynamic>>> getMoodPlaylists(String params) async {
    await init();
    try {
      final res = await _sendRequest('browse', {
        'browseId': 'FEmusic_moods_and_genres_category',
        'params': params,
      });

      final contents = res['contents']?['singleColumnBrowseResultsRenderer']
          ?['tabs']?[0]?['tabRenderer']?['content']?['sectionListRenderer']
          ?['contents'];

      final List<Map<String, dynamic>> sections = [];

      if (contents is List) {
        for (final section in contents) {
          if (section.containsKey('gridRenderer')) {
            final title = section['gridRenderer']['header']
                ?['gridHeaderRenderer']?['title']?['runs']?[0]?['text'];
            final items = section['gridRenderer']['items'] as List?;
            if (title != null && items != null && items.isNotEmpty) {
              final parsedItems = _parseTwoRowItems(items);
              if (parsedItems.isNotEmpty) {
                sections.add({
                  'title': title,
                  'items': parsedItems,
                });
              }
            }
          } else if (section.containsKey('musicCarouselShelfRenderer')) {
            final title = section['musicCarouselShelfRenderer']['header']
                    ?['musicCarouselShelfBasicHeaderRenderer']?['title']
                ?['runs']?[0]?['text'];
            final items =
                section['musicCarouselShelfRenderer']['contents'] as List?;
            if (title != null && items != null && items.isNotEmpty) {
              final parsedItems = _parseTwoRowItems(items);
              if (parsedItems.isNotEmpty) {
                sections.add({
                  'title': title,
                  'items': parsedItems,
                });
              }
            }
          }
        }
      }
      final safeParams = params.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
      YTCacheHelper.writeCache('mood_playlists_$safeParams', sections);
      return sections;
    } catch (e) {
      debugPrint('YTM getMoodPlaylists error: $e');
      return [];
    }
  }

  Future<Map<String, dynamic>> _sendRequest(
    String endpoint,
    Map<String, dynamic> body, {
    String additionalParams = '',
  }) async {
    final rawUserCookie = settingsSignal.ytAuthCookie.value;
    final userCookie = rawUserCookie?.replaceAll(RegExp(r'[^\x20-\x7E]'), '');
    
    final headers = {
      'user-agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      'accept': '*/*',
      'content-type': 'application/json',
      'origin': 'https://music.youtube.com',
    };
    
    if (userCookie != null && userCookie.isNotEmpty) {
      headers['cookie'] = userCookie;
      try {
        final cookies = <String, String>{};
        for (final pair in userCookie.replaceAll('"', '').split(';')) {
          final kv = pair.split('=');
          if (kv.length == 2) cookies[kv[0].trim()] = kv[1].trim();
        }
        final sapisid = cookies['SAPISID'] ?? cookies['__Secure-3PAPISID'] ?? cookies['__Secure-1PAPISID'];
        if (sapisid != null) {
          final unixTimestamp = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
          final bytes = utf8.encode('$unixTimestamp $sapisid https://music.youtube.com');
          final hash = sha1.convert(bytes).toString();
          headers['authorization'] = 'SAPISIDHASH ${unixTimestamp}_$hash';
        }
      } catch (_) {}
    }
    
    body['context'] = {
      'client': {
        'clientName': 'WEB_REMIX',
        'clientVersion': '1.20240101.01.00',
        'gl': 'US',
        'hl': 'en',
      },
      'user': {
        'enableUsemsg': true,
        'usemsg': true,
      },
    };

    try {
      final response = await http
          .post(
            Uri.parse('https://music.youtube.com/youtubei/v1/$endpoint?alt=json$additionalParams'),
            headers: headers,
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        return jsonDecode(response.body);
      } else {
        debugPrint('YTM HTTP Error: ${response.statusCode}');
      }
    } catch (e) {
      debugPrint('YTM Request Exception: $e');
    }
    return {};
  }

  @override
  Future<List<Map<String, dynamic>>> getLibraryPlaylists() async {
    await init();
    try {
      final res = await _sendRequest('browse', {'browseId': 'FEmusic_liked_playlists'});

      final contents = res['contents']?['singleColumnBrowseResultsRenderer']
          ?['tabs']?[0]?['tabRenderer']?['content']?['sectionListRenderer']
          ?['contents'];

      if (contents is List && contents.isNotEmpty) {
        final gridItems = contents.first['gridRenderer']?['items'] ??
            contents.first['musicPlaylistShelfRenderer']?['contents'];
        if (gridItems is List) {
          final parsed = _parseTwoRowItems(gridItems);
          YTCacheHelper.writeCache('library_playlists', parsed);
          return parsed;
        }
      }
      return [];
    } catch (e) {
      debugPrint('YTM getLibraryPlaylists error: $e');
      return [];
    }
  }

  @override
  Future<List<Map<String, dynamic>>> getLibraryAlbums() async {
    await init();
    try {
      final res = await _sendRequest('browse', {'browseId': 'FEmusic_liked_albums'});

      final contents = res['contents']?['singleColumnBrowseResultsRenderer']
          ?['tabs']?[0]?['tabRenderer']?['content']?['sectionListRenderer']
          ?['contents'];

      if (contents is List && contents.isNotEmpty) {
        final gridItems = contents.first['gridRenderer']?['items'];
        if (gridItems is List) {
          final parsed = _parseTwoRowItems(gridItems);
          YTCacheHelper.writeCache('library_albums', parsed);
          return parsed;
        }
      }
      return [];
    } catch (e) {
      debugPrint('YTM getLibraryAlbums error: $e');
      return [];
    }
  }

  @override
  Future<List<Map<String, dynamic>>> getLibraryArtists() async {
    await init();
    try {
      final res = await _sendRequest('browse', {'browseId': 'FEmusic_library_corpus_track_artists'});

      final contents = res['contents']?['singleColumnBrowseResultsRenderer']
          ?['tabs']?[0]?['tabRenderer']?['content']?['sectionListRenderer']
          ?['contents'];

      if (contents is List && contents.isNotEmpty) {
        final gridItems = contents.first['musicImmersiveCarouselShelfRenderer']?['contents'] ?? 
            contents.first['gridRenderer']?['items'];
        if (gridItems is List) {
          final parsed = _parseTwoRowItems(gridItems);
          YTCacheHelper.writeCache('library_artists', parsed);
          return parsed;
        }
      }
      return [];
    } catch (e) {
      debugPrint('YTM getLibraryArtists error: $e');
      return [];
    }
  }

  /// Normalize a raw YTM API item (e.g. from getHome) into a flat map with
  /// videoId, title, artists, album, thumbnail(s), and playlistId at the top
  /// level — the same shape that mapToSong expects.
  Map<String, dynamic> _normalizeYtmItem(dynamic item) {
    if (item is! Map) return {};
    final Map<String, dynamic> dItem = Map<String, dynamic>.from(item);

    // Already flat (e.g. search results, album tracks)
    if (dItem.containsKey('videoId') && dItem['videoId'] is String) {
      if (dItem['resultType'] == null) {
        final videoType = dItem['videoType'];
        if (videoType != null && videoType.toString().isNotEmpty) {
          dItem['resultType'] = videoType.toString() == 'MUSIC_VIDEO_TYPE_ATV'
              ? 'song'
              : 'video';
        }
      }
      return dItem;
    }

    // musicTwoRowItemRenderer — appears in carousels on home (e.g. "Listen again")
    final twoRow = dItem['musicTwoRowItemRenderer'];
    if (twoRow != null && twoRow is Map) {
      final normalized = <String, dynamic>{};
      final title = twoRow['title']?['runs']?[0]?['text'] ?? '';
      if (title.isNotEmpty) normalized['title'] = title;

      String browseId = twoRow['navigationEndpoint']?['browseEndpoint']?['browseId'] ?? '';
      if (browseId.startsWith('VL')) browseId = browseId.substring(2);
      if (browseId.isNotEmpty) normalized['browseId'] = browseId;

      // videoId from watchEndpoint or playlistId
      final watchVid = twoRow['navigationEndpoint']?['watchEndpoint']?['videoId'];
      if (watchVid != null && watchVid is String && watchVid.isNotEmpty) {
        normalized['videoId'] = watchVid;
      }
      if (_isVideoItem(twoRow)) normalized['resultType'] = 'video';

      // Subtitle -> artists + album
      final subtitleRuns = twoRow['subtitle']?['runs'];
      if (subtitleRuns is List && subtitleRuns.isNotEmpty) {
        final subtitleText = subtitleRuns.map((r) => r['text'] ?? '').join('');
        _parseSubtitleIntoArtistsAndAlbum(subtitleText, normalized);
      }

      // Thumbnail
      final thumbs = twoRow['thumbnailRenderer']?['musicThumbnailRenderer']?['thumbnail']?['thumbnails'];
      if (thumbs is List && thumbs.isNotEmpty) {
        normalized['thumbnails'] = thumbs;
      }

      return normalized;
    }

    // musicResponsiveListItemRenderer — used on home song sections
    final renderer = dItem['musicResponsiveListItemRenderer'];
    if (renderer != null && renderer is Map) {
      final normalized = <String, dynamic>{};

      // Thumbnail
      final thumbData = renderer['thumbnail'];
      if (thumbData is Map) {
        final thumbs = thumbData['musicThumbnailRenderer']?['thumbnail']?['thumbnails'];
        if (thumbs is List && thumbs.isNotEmpty) {
          normalized['thumbnails'] = thumbs;
        }
      }

      // Title — first flex column
      final flex0 = renderer['flexColumns']?[0]?['musicFlexibleMatrixColumnRenderer'];
      if (flex0 is Map) {
        final text = flex0['text']?['runs'];
        if (text is List && text.isNotEmpty) {
          normalized['title'] = text[0]['text'] ?? '';
        }
      }

      // Subtitle — second flex column (typically "Artist · Album" or just "Artist")
      String subtitleText = '';
      final flex1 = renderer['flexColumns']?[1]?['musicFlexibleMatrixColumnRenderer'];
      if (flex1 is Map) {
        final text = flex1['text']?['runs'];
        if (text is List && text.isNotEmpty) {
          subtitleText = text.map((r) => r['text'] ?? '').join('');
        }
      }
      if (subtitleText.isNotEmpty) {
        _parseSubtitleIntoArtistsAndAlbum(subtitleText, normalized);
      }

      // videoId — watch endpoint on the overlay (playlistId for radio)
      final overlay = renderer['overlay'];
      if (overlay is Map) {
        final playBtn = overlay['musicItemThumbnailOverlayRenderer']?['content']?['musicPlayButtonRenderer'];
        if (playBtn is Map) {
          final watch = playBtn['playNavigationEndpoint']?['watchPlaylistEndpoint'];
          if (watch is Map) {
            final playlistId = watch['playlistId']?.toString() ?? '';
            final videoId = watch['videoId']?.toString() ?? '';
            // Prefer videoId if available, otherwise the playlistId (radio queue)
            normalized['videoId'] = videoId.isNotEmpty ? videoId : playlistId;
          }
        }
      }

      // Fallback: check browse/watch endpoint in nav endpoint
      if ((normalized['videoId']?.toString() ?? '').isEmpty) {
        final nav = renderer['navigationEndpoint'];
        if (nav is Map) {
          normalized['browseId'] = nav['browseEndpoint']?['browseId'] ?? '';
          normalized['videoId'] = nav['watchEndpoint']?['videoId']?.toString() ?? '';
        }
      }

      // playlistId at top level
      normalized['playlistId'] = dItem['playlistId'] ?? '';
      if (_isVideoItem(renderer)) normalized['resultType'] = 'video';

      return normalized;
    }

    return dItem;
  }

  /// Parse a subtitle string like "Artist · Album" or "Artist" into
  /// the 'artists' list (of maps with 'name') and 'album' string that
  /// mapToSong expects.
  void _parseSubtitleIntoArtistsAndAlbum(
      String subtitle, Map<String, dynamic> out) {
    final parts = subtitle.split('·');
    if (parts.length >= 2) {
      final artistPart = parts[0].trim();
      final albumPart = parts.sublist(1).join('·').trim();
      if (artistPart.isNotEmpty) {
        out['artists'] = [{'name': artistPart}];
      }
      if (albumPart.isNotEmpty) {
        out['album'] = albumPart;
      }
    } else if (parts.length == 1 && parts[0].trim().isNotEmpty) {
      out['artists'] = [{'name': parts[0].trim()}];
    }
  }

  List<Map<String, dynamic>> _parseTwoRowItems(List<dynamic> items, {bool isVideoSection = false}) {
    final List<Map<String, dynamic>> parsed = [];
    for (final item in items) {
      final renderer = item['musicTwoRowItemRenderer'];
      if (renderer == null) continue;

      final title = renderer['title']?['runs']?[0]?['text'] ?? 'Unknown';
      
      String browseId = renderer['navigationEndpoint']?['browseEndpoint']?['browseId'] ?? '';
      if (browseId.startsWith('VL')) browseId = browseId.substring(2);

      String thumbnailUrl = '';
      final thumbnails = renderer['thumbnailRenderer']?['musicThumbnailRenderer']?['thumbnail']?['thumbnails'];
      final isVideo = isVideoSection || _isVideoItem(renderer);
      if (thumbnails is List && thumbnails.isNotEmpty) {
        for (var i = thumbnails.length - 1; i >= 0; i--) {
          final url = transformThumbnail(thumbnails[i]['url']?.toString(), isYtVideo: isVideo);
          if (url.isNotEmpty) {
            thumbnailUrl = url;
            break;
          }
        }
      }
      final watchVid = renderer['navigationEndpoint']?['watchEndpoint']?['videoId'];

      String subtitle = '';
      final subtitles = renderer['subtitle']?['runs'];
      if (subtitles is List) {
        subtitle = subtitles.map((r) => r['text'] ?? '').join();
      }

      // Build thumbnails list to match what mapToSong expects (checks 'thumbnails')
      List<Map<String, dynamic>>? parsedThumbs;
      if (thumbnailUrl.isNotEmpty) {
        parsedThumbs = [{'url': thumbnailUrl}];
      }

      if (browseId.isNotEmpty || (isVideo && watchVid is String && watchVid.isNotEmpty)) {
        final entry = <String, dynamic>{
          'title': title,
          'thumbnailUrl': thumbnailUrl,
          'thumbnails': parsedThumbs,
          'subtitle': subtitle,
          'description': subtitle,
          'resultType': isVideo ? 'video' : null,
        };
        if (browseId.isNotEmpty) entry['browseId'] = browseId;
        if (isVideo && watchVid is String && watchVid.isNotEmpty) {
          entry['videoId'] = watchVid;
        }
        parsed.add(entry);
      }
    }
    return parsed;
  }

  List<Map<String, dynamic>> parseExploreSongRowsForTest(List<dynamic> items) =>
      _parseExploreSongRows(items);

  /// Parses song carousels in Explore (Top Songs). Those rows use
  /// `musicResponsiveListItemRenderer`, which carries a videoId rather than a
  /// browseId, so `_parseTwoRowItems` would drop every one of them.
  List<Map<String, dynamic>> _parseExploreSongRows(List<dynamic> items) {
    final parsed = <Map<String, dynamic>>[];
    for (final item in items) {
      if (item is! Map) continue;
      final mrlir = item['musicResponsiveListItemRenderer'];
      if (mrlir is Map) {
        parsed.add(_normalizeYtmItem({'musicResponsiveListItemRenderer': mrlir}));
      } else if (item['musicTwoRowItemRenderer'] is Map) {
        parsed.addAll(_parseTwoRowItems([item]));
      }
    }
    return parsed;
  }

  @override
  Future<Map<String, dynamic>> getExplore() async {
    await init();
    if (settingsSignal.useRustYtCatalog.value) {
      try {
        final explore = await ytCatalogRust.getExplore();
        YTCacheHelper.writeStampedCache('explore', explore);
        return explore;
      } catch (e) {
        debugPrint('YTM getExplore (Rust) error: $e');
        return {};
      }
    }
    try {
      final response = await _sendRequest('browse', {'browseId': 'FEmusic_explore'});
      
      final explore = <String, dynamic>{};
      final results = response['contents']?['singleColumnBrowseResultsRenderer']?['tabs']?[0]?['tabRenderer']?['content']?['sectionListRenderer']?['contents'];
      
      if (results is List) {
        for (final result in results) {
          final carousel = result['musicCarouselShelfRenderer'];
          if (carousel == null) continue;
          
          final browseId = carousel['header']?['musicCarouselShelfBasicHeaderRenderer']?['title']?['runs']?[0]?['navigationEndpoint']?['browseEndpoint']?['browseId'];
          if (browseId == null) continue;

          final contents = carousel['contents'];
          if (contents is! List) continue;

          if (browseId == 'FEmusic_new_releases_albums') {
            explore['new_releases'] = _parseTwoRowItems(contents);
          } else if (browseId == 'FEmusic_moods_and_genres') {
            final categoryList = <Map<String, dynamic>>[];
            for (final genre in contents) {
               final cat = genre['musicNavigationButtonRenderer'];
               if (cat == null) continue;
               categoryList.add({
                 'title': cat['buttonText']?['runs']?[0]?['text'] ?? '',
                 'params': cat['clickCommand']?['browseEndpoint']?['params'] ?? '',
               });
            }
            explore['moods_and_genres'] = categoryList;
          } else if (browseId == 'FEmusic_new_releases_videos') {
            explore['new_videos'] = _parseTwoRowItems(contents, isVideoSection: true);
          } else if (browseId.startsWith('VLPL')) {
            explore['top_songs'] = {
              'playlist': browseId,
              'items': _parseExploreSongRows(contents),
            };
          } else if (browseId.startsWith('VLOLA')) {
            // Trending is intentionally omitted from both catalog paths.
          }
        }
      }
      YTCacheHelper.writeStampedCache('explore', explore);
      return explore;
    } catch (e) {
      debugPrint('YTM getExplore error: $e');
      return {};
    }
  }

  @override
  Future<Map<String, dynamic>> getCharts({String country = 'ZZ'}) async {
    await init();
    try {
      final response = await _sendRequest('browse', {
        'browseId': 'FEmusic_charts',
        if (country.isNotEmpty)
          'formData': {'selectedValues': [country]},
      });

      final charts = <String, dynamic>{'countries': {}};
      final results = _navList(response, [
        'contents',
        'singleColumnBrowseResultsRenderer',
        'tabs',
        0,
        'tabRenderer',
        'content',
        'sectionListRenderer',
        'contents',
      ]);

      if (results.isNotEmpty) {
        final menu = _navMap(results[0], [
          'musicShelfRenderer',
          'subheaders',
          0,
          'musicSideAlignedItemRenderer',
          'startItems',
          0,
          'musicSortFilterButtonRenderer',
        ]);
        (charts['countries'] as Map)['selected'] = _navTitle(menu);

        (charts['countries'] as Map)['options'] = [
          for (final m in _navList(response, ['frameworkMutations']))
            _navOrNull(m, [
              'payload',
              'musicFormBooleanChoice',
              'opaqueToken',
            ]),
        ].where((e) => e != null).toList();
      }

      // Country determines which categories appear: 'artists' always,
      // 'videos' for non-US (or 'daily'/'weekly' if premium), and 'genres'
      // only for US. The carousel loop below probes each section against
      // both renderers and assigns the matching category.

      // For each non-menu section after results[0], parse it as either an
      // artist (MRLIR) or a playlist/video (MTRIR). Try both renderers —
      // whichever yields results wins. Avoids hard-coding the section order
      // (which differs for premium vs non-premium accounts).
      final categoryPriority = <String>['artists', 'videos', 'daily', 'weekly', 'genres'];
      final foundKeys = <String>{};
      for (var i = 1; i < results.length; i++) {
        final carouselContents = _navList(
          results[i],
          ['musicCarouselShelfRenderer', 'contents'],
        );
        if (carouselContents.isEmpty) continue;

        String? matchedKey;
        List<Map<String, dynamic>> matchedItems = const [];
        for (final key in categoryPriority) {
          if (foundKeys.contains(key)) continue;
          if (key == 'genres' && country != 'US') continue;
          final renderer = key == 'artists' ? 'MRLIR' : 'MTRIR';
          final items = <Map<String, dynamic>>[];
          for (final raw in carouselContents) {
            final node = _safeMap(raw[renderer]);
            if (node == null) continue;
            final item = _parseChartItem(node, renderer);
            if (item != null) items.add(item);
          }
          if (items.isNotEmpty) {
            matchedKey = key;
            matchedItems = items;
            break;
          }
        }

        if (matchedKey != null) {
          charts[matchedKey] = matchedItems;
          foundKeys.add(matchedKey);
        }
      }

      // Premium accounts surface both daily and weekly, but we may have
      // already stored 'videos'. Drop the 'videos' key in that case.
      if (charts.containsKey('daily') || charts.containsKey('weekly')) {
        charts.remove('videos');
      }

      YTCacheHelper.writeStampedCache('charts_$country', charts);
      return charts;
    } catch (e) {
      debugPrint('YTM getCharts error: $e');
      return {};
    }
  }

  /// Permissive parser: accepts any Map and converts to `Map<String, dynamic>`
  /// when possible. Returns null if [node] is null or not a Map-like value.
  Map<String, dynamic>? _safeMap(dynamic node) {
    if (node is Map<String, dynamic>) return node;
    if (node is Map) {
      try {
        return Map<String, dynamic>.from(node);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  Map<String, dynamic>? _parseChartItem(Map<String, dynamic> node, String renderer) {
    try {
      if (renderer == 'MRLIR') {
        // Artist: title + browseId (UC...) + subscribers + thumbnails + rank + trend.
        final flexColumns = node['flexColumns'];
        final titleText = _flexColumnText(flexColumns, 0);
        final subsText = _flexColumnText(flexColumns, 1);
        final subscribers = subsText?.split(' ').first;
        final browseId = _navBrowseId(node);
        final thumbnails = node['thumbnails'] ?? node['thumbnail'];
        final ranking = _extractRanking(node);
        return <String, dynamic>{
          'title': titleText,
          'browseId': browseId,
          'subscribers': subscribers,
          'thumbnails': thumbnails,
          if (ranking != null) 'rank': ranking['rank'],
          if (ranking != null) 'trend': ranking['trend'],
        };
      } else {
        // Playlist/video: title + playlistId (PL...) + thumbnails.
        final titleText = _navTitle(node);
        final playlistId = _navString(node, [
          'navigationEndpoint',
          'browseEndpoint',
          'browseId',
        ]);
        final cleanedPlaylistId = playlistId == null
            ? null
            : (playlistId.startsWith('VL')
                ? playlistId.substring(2)
                : playlistId);
        final thumbnails = node['thumbnails'] ?? node['thumbnail'];
        return <String, dynamic>{
          'title': titleText,
          'playlistId': cleanedPlaylistId,
          'thumbnails': thumbnails,
        };
      }
    } catch (_) {
      return null;
    }
  }

  String? _flexColumnText(dynamic flexColumns, int index) {
    if (flexColumns is! List) return null;
    if (index < 0 || index >= flexColumns.length) return null;
    final col = flexColumns[index];
    if (col is! Map) return null;
    final runs = col['musicResponsiveListItemFlexColumnRenderer']?['text']?['runs'];
    if (runs is List && runs.isNotEmpty) {
      final first = runs.first;
      if (first is Map && first['text'] is String) return first['text'] as String;
    }
    return null;
  }

  Map<String, dynamic>? _extractRanking(Map<String, dynamic> node) {
    final col = node['customIndexColumn']?['musicCustomIndexColumnRenderer'];
    if (col is! Map) return null;
    final runs = col['text']?['runs'];
    final rank = runs is List && runs.isNotEmpty && runs.first is Map
        ? runs.first['text']?.toString()
        : null;
    final trend = col['icon']?['iconType']?.toString();
    return {'rank': rank, 'trend': trend};
  }

  String? _navTitle(dynamic node) {
    if (node is! Map) return null;
    final title = node['title'];
    if (title is Map) {
      final runs = title['runs'];
      if (runs is List && runs.isNotEmpty && runs.first is Map) {
        return runs.first['text']?.toString();
      }
      final simple = title['simpleText'];
      if (simple is String) return simple;
    }
    if (title is String) return title;
    return null;
  }

  String? _navBrowseId(dynamic node) {
    return _navString(node, ['navigationEndpoint', 'browseEndpoint', 'browseId']);
  }

  String? _navString(dynamic node, List<String> path) {
    dynamic current = node;
    for (final key in path) {
      if (current is! Map) return null;
      current = current[key];
    }
    return current is String ? current : null;
  }

  dynamic _navOrNull(dynamic node, List<String> path) {
    dynamic current = node;
    for (final key in path) {
      if (current is! Map) return null;
      current = current[key];
    }
    return current;
  }

  List _navList(dynamic node, List<Object> path) {
    dynamic current = node;
    for (final key in path) {
      if (current is Map) {
        current = current[key];
      } else if (current is List && key is int) {
        if (key < 0 || key >= current.length) return const [];
        current = current[key];
      } else {
        return const [];
      }
    }
    return current is List ? current : const [];
  }

  Map? _navMap(dynamic node, List<Object> path) {
    dynamic current = node;
    for (final key in path) {
      if (current is Map) {
        current = current[key];
      } else if (current is List && key is int) {
        if (key < 0 || key >= current.length) return null;
        current = current[key];
      } else {
        return null;
      }
    }
    return current is Map ? current : null;
  }

  @override
  Future<Map<String, dynamic>?> getCachedCharts({String country = 'ZZ'}) async {
    final cached = await YTCacheHelper.readStampedCache('charts_$country', maxAge: const Duration(minutes: 30));
    if (cached == null) return null;
    if (cached.data is Map) return Map<String, dynamic>.from(cached.data);
    return null;
  }

  /// Get full album detail: metadata + tracks as Song list.
  /// Returns a map with keys: title, artists, thumbnailUrl, year, tracks (`List<Song>`), trackCount.
  @override
  Future<Map<String, dynamic>> getAlbumDetail(String browseId) async {
    await init();
    if (settingsSignal.useRustYtCatalog.value) {
      try {
        return _adaptAlbumDetail(await ytCatalogRust.getAlbum(browseId));
      } catch (e) {
        debugPrint('YTM getAlbumDetail (Rust) error: $e');
        return {};
      }
    }
    if (_ytm == null) return {};
    try {
      final album = await _ytm!.getAlbum(browseId);
      final tracks = (album['tracks'] as List? ?? []);
      
      // Get album thumbnail
      String thumbnailUrl = '';
      final thumbs = album['thumbnails'];
      if (thumbs is List && thumbs.isNotEmpty) {
        thumbnailUrl = transformThumbnail(thumbs.last['url']?.toString() ?? '');
      }

      // Map tracks to Song and cache thumbnails
      final songs = tracks.map((t) {
        final track = t is Map ? Map<String, dynamic>.from(t) : <String, dynamic>{};
        // Add album thumbnails to tracks that lack their own
        if ((track['thumbnails'] == null || (track['thumbnails'] is List && (track['thumbnails'] as List).isEmpty)) && thumbs is List) {
          track['thumbnails'] = thumbs;
        }
        return mapToSong(track)!;
      }).toList();

      // Extract artist names
      final artists = album['artists'];
      String artistName = '';
      if (artists is List && artists.isNotEmpty) {
        artistName = artists.map((a) => a is Map ? (a['name'] ?? '') : '').join(', ');
      }

      return {
        'title': album['title'] ?? 'Unknown Album',
        'artistName': artistName,
        'thumbnailUrl': thumbnailUrl,
        'year': album['year']?.toString() ?? '',
        'tracks': songs,
        'trackCount': album['trackCount'] ?? songs.length,
        'description': album['description'] ?? '',
      };
    } catch (e) {
      debugPrint('YTM getAlbumDetail error: $e');
      return {};
    }
  }

  /// Get full artist detail: metadata + top songs + albums.
  @override
  Future<Map<String, dynamic>> getArtistDetail(String channelId) async {
    await init();
    if (settingsSignal.useRustYtCatalog.value) {
      try {
        return _adaptArtistDetail(await ytCatalogRust.getArtist(channelId));
      } catch (e) {
        debugPrint('YTM getArtistDetail (Rust) error: $e');
        return {};
      }
    }
    if (_ytm == null) return {};
    try {
      final artist = await _ytm!.getArtist(channelId);

      // Get artist thumbnail
      String thumbnailUrl = '';
      final thumbs = artist['thumbnails'];
      if (thumbs is List && thumbs.isNotEmpty) {
        thumbnailUrl = transformThumbnail(thumbs.last['url']?.toString() ?? '');
      }

      // Map top songs
      final songsSection = artist['songs'];
      List<Song> topSongs = [];
      if (songsSection is Map && songsSection['results'] is List) {
        topSongs = (songsSection['results'] as List).map((t) {
          final track = t is Map ? Map<String, dynamic>.from(t) : <String, dynamic>{};
          return mapToSong(track)!;
        }).toList();
      }

      List<Map<String, dynamic>> rawList(dynamic section) {
        if (section is List) {
          return section
              .map((a) => a is Map ? Map<String, dynamic>.from(a) : <String, dynamic>{})
              .toList();
        }
        if (section is Map && section['results'] is List) {
          return (section['results'] as List)
              .map((a) => a is Map ? Map<String, dynamic>.from(a) : <String, dynamic>{})
              .toList();
        }
        return [];
      }

      final albums = rawList(artist['albums']);
      final singles = rawList(artist['singles']);

      return {
        'name': artist['name'] ?? 'Unknown Artist',
        'thumbnailUrl': thumbnailUrl,
        'description': artist['description'] ?? '',
        'subscribers': artist['subscribers'] ?? '',
        'topSongs': topSongs,
        'albums': albums,
        'singles': singles,
        'channelId': artist['channelId'] ?? channelId,
      };
    } catch (e) {
      debugPrint('YTM getArtistDetail error: $e');
      return {};
    }
  }

  /// Get full playlist detail: metadata + tracks as Song list.
  @override
  Future<Map<String, dynamic>> getPlaylistDetail(String playlistId) async {
    await init();
    if (settingsSignal.useRustYtCatalog.value) {
      try {
        return _adaptPlaylistDetail(await ytCatalogRust.getPlaylist(playlistId));
      } catch (e) {
        debugPrint('YTM getPlaylistDetail (Rust) error: $e');
        return {};
      }
    }
    if (_ytm == null) return {};
    try {
      final playlist = await _ytm!.getPlaylist(playlistId);

      String thumbnailUrl = '';
      final thumbs = playlist['thumbnails'];
      if (thumbs is List && thumbs.isNotEmpty) {
        thumbnailUrl = transformThumbnail(thumbs.last['url']?.toString() ?? '');
      }

      final tracks = (playlist['tracks'] as List? ?? []);
      final songs = tracks.map((t) {
        final track = t is Map ? Map<String, dynamic>.from(t) : <String, dynamic>{};
        return mapToSong(track)!;
      }).toList();

      return {
        'title': playlist['title'] ?? 'Unknown Playlist',
        'thumbnailUrl': thumbnailUrl,
        'description': playlist['description'] ?? '',
        'tracks': songs,
        'trackCount': playlist['trackCount'] ?? songs.length,
        'author': playlist['author'] is Map ? (playlist['author'] as Map)['name'] ?? '' : '',
      };
    } catch (e) {
      debugPrint('YTM getPlaylistDetail error: $e');
      return {};
    }
  }

  /// Get a radio/auto-play playlist of songs similar to the given video.
  /// Uses YouTube Music's native radio endpoint (getWatchPlaylist with radio=true).
  /// The first track is skipped since it is the seed/current song.
  @override
  Future<List<Song>> getRadioSongs(String videoId, {int limit = 51}) async {
    await init();
    final cached = _radioCache.get(videoId);
    if (cached != null) {
      return cached;
    }

    List<Song>? result;
    if (settingsSignal.useRustYtCatalog.value) {
      try {
        final watch = await ytCatalogRust.getRadio(videoId, limit: limit);
        final tracks = watch['tracks'] as List? ?? [];
        result = tracks
            .map(mapToSong)
            .whereType<Song>()
            .where((s) => s.path.streamingId != videoId)
            .toList();
      } catch (e) {
        debugPrint('YTM getRadioSongs (Rust) error: $e');
      }
    }
    // The Rust catalog can return an empty list for a seed it cannot serve
    // (e.g. a plain YouTube video); fall through to the 3-retry Dart path.
    if (result == null || result.isEmpty) {
      for (int attempt = 0; attempt < 3; attempt++) {
        if (attempt > 0) {
          await Future.delayed(Duration(milliseconds: 200 * (1 << attempt)));
        }
        try {
          // Bypass ytmusicapi_dart's parseWatchPlaylist (force-unwraps null
          // primaryRenderer / counterpart / tabs and throws TypeError on
          // malformed watch items). We send the same 'next' request ourselves
          // and parse the raw panel contents locally.
          final rawContents = await _fetchRadioPanelContents(videoId);
          if (rawContents.isNotEmpty) {
            final parsed = _parseWatchPlaylistSafe(rawContents);
            if (parsed.isNotEmpty) {
              result = parsed
                  .where((t) => t['videoId'] != videoId)
                  .map(mapToSong)
                  .whereType<Song>()
                  .toList();
              break;
            }
          }
        } on TypeError {
          // Deterministic cast failure — retrying yields the same error.
          debugPrint(
            'YTM getRadioSongs: parse error in response, returning empty',
          );
          break;
        } catch (e) {
          debugPrint('YTM getRadioSongs error (attempt ${attempt + 1}): $e');
        }
      }
    }

    if (result == null || result.isEmpty) {
      return [];
    }

    _cacheRadioSongs(videoId, result);
    return result;
  }

  /// Sends the same 'next' request as `getWatchPlaylist(radio: true)` and
  /// returns the raw `playlistPanelRenderer.contents` list. We avoid the
  /// upstream `parseWatchPlaylist` because it throws on malformed items.
  /// Continuations are intentionally skipped — the first page is enough
  /// to seed a radio queue.
  Future<List<dynamic>> _fetchRadioPanelContents(String videoId) async {
    final body = <String, dynamic>{
      'enablePersistentPlaylistPanel': true,
      'isAudioOnly': true,
      'tunerSettingValue': 'AUTOMIX_SETTING_NORMAL',
      'videoId': videoId,
      'playlistId': 'RDAMVM$videoId',
      'params': 'wAEB',
    };
    final response = await _sendRequest('next', body);

    final watchNextRenderer = nav(response, [
      'contents',
      'singleColumnMusicWatchNextResultsRenderer',
      'tabbedRenderer',
      'watchNextTabbedResultsRenderer',
    ]);

    final panel = nav(
      watchNextRenderer,
      [...TAB_CONTENT, 'musicQueueRenderer', 'content', 'playlistPanelRenderer'],
      nullIfAbsent: true,
    );

    if (panel is! Map) return const [];
    final contents = panel['contents'];
    return contents is List ? contents : const [];
  }

  /// Null-safe replacement for `ytmusicapi_dart`'s `parseWatchPlaylist`.
  /// Each item is parsed in its own try/catch so one malformed entry can't
  /// poison the whole batch. Returns maps shaped for `mapToSong`:
  /// `videoId`, `title`, `artists`, `album`, `thumbnail`, `length`.
  ///
  /// TODO: Delete this once `ytmusicapi_dart` is fixed upstream and we
  /// bump the dependency.
  List<Map<String, dynamic>> _parseWatchPlaylistSafe(List<dynamic> rawContents) {
    const String ppvwr = 'playlistPanelVideoWrapperRenderer';
    const String ppvr = 'playlistPanelVideoRenderer';
    final tracks = <Map<String, dynamic>>[];

    for (final raw in rawContents) {
      if (raw is! Map) continue;
      Map result = raw;

      try {
        Map<String, dynamic>? data;

        if (result.containsKey(ppvwr)) {
          final wrapper = result[ppvwr];
          if (wrapper is! Map) continue;
          final primary = wrapper['primaryRenderer'];
          if (primary is! Map) continue;
          result = primary;
        }

        final ppvrData = result[ppvr];
        if (ppvrData is! Map) continue;
        data = Map<String, dynamic>.from(ppvrData);

        if (data.containsKey('unplayableText')) continue;

        final track = <String, dynamic>{
          'videoId': data['videoId'],
          'title': nav(data, TITLE_TEXT),
          'length': nav(
            data,
            ['lengthText', 'runs', 0, 'text'],
            nullIfAbsent: true,
          ),
          'thumbnail': nav(data, THUMBNAIL, nullIfAbsent: true),
          'thumbnails': nav(data, THUMBNAIL, nullIfAbsent: true),
        };

        final longByline = data['longBylineText'];
        if (longByline is Map) {
          final runs = longByline['runs'];
          if (runs is List) {
            try {
              track.addAll(parseSongRuns(runs));
            } catch (_) {
              // Skip artist extraction on parse failure; track is still valid.
            }
          }
        }

        tracks.add(track);
      } catch (_) {
        continue;
      }
    }

    return tracks;
  }

  void _cacheRadioSongs(String videoId, List<Song> songs) {
    _radioCache.put(videoId, songs);
    // ponytail: single trailing write; radio_cache.json is best-effort,
    // the in-memory LRU is the authority for the session.
    _persistDebounce?.cancel();
    _persistDebounce = Timer(const Duration(milliseconds: 500), () {
      unawaited(_persistRadioCache());
    });
  }

  Future<void> _persistRadioCache() async {
    final cacheDir = _cacheDir;
    if (cacheDir == null) return;
    try {
      final file = File('$cacheDir/radio_cache.json');
      final data = <String, List<Map<String, dynamic>>>{};
      for (final entry in _radioCache.entries) {
        data[entry.key] = entry.value.map(_songToJson).toList();
      }
      await file.writeAsString(jsonEncode(data));
    } catch (_) {}
  }

  Future<void> _loadRadioCache() async {
    if (_cacheDir == null) return;
    try {
      final file = File('$_cacheDir/radio_cache.json');
      if (!await file.exists()) return;
      final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      data.forEach((key, value) {
        final songs = (value as List)
            .map((e) => _songFromJson(e as Map<String, dynamic>))
            .toList();
        // Drop seeds whose radio batch was cached with missing artwork — they
        // were produced by the old thumbnail parser and must be re-fetched.
        if (songs.any((s) => s.thumbnailUrl == null || s.thumbnailUrl!.isEmpty)) {
          return;
        }
        _radioCache.put(key, songs);
      });
    } catch (_) {}
  }

  @override
  Future<String?> getAccountName() async {
    await init();
    if (settingsSignal.useRustYtCatalog.value) {
      try {
        return await ytCatalogRust.getAccountName();
      } catch (e) {
        debugPrint('Failed to get YT account name (Rust): $e');
        return null;
      }
    }
    try {
      final data = await _sendRequest('account/account_menu', {});
      // Walk the response looking for a "simpleText" account name.
      String? found;
      _walkForSimpleText(data, 'accountName', (v) {
        if (found == null && v is String && v.isNotEmpty) found = v;
      });
      return found;
    } catch (e) {
      debugPrint('Failed to get YT account name: $e');
    }
    return null;
  }

  void _walkForSimpleText(
      dynamic node, String key, void Function(dynamic) onMatch) {
    if (node is Map) {
      if (node.containsKey(key)) {
        final val = node[key];
        if (val is Map && val.containsKey('simpleText')) {
          onMatch(val['simpleText']);
        } else if (val is String) {
          onMatch(val);
        }
      }
      for (final v in node.values) {
        _walkForSimpleText(v, key, onMatch);
      }
    } else if (node is List) {
      for (final v in node) {
        _walkForSimpleText(v, key, onMatch);
      }
    }
  }

  Song _songFromJson(Map<String, dynamic> json) {
    return Song(
      path: json['path'] as String? ?? '',
      title: json['title'] as String? ?? 'Unknown',
      artist: json['artist'] as String? ?? 'Unknown',
      album: json['album'] as String?,
      hasAlbumArt: json['hasAlbumArt'] as bool? ?? true,
      lyrics: null,
      duration: json['durationMs'] != null
          ? Duration(milliseconds: json['durationMs'] as int)
          : null,
      bitrate: json['bitrate'] as int?,
      size: json['size'] as int?,
      modifiedAt: null,
      gainDb: 0.0,
      trackPeak: 1.0,
      albumGainDb: 0.0,
      albumPeak: 1.0,
      thumbnailUrl: json['thumbnailUrl'] as String?,
    );
  }

  Map<String, dynamic> _songToJson(Song song) {
    return {
      'path': song.path,
      'title': song.title,
      'artist': song.artist,
      'album': song.album,
      'durationMs': song.duration?.inMilliseconds,
      'thumbnailUrl': song.thumbnailUrl,
      'hasAlbumArt': song.hasAlbumArt,
    };
  }
Map<String, dynamic> _adaptAlbumDetail(Map<String, dynamic> album) {
  final thumbs = album['thumbnails'] is List ? album['thumbnails'] as List : [];
  final thumbnailUrl = thumbs.isNotEmpty
      ? transformThumbnail(thumbs.last['url']?.toString() ?? '')
      : '';
  final tracks = (album['tracks'] as List? ?? []).map((t) {
    final track = t is Map ? Map<String, dynamic>.from(t) : <String, dynamic>{};
    if ((track['thumbnails'] == null || (track['thumbnails'] is List && (track['thumbnails'] as List).isEmpty)) && thumbs.isNotEmpty) {
      track['thumbnails'] = thumbs;
    }
    return mapToSong(track);
  }).whereType<Song>().toList();
  final artists = album['artists'] is List ? album['artists'] as List : [];
  return {
    'title': album['title'] ?? 'Unknown Album',
    'artistName': artists.map((a) => a is Map ? (a['name'] ?? '') : '').join(', '),
    'thumbnailUrl': thumbnailUrl,
    'year': album['year']?.toString() ?? '',
    'tracks': tracks,
    'trackCount': album['trackCount'] ?? tracks.length,
    'description': album['description'] ?? '',
  };
}

Map<String, dynamic> _adaptArtistDetail(Map<String, dynamic> artist) {
  final thumbs = artist['thumbnails'] is List ? artist['thumbnails'] as List : [];
  final thumbnailUrl = thumbs.isNotEmpty
      ? transformThumbnail(thumbs.last['url']?.toString() ?? '')
      : '';
  List<Song> topSongs = [];
  final songsSection = artist['songs'];
  if (songsSection is Map && songsSection['results'] is List) {
    topSongs = (songsSection['results'] as List).map(mapToSong).whereType<Song>().toList();
  }
  List<Map<String, dynamic>> toRawList(dynamic section) {
    final list = section is Map ? section['results'] : section;
    if (list is List) {
      return list
          .map((e) => e is Map ? Map<String, dynamic>.from(e) : <String, dynamic>{})
          .toList();
    }
    return [];
  }
  return {
    'name': artist['name'] ?? 'Unknown Artist',
    'title': artist['name'] ?? 'Unknown Artist',
    'thumbnailUrl': thumbnailUrl,
    'subscribers': artist['subscribers'] ?? '',
    'channelId': artist['channelId'] ?? '',
    'topSongs': topSongs,
    'songs': {'results': topSongs},
    'albums': toRawList(artist['albums']),
    'singles': toRawList(artist['singles']),
    'videos': toRawList(artist['videos']),
    'playlists': toRawList(artist['playlists']),
    'related': toRawList(artist['related']),
    'description': artist['description'] ?? '',
  };
}

Map<String, dynamic> _adaptPlaylistDetail(Map<String, dynamic> playlist) {
  final thumbs = playlist['thumbnails'] is List ? playlist['thumbnails'] as List : [];
  final thumbnailUrl = thumbs.isNotEmpty
      ? transformThumbnail(thumbs.last['url']?.toString() ?? '')
      : '';
  final songs = (playlist['tracks'] as List? ?? []).map(mapToSong).whereType<Song>().toList();
  final author = playlist['author'];
  return {
    'title': playlist['title'] ?? 'Unknown Playlist',
    'thumbnailUrl': thumbnailUrl,
    'description': playlist['description'] ?? '',
    'tracks': songs,
    'trackCount': playlist['trackCount'] ?? songs.length,
    'author': author is Map ? (author['name'] ?? '') : '',
  };
}

}

final youtubeDatasource = YoutubeDatasource();




final ytCatalogRust = YtCatalogRust();
