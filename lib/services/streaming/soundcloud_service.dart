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

import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:ytmusicapi_dart/enums.dart';
import '../../models/song.dart';
import '../../models/song_extensions.dart';
import 'streaming_datasource.dart';
import 'streaming_stream_service.dart';

/// [StreamingStreamService] impl for SoundCloud.
///
/// Downloads audio via yt-dlp (the most reliable SC downloader on desktop).
class SoundcloudStreamService implements StreamingStreamService {
  @override
  SongSource get source => SongSource.soundcloud;

  @override
  String? lastStreamMimeType;
  @override
  int? lastStreamBitrateKbps;

  /// SoundCloud has no native resolver in the engine, so there is no
  /// progressive path: the track is downloaded whole instead.
  @override
  Future<ProgressiveStream?> openStream(
    String id, {
    required bool preferHighQuality,
    String cachePath = '',
  }) async =>
      null;

  /// Downloads the audio for [trackId] to [outputPath].
  ///
  /// Uses yt-dlp against the SoundCloud track page:
  /// `https://soundcloud.com/<user>/<track>`.
  /// Returns the downloaded [File] on success, or null on failure.
  @override
  Future<File?> downloadAudioToFile(String trackId, String outputPath) async {
    // yt-dlp can download SC tracks directly by URL.
    // For programmatic use, we construct a URL from the track ID via the SC API.
    try {
      // First resolve the track ID to a URL.
      final trackUrl = await _resolveTrackUrl(trackId);
      if (trackUrl == null) {
        debugPrint('SoundcloudStream: could not resolve track $trackId');
        return null;
      }

      final result = await Process.run(
        'yt-dlp',
        [
          '--no-playlist',
          '--no-mtime',
          '--no-part',
          '-f', 'bestaudio/best',
          '-o', '$outputPath.%(ext)s',
          '--',
          trackUrl,
        ],
      );
      if (result.exitCode != 0) {
        debugPrint('yt-dlp SC: exit ${result.exitCode} for $trackId: ${result.stderr}');
        return null;
      }

      // Find the output file.
      final dir = Directory(File(outputPath).parent.path);
      final matches = dir.listSync().where((f) {
        return f is File && f.path.startsWith('$outputPath.');
      });
      if (matches.isEmpty) {
        debugPrint('yt-dlp SC: exit 0 but no output file');
        return null;
      }
      final file = matches.first as File;
      lastStreamMimeType = file.path.endsWith('.mp3') ? 'audio/mpeg' : 'audio/mp4';
      return file;
    } catch (e) {
      debugPrint('yt-dlp SC: failed for $trackId: $e');
      return null;
    }
  }

  /// Resolves a SC track ID to its canonical URL via the public API.
  Future<String?> _resolveTrackUrl(String trackId) async {
    try {
      final uri = Uri.parse(
        'https://api.soundcloud.com/tracks/$trackId'
        '?client_id=$_publicClientId&representation=full',
      );
      final resp = await http.get(uri).timeout(const Duration(seconds: 10));
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        return data['permalink_url'] as String?;
      }
    } catch (e) {
      debugPrint('SC API track lookup failed: $e');
    }
    return null;
  }

  static const _publicClientId = 'LVaVZXWgzqYjy7TYd1XMbWqpSVyZlZHo';
}

/// [StreamingDatasource] impl for SoundCloud.
///
/// Uses the SoundCloud public REST API (https://api.soundcloud.com).
/// OAuth-based authentication is optional but enables the user's library.
/// Without auth, search is available but rate-limited.
class SoundcloudDatasource implements StreamingDatasource {
  static const _clientId = 'LVaVZXWgzqYjy7TYd1XMbWqpSVyZlZHo';
  static const _baseUrl = 'https://api.soundcloud.com';

  String? _accessToken;
  bool _initialized = false;

  @override
  SongSource get source => SongSource.soundcloud;

  @override
  String get displayName => 'SoundCloud';

  @override
  String get iconName => 'soundcloud';

  @override
  bool get isAuthenticated => _accessToken != null;

  @override
  Future<void> init({bool force = false}) async {
    if (_initialized && !force) return;
    _initialized = true;
    // Auth is loaded lazily from settings when first needed.
    // Users configure SC credentials in Settings → Providers.
  }

  /// Configure OAuth token (called from settings signal when user enters credentials).
  void setAccessToken(String? token) {
    _accessToken = token;
  }

  http.Client get _client => _httpClient;
  final _httpClient = http.Client();

  Future<Map<String, String>> _headers({bool authenticated = false}) async {
    final map = <String, String>{
      'Accept': 'application/json',
    };
    if (authenticated && _accessToken != null) {
      map['Authorization'] = 'OAuth $_accessToken';
    }
    return map;
  }

  Future<dynamic> _get(
    String path, {
    Map<String, String>? params,
    bool authenticated = false,
  }) async {
    final uri = Uri.parse('$_baseUrl$path').replace(
      queryParameters: {
        if (_accessToken != null && authenticated)
          'oauth_token': _accessToken!
        else
          'client_id': _clientId,
        ...?params,
      },
    );
    final resp = await _client
        .get(uri, headers: await _headers(authenticated: authenticated))
        .timeout(const Duration(seconds: 15));
    if (resp.statusCode == 200 || resp.statusCode == 201) {
      return jsonDecode(resp.body);
    }
    throw Exception('SC API $path → ${resp.statusCode}: ${resp.body}');
  }

  // -------------------------------------------------------------------------
  // Search
  // -------------------------------------------------------------------------

  @override
  Future<List<String>> getSearchSuggestions(String query) async {
    if (query.length < 2) return [];
    try {
      final results = await _get('/tracks', params: {
        'q': query,
        'limit': '5',
        'linked_partitioning': '0',
      });
      if (results is Map && results['collection'] is List) {
        return (results['collection'] as List)
            .take(5)
            .map((t) => t['title']?.toString() ?? '')
            .where((s) => s.isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return [];
  }

  @override
  Future<List<Map<String, dynamic>>> search(
    String query, {
    SearchFilterType? filter,
    int limit = 20,
  }) async {
    // SC doesn't have fine-grained filters; return tracks only.
    // Requires a valid OAuth token — the public client_id no longer works.
    if (!isAuthenticated) return [];
    final data = await _get('/tracks', params: {
      'q': query,
      'limit': limit.toString(),
      'linked_partitioning': '0',
      'representation': 'full',
    }, authenticated: true);
    if (data is Map && data['collection'] is List) {
      return (data['collection'] as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    }
    return [];
  }

  @override
  Future<List<Song>> searchSongs(String query, {int limit = 20}) async {
    final results = await search(query, limit: limit);
    return results.map(_mapToSong).toList();
  }

  @override
  Future<Song> getSongById(String id) async {
    try {
      final data = await _get('/tracks/$id');
      return _mapToSong(Map<String, dynamic>.from(data as Map));
    } catch (e) {
      debugPrint('SoundcloudDatasource: getSongById $id failed: $e');
      return Song.fromPath('sc:$id');
    }
  }

  // -------------------------------------------------------------------------
  // Home / Browse
  // -------------------------------------------------------------------------

  @override
  Future<List<Map<String, dynamic>>> getHomeSections() async {
    // SC public API doesn't expose a home feed without auth.
    // Return a curated charts-based section as the explore entry.
    try {
      final data = await _get('/tracks', params: {
        'genres': 'all-music',
        'limit': '30',
        'linked_partitioning': '0',
        'created_after': DateTime.now()
            .subtract(const Duration(days: 30))
            .toUtc()
            .toIso8601String()
            .split('.')
            .first,
      });
      if (data is Map && data['collection'] is List) {
        return [
          {
            'title': 'New & Hot',
            'type': 'new_and_hot',
            'items': (data['collection'] as List)
                .take(15)
                .map((e) => Map<String, dynamic>.from(e as Map))
                .toList(),
          },
        ];
      }
    } catch (_) {}
    return [];
  }

  @override
  Future<List<Map<String, dynamic>>?> getCachedHomeSections() async => null;

  @override
  Future<Map<String, dynamic>> getExplore() async {
    try {
      final data = await _get('/tracks', params: {
        'genres': 'all-music',
        'limit': '20',
        'linked_partitioning': '0',
      });
      if (data is Map && data['collection'] is List) {
        return {
          'tracks': (data['collection'] as List)
              .take(20)
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList(),
        };
      }
    } catch (_) {}
    return {};
  }

  @override
  Future<Map<String, dynamic>?> getCachedExplore() async => null;

  @override
  Future<Map<String, dynamic>> getMoodCategories() async {
    // SC has genre tags instead of moods.
    return {
      'genres': [
        {'title': 'Pop', 'params': 'pop'},
        {'title': 'Hip-Hop', 'params': 'hip-hop rap'},
        {'title': 'Electronic', 'params': 'electronic'},
        {'title': 'Rock', 'params': 'rock'},
        {'title': 'Jazz', 'params': 'jazz blues'},
        {'title': 'Classical', 'params': 'classical'},
        {'title': 'R&B', 'params': 'r&b soul'},
        {'title': 'Metal', 'params': 'metal'},
      ],
    };
  }

  @override
  Future<Map<String, dynamic>?> getCachedMoodCategories() async => null;

  @override
  Future<List<Map<String, dynamic>>> getMoodPlaylists(String params) async {
    try {
      final data = await _get('/tracks', params: {
        'genres': params,
        'limit': '20',
        'linked_partitioning': '0',
      });
      if (data is Map && data['collection'] is List) {
        return (data['collection'] as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
      }
    } catch (_) {}
    return [];
  }

  @override
  Future<List<Map<String, dynamic>>?> getCachedMoodPlaylists(String params) async => null;

  @override
  Future<Map<String, dynamic>> getCharts({String country = 'ZZ'}) async {
    try {
      final data = await _get('/tracks', params: {
        'limit': '30',
        'linked_partitioning': '0',
        'representation': 'full',
      });
      if (data is Map && data['collection'] is List) {
        return {
          'tracks': (data['collection'] as List)
              .take(30)
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList(),
        };
      }
    } catch (_) {}
    return {};
  }

  @override
  Future<Map<String, dynamic>?> getCachedCharts({String country = 'ZZ'}) async => null;

  // -------------------------------------------------------------------------
  // Library (auth required)
  // -------------------------------------------------------------------------

  @override
  Future<List<Map<String, dynamic>>> getLibraryPlaylists() async {
    if (!isAuthenticated) return [];
    try {
      final data = await _get('/me/playlists', authenticated: true);
      if (data is List) {
        return data.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
    } catch (_) {}
    return [];
  }

  @override
  Future<List<Map<String, dynamic>>?> getCachedLibraryPlaylists() async => null;

  @override
  Future<List<Map<String, dynamic>>> getLibraryAlbums() async {
    // SC doesn't have album entities; return liked tracks grouped by artist.
    if (!isAuthenticated) return [];
    try {
      final data = await _get('/me/likes/tracks', params: {'limit': '50'}, authenticated: true);
      if (data is Map && data['collection'] is List) {
        return (data['collection'] as List)
            .map((e) => Map<String, dynamic>.from(e['track'] as Map? ?? {}))
            .toList();
      }
    } catch (_) {}
    return [];
  }

  @override
  Future<List<Map<String, dynamic>>?> getCachedLibraryAlbums() async => null;

  @override
  Future<List<Map<String, dynamic>>> getLibraryArtists() async {
    if (!isAuthenticated) return [];
    try {
      final data = await _get('/me/followings', params: {'limit': '50'}, authenticated: true);
      if (data is Map && data['collection'] is List) {
        return (data['collection'] as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
      }
    } catch (_) {}
    return [];
  }

  @override
  Future<List<Map<String, dynamic>>?> getCachedLibraryArtists() async => null;

  // -------------------------------------------------------------------------
  // Detail screens
  // -------------------------------------------------------------------------

  @override
  Future<Map<String, dynamic>> getAlbumDetail(String browseId) async {
    // SC doesn't have album browse IDs; treat the ID as a playlist/set ID.
    return getPlaylistDetail(browseId);
  }

  @override
  Future<Map<String, dynamic>> getArtistDetail(String channelId) async {
    try {
      final data = await _get('/users/$channelId');
      return Map<String, dynamic>.from(data as Map);
    } catch (e) {
      debugPrint('SoundcloudDatasource: artist $channelId failed: $e');
      return {};
    }
  }

  @override
  Future<Map<String, dynamic>> getPlaylistDetail(String playlistId) async {
    try {
      final data = await _get('/playlists/$playlistId');
      return Map<String, dynamic>.from(data as Map);
    } catch (e) {
      debugPrint('SoundcloudDatasource: playlist $playlistId failed: $e');
      return {};
    }
  }

  @override
  Future<List<Song>> getRadioSongs(String videoId, {int limit = 25}) async {
    // SoundCloud doesn't have a native radio endpoint.
    // Return related tracks from the same artist as a fallback.
    try {
      final data = await _get('/tracks/$videoId');
      final track = Map<String, dynamic>.from(data as Map);
      final userId = track['user_id'];
      if (userId == null) return [];
      final related = await _get('/tracks', params: {
        'user_id': userId.toString(),
        'limit': limit.toString(),
        'linked_partitioning': '0',
      });
      if (related is Map && related['collection'] is List) {
        return (related['collection'] as List)
            .where((e) => (e as Map)['id']?.toString() != videoId)
            .take(limit)
            .map((e) => _mapToSong(Map<String, dynamic>.from(e as Map)))
            .toList();
      }
    } catch (_) {}
    return [];
  }

  // -------------------------------------------------------------------------
  // Artwork
  // -------------------------------------------------------------------------

  @override
  @override
  String getArtworkUrl(String id) {
    return 'https://api.soundcloud.com/tracks/$id/artwork-500.jpg'
        '?client_id=$_clientId';
  }

  @override
  String transformThumbnail(String rawUrl) => rawUrl;

  @override
  String getSongArtworkUrl(Song song) {
    return song.thumbnailUrl ?? getArtworkUrl(song.streamingId ?? '');
  }

  // -------------------------------------------------------------------------
  // Account
  // -------------------------------------------------------------------------

  @override
  Future<String?> getAccountName() async {
    if (!isAuthenticated) return null;
    try {
      final data = await _get('/me', authenticated: true);
      return data['full_name']?.toString() ?? data['username']?.toString();
    } catch (_) {}
    return null;
  }

  @override
  String getSongShareUrl(Song song) {
    if (song.isSc && song.streamingId != null) {
      return 'https://soundcloud.com/track/${song.streamingId}';
    }
    return '';
  }

  // -------------------------------------------------------------------------
  // Helpers
  // -------------------------------------------------------------------------

  @override
  Song mapToSong(Map<String, dynamic> map) => _mapToSong(map);

  Song _mapToSong(Map<String, dynamic> map) {
    final id = map['id']?.toString() ?? '';
    final title = map['title']?.toString() ?? 'Unknown';
    final artist = map['user']?['username']?.toString() ??
        map['artist']?.toString() ?? 'Unknown Artist';
    final durationMs = map['duration'] as int?;
    final artwork = map['artwork_url']?.toString();

    String? thumbUrl;
    if (artwork != null && artwork.isNotEmpty) {
      // Replace the default size with 500px version.
      thumbUrl = artwork.replaceAll('-t50x50', '-t500x500');
    }

    return Song(
      path: 'sc:$id',
      title: title,
      artist: artist,
      duration: durationMs != null ? Duration(milliseconds: durationMs) : null,
      hasAlbumArt: artwork != null,
      thumbnailUrl: thumbUrl,
    );
  }
}

final soundcloudDatasource = SoundcloudDatasource();
final soundcloudStreamService = SoundcloudStreamService();
