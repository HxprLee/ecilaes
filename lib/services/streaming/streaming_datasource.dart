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

import '../../models/song.dart';
import 'search_filter_type.dart';

/// Abstract interface for a streaming music provider's metadata layer.
///
/// Implementations wrap each provider's API (YouTube Music today) and
/// expose a unified surface for search, browse, and detail lookups.
abstract class StreamingDatasource {
  /// The source this datasource serves.
  SongSource get source;

  /// Human-readable display name shown in the UI (e.g., 'YouTube Music').
  String get displayName;

  /// FontAwesome icon name used in the nav bar and provider cards
  /// (e.g., 'youtube').
  String get iconName;

  // -------------------------------------------------------------------------
  // Search
  // -------------------------------------------------------------------------

  /// Returns autocomplete suggestions for [query].
  Future<List<String>> getSearchSuggestions(String query);

  /// Returns raw YTM API maps for [query].
  /// Not all providers return the same shape — callers should use [searchSongs]
  /// for a normalized [Song] list.
  Future<List<Map<String, dynamic>>> search(
    String query, {
    SearchFilterType? filter,
    int limit = 20,
  });

  /// Returns a normalized list of [Song] matching [query].
  Future<List<Song>> searchSongs(String query, {int limit = 20});

  /// Returns a fully-populated [Song] for [id] (videoId, trackId, etc.).
  /// Falls back to [Song.fromPath] on error.
  Future<Song> getSongById(String id);

  /// Normalizes a raw API item (e.g. from [getHomeSections]) into a [Song].
  /// Not all providers expose every field; nulls are acceptable.
  Song? mapToSong(Map<String, dynamic> raw);

  // -------------------------------------------------------------------------
  // Home / Explore
  // -------------------------------------------------------------------------

  /// Returns sections from the provider's home feed.
  Future<List<Map<String, dynamic>>> getHomeSections();

  /// Returns cached home sections. Returns null if no cache or cache is stale.
  Future<List<Map<String, dynamic>>?> getCachedHomeSections();

  /// Returns the explore / new-release section.
  Future<Map<String, dynamic>> getExplore();

  /// Returns cached explore data. Returns null if no cache or cache is stale.
  Future<Map<String, dynamic>?> getCachedExplore();

  /// Returns mood/genre categories.
  Future<Map<String, dynamic>> getMoodCategories();

  /// Returns cached mood categories. Returns null if stale.
  Future<Map<String, dynamic>?> getCachedMoodCategories();

  /// Returns mood playlists for [params].
  Future<List<Map<String, dynamic>>> getMoodPlaylists(String params);

  /// Returns cached mood playlists. Returns null if stale.
  Future<List<Map<String, dynamic>>?> getCachedMoodPlaylists(String params);

  /// Returns charts data for [country].
  Future<Map<String, dynamic>> getCharts({String country = 'ZZ'});

  /// Returns cached charts. Returns null if stale.
  Future<Map<String, dynamic>?> getCachedCharts({String country = 'ZZ'});

  // -------------------------------------------------------------------------
  // Personal library (gated on auth)
  // -------------------------------------------------------------------------

  /// Returns the user's liked/saved playlists.
  Future<List<Map<String, dynamic>>> getLibraryPlaylists();

  /// Returns cached library playlists. Returns null if stale.
  Future<List<Map<String, dynamic>>?> getCachedLibraryPlaylists();

  /// Returns the user's liked/saved albums.
  Future<List<Map<String, dynamic>>> getLibraryAlbums();

  /// Returns cached library albums. Returns null if stale.
  Future<List<Map<String, dynamic>>?> getCachedLibraryAlbums();

  /// Returns the user's followed artists.
  Future<List<Map<String, dynamic>>> getLibraryArtists();

  /// Returns cached library artists. Returns null if stale.
  Future<List<Map<String, dynamic>>?> getCachedLibraryArtists();

  // -------------------------------------------------------------------------
  // Detail screens
  // -------------------------------------------------------------------------

  /// Returns album detail: { title, artistName, year, thumbnailUrl, tracks, ... }.
  Future<Map<String, dynamic>> getAlbumDetail(String browseId);

  /// Returns artist detail: { name, thumbnailUrl, description, subscribers,
  /// topSongs, albums, singles, channelId }.
  Future<Map<String, dynamic>> getArtistDetail(String channelId);

  /// Returns playlist detail: { title, thumbnailUrl, description, tracks, ... }.
  Future<Map<String, dynamic>> getPlaylistDetail(String playlistId);

  /// Returns radio/similar songs for [videoId].
  Future<List<Song>> getRadioSongs(String videoId, {int limit = 51});

  // -------------------------------------------------------------------------
  // Artwork
  // -------------------------------------------------------------------------

  /// Returns the thumbnail URL for a raw [id].
  Future<String> getArtworkUrl(String id);

  /// Returns the thumbnail URL for a [Song].
  /// Prefers [song.thumbnailUrl] if set; falls back to [getArtworkUrl].
  Future<String> getSongArtworkUrl(Song song);

  /// Transforms a raw thumbnail URL from an API response into a suitable size.
  /// YTM uses variable-resolution tokens that need expansion; other providers
  /// may pass through unchanged.
  String transformThumbnail(String rawUrl, {bool isYtVideo = false});

  /// Returns the canonical shareable web URL for [song].
  /// Returns an empty string if this source has no shareable URL.
  String getSongShareUrl(Song song) {
    if (song.isStreaming && song.streamingId != null) {
      return '${_shareUrlBase()}${song.streamingId}';
    }
    return '';
  }

  /// Override in subclasses that have a known share URL base.
  String _shareUrlBase() => '';

  // -------------------------------------------------------------------------
  // Auth
  // -------------------------------------------------------------------------

  /// Whether the user is authenticated with this provider.
  bool get isAuthenticated;

  /// Initializes the datasource (e.g., sets up auth tokens, establishes session).
  /// Idempotent — safe to call multiple times.
  Future<void> init({bool force = false});

  /// Returns the display name of the signed-in account, or null.
  Future<String?> getAccountName();
}
