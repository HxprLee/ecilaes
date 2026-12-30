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
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signals/signals_flutter.dart';
import '../models/song.dart';
import '../models/playlist.dart';
import '../models/library_models.dart';
import '../services/youtube_datasource.dart';
import '../services/youtube_service.dart';
import '../services/local_search_service.dart';
import '../services/streaming/provider_registry.dart';
import 'audio_signal.dart';
import 'settings_signal.dart';

enum LocalSearchFilter { songs, playlists, albums, artists, folders }

/// One cached `(query, filter)` search page set.
class _YtSearchEntry {
  List<Map<String, dynamic>> rawResults;
  List<Song> songResults;
  String? continuation;
  bool hasMore;

  _YtSearchEntry({
    required this.rawResults,
    required this.songResults,
    this.continuation,
    required this.hasMore,
  });

  int get loadedCount => rawResults.length;
}

class SearchSignal {
  static final SearchSignal _instance = SearchSignal._internal();
  factory SearchSignal() => _instance;
  SearchSignal._internal() {
    _initEffects();
    _loadRecentSearches();
  }

  final searchQuery = signal<String>('');
  final searchSuggestions = listSignal<String>([]);
  final recentSearches = listSignal<String>([]);

  // YouTube search state
  final youtubeSearchResults = listSignal<Song>([]);
  final ytBrowseResults = listSignal<Song>([]);
  final ytSearchResults = listSignal<Map<String, dynamic>>([]);
  final ytSearchFilter = signal<SearchFilterType?>(SearchFilterType.songs);
  final isSearchingYoutube = signal<bool>(false);
  final hasMoreYtResults = signal<bool>(false);

  // Per-provider search results (SongSource → results).
  // ytBrowseResults above is equivalent to streamingBrowseResults[SongSource.youtubeMusic].
  Map<SongSource, ListSignal<Song>> streamingBrowseResults = {
    for (final src in SongSource.values) src: listSignal<Song>([]),
  };
  Map<SongSource, ListSignal<Song>> streamingSearchResults = {
    for (final src in SongSource.values) src: listSignal<Song>([]),
  };
  Map<SongSource, ListSignal<Map<String, dynamic>>> streamingRawResults = {
    for (final src in SongSource.values) src: listSignal<Map<String, dynamic>>([]),
  };

  // Explore & Moods (per-provider, plain maps updated by loadExploreData)
  Map<SongSource, Map<String, dynamic>> exploreData = {
    for (final src in SongSource.values) src: <String, dynamic>{},
  };
  Map<SongSource, Map<String, dynamic>> moodCategories = {
    for (final src in SongSource.values) src: <String, dynamic>{},
  };
  final isLoadingExplore = signal<bool>(false);

  /// Which provider's explore data is currently shown in the UI.
  final currentExploreProvider = signal<SongSource>(SongSource.youtubeMusic);

  /// Computed explore data for the currently selected provider.
  late final currentExploreData = computed(
    () => exploreData[currentExploreProvider.value] ?? {},
  );

  /// Computed mood categories for the currently selected provider.
  late final currentMoodCategories = computed(
    () => moodCategories[currentExploreProvider.value] ?? {},
  );

  // Local search state
  final localSearchResults = listSignal<Song>([]);
  final localSearchFilter = signal<LocalSearchFilter>(LocalSearchFilter.songs);
  final localSearchPlaylists = listSignal<Playlist>([]);
  final localSearchAlbums = listSignal<Album>([]);
  final localSearchArtists = listSignal<Artist>([]);
  final localSearchFolders = listSignal<String>([]);

  Timer? _searchDebounce;
  Timer? _localSearchDebounce;
  Timer? _suggestionsDebounce;

  final _effectDisposals = <EffectCleanup>[];
  int _searchGeneration = 0;
  int _suggestionsGeneration = 0;

  /// Bounded caches so switching back to a recent filter or suggestion is
  /// instant, without holding unbounded query history in memory.
  final _ytSearchCache = <String, _YtSearchEntry>{};
  final _suggestionsCache = <String, List<String>>{};
  final Map<String, Future<_YtSearchEntry?>> _inFlightSearches = {};
  static const int _maxCachedSearches = 32;
  static const int _maxCachedSuggestions = 50;

  String _searchKey(String query, SearchFilterType? filter) =>
      '${filter?.name ?? 'all'}\u0000${query.toLowerCase()}';

  _YtSearchEntry? _cachedSearch(String key) {
    final entry = _ytSearchCache.remove(key);
    if (entry != null) _ytSearchCache[key] = entry;
    return entry;
  }

  void _cacheSearch(String key, _YtSearchEntry entry) {
    _ytSearchCache.remove(key);
    _ytSearchCache[key] = entry;
    while (_ytSearchCache.length > _maxCachedSearches) {
      _ytSearchCache.remove(_ytSearchCache.keys.first);
    }
  }

  void _cacheSuggestions(String key, List<String> suggestions) {
    _suggestionsCache.remove(key);
    _suggestionsCache[key] = suggestions;
    while (_suggestionsCache.length > _maxCachedSuggestions) {
      _suggestionsCache.remove(_suggestionsCache.keys.first);
    }
  }

  void _showSearchEntry(_YtSearchEntry entry) {
    hasMoreYtResults.value = entry.hasMore;
    ytSearchResults.value = entry.rawResults;
    youtubeSearchResults.value = entry.songResults;
  }

  void dispose() {
    cancelSearches();
    for (final dispose in _effectDisposals) {
      dispose();
    }
    _effectDisposals.clear();
  }

  /// Fetches a `(query, filter)` first page, sharing an in-flight request
  /// when the same key is asked for twice concurrently.
  Future<_YtSearchEntry?> _fetchSearchEntry(
    String query,
    SearchFilterType? filter,
  ) {
    final key = _searchKey(query, filter);
    final pending = _inFlightSearches[key];
    if (pending != null) return pending;

    final future = _requestSearchEntry(query, filter, key);
    _inFlightSearches[key] = future;
    return future.whenComplete(() => _inFlightSearches.remove(key));
  }

  Future<_YtSearchEntry?> _requestSearchEntry(
    String query,
    SearchFilterType? filter,
    String key,
  ) async {
    try {
      final List<Map<String, dynamic>> rawResults;
      String? continuation;
      if (settingsSignal.useRustYtCatalog.value) {
        // A single request gets both the first page and its continuation
        // token, so the UI paints without waiting for extra pages.
        final page = await ytCatalogRust.searchPage(query, filter: filter);
        rawResults = page.items;
        continuation = page.continuation;
      } else {
        rawResults = await youtubeService.search(
          query,
          filter: filter,
          limit: 20,
        );
      }
      final songs = (filter == SearchFilterType.songs || filter == null)
          ? rawResults.map(youtubeDatasource.mapToSong).whereType<Song>().toList()
          : <Song>[];
      final entry = _YtSearchEntry(
        rawResults: rawResults,
        songResults: songs,
        continuation: continuation,
        hasMore: rawResults.length >= 20 ||
            (continuation != null && continuation.isNotEmpty),
      );
      _cacheSearch(key, entry);
      return entry;
    } catch (e) {
      debugPrint('SearchSignal: YouTube search error: $e');
      return null;
    }
  }

  Future<void> _runSuggestions(String trimmedQuery, int gen) async {
    final key = trimmedQuery.toLowerCase();
    final cached = _suggestionsCache[key];
    if (cached != null) {
      if (gen == _suggestionsGeneration) searchSuggestions.value = cached;
      return;
    }
    try {
      final suggestions = await youtubeDatasource.getSearchSuggestions(
        trimmedQuery,
      );
      _cacheSuggestions(key, suggestions);
      if (gen == _suggestionsGeneration) searchSuggestions.value = suggestions;
    } catch (e) {
      debugPrint('Search suggestions error: $e');
    }
  }

  void _initEffects() {
    // Search suggestions effect
    _effectDisposals.add(
      effect(() {
        final query = searchQuery.value;
        _suggestionsDebounce?.cancel();
        final gen = ++_suggestionsGeneration;

        if (query.trim().isEmpty) {
          searchSuggestions.value = [];
          return;
        }

        final cached = _suggestionsCache[query.trim().toLowerCase()];
        if (cached != null) {
          searchSuggestions.value = cached;
          return;
        }

        _suggestionsDebounce = Timer(
          const Duration(milliseconds: 300),
          () => _runSuggestions(query.trim(), gen),
        );
      }),
    );

    // Local search effect
    _effectDisposals.add(
      effect(() {
        final query = searchQuery.value;
        final filter = localSearchFilter.value;
        _localSearchDebounce?.cancel();

        if (query.isEmpty) {
          localSearchResults.value = [];
          localSearchPlaylists.value = [];
          localSearchAlbums.value = [];
          localSearchArtists.value = [];
          localSearchFolders.value = [];
          return;
        }

        _localSearchDebounce = Timer(const Duration(milliseconds: 150), () {
          localSearchResults.value = [];
          localSearchPlaylists.value = [];
          localSearchAlbums.value = [];
          localSearchArtists.value = [];
          localSearchFolders.value = [];

          final allSongs = audioSignal.allSongs.value;

          switch (filter) {
            case LocalSearchFilter.songs:
              localSearchResults.value = LocalSearchService.searchSongs(
                query,
                allSongs,
              );
              break;
            case LocalSearchFilter.playlists:
              localSearchPlaylists.value = LocalSearchService.searchPlaylists(
                query,
                audioSignal.playlists.value,
              );
              break;
            case LocalSearchFilter.albums:
              localSearchAlbums.value = LocalSearchService.searchAlbums(
                query,
                audioSignal.albums.value,
              );
              break;
            case LocalSearchFilter.artists:
              localSearchArtists.value = LocalSearchService.searchArtists(
                query,
                audioSignal.artists.value,
              );
              break;
            case LocalSearchFilter.folders:
              localSearchFolders.value = LocalSearchService.searchFolders(
                query,
                allSongs,
              );
              break;
          }
        });
      }),
    );

    // YouTube search effect
    String? lastQuery;
    SearchFilterType? lastFilter;
    _effectDisposals.add(
      effect(() {
        final query = searchQuery.value;
        final filter = ytSearchFilter.value;
        _searchDebounce?.cancel();
        final gen = ++_searchGeneration;
        final trimmedQuery = query.trim();

        if (trimmedQuery.isEmpty) {
          youtubeSearchResults.value = [];
          ytSearchResults.value = [];
          hasMoreYtResults.value = false;
          lastQuery = null;
          lastFilter = null;
          return;
        }

        // A filter-only switch (or a submitted query) has nothing to
        // debounce: fire immediately. Typing still waits for a short pause.
        final queryChanged = trimmedQuery != lastQuery;
        final delay = queryChanged && lastQuery != null && lastFilter == filter
            ? const Duration(milliseconds: 250)
            : Duration.zero;
        lastQuery = trimmedQuery;
        lastFilter = filter;

        Future<void> run() async {
          final key = _searchKey(trimmedQuery, filter);
          final cached = _cachedSearch(key);
          if (cached != null) {
            // Stale-while-revalidate: show the cached page instantly, then
            // refresh it quietly so a cached filter switch is never stale.
            if (gen == _searchGeneration) {
              _showSearchEntry(cached);
              isSearchingYoutube.value = false;
            }
            final fresh = await _fetchSearchEntry(trimmedQuery, filter);
            if (gen != _searchGeneration || fresh == null) return;
            // Never replace a longer, already-paged entry with page one.
            if (fresh.loadedCount >= cached.loadedCount) {
              _showSearchEntry(fresh);
            }
            return;
          }

          isSearchingYoutube.value = true;
          try {
            final entry = await _fetchSearchEntry(trimmedQuery, filter);
            if (gen != _searchGeneration || entry == null) return;
            _showSearchEntry(entry);
            debugPrint(
              'SearchSignal: Search results updated (${entry.rawResults.length} items)',
            );
          } finally {
            if (gen == _searchGeneration) isSearchingYoutube.value = false;
          }
        }

        if (delay == Duration.zero) {
          unawaited(run());
        } else {
          _searchDebounce = Timer(delay, run);
        }
      }),
    );
  }

  Future<void> loadMoreYtResults() async {
    if (isSearchingYoutube.value) return;
    final query = searchQuery.value.trim();
    if (query.isEmpty) return;

    final filter = ytSearchFilter.value;
    final key = _searchKey(query, filter);
    final entry = _cachedSearch(key);
    if (entry == null || !entry.hasMore) return;

    final gen = _searchGeneration;
    isSearchingYoutube.value = true;
    try {
      List<Map<String, dynamic>> newItems;
      String? nextContinuation;
      if (settingsSignal.useRustYtCatalog.value) {
        final token = entry.continuation;
        if (token == null || token.isEmpty) {
          entry.hasMore = false;
          hasMoreYtResults.value = false;
          return;
        }
        final page = await ytCatalogRust.searchContinuation(token, filter: filter);
        if (gen != _searchGeneration) return;
        newItems = page.items;
        nextContinuation = page.continuation;
      } else {
        final rawResults = await youtubeService.search(
          query,
          filter: filter,
          limit: entry.loadedCount + 20,
        );
        if (gen != _searchGeneration) return;
        if (rawResults.length <= entry.loadedCount) {
          entry.hasMore = false;
          hasMoreYtResults.value = false;
          return;
        }
        newItems = rawResults.skip(entry.loadedCount).toList();
        nextContinuation = null;
      }

      if (newItems.isEmpty) {
        entry.hasMore = false;
        hasMoreYtResults.value = false;
        return;
      }

      entry.rawResults = List<Map<String, dynamic>>.from(entry.rawResults)
        ..addAll(newItems);
      ytSearchResults.value = entry.rawResults;

      if (filter == SearchFilterType.songs || filter == null) {
        entry.songResults = List<Song>.from(entry.songResults)
          ..addAll(newItems.map(youtubeDatasource.mapToSong).whereType<Song>());
        youtubeSearchResults.value = entry.songResults;
      }

      entry.continuation = nextContinuation;
      entry.hasMore = nextContinuation != null && nextContinuation.isNotEmpty;
      hasMoreYtResults.value = entry.hasMore;
      _cacheSearch(key, entry);
    } catch (e) {
      debugPrint('Error loading more YouTube search results: $e');
    } finally {
      isSearchingYoutube.value = false;
    }
  }

  Future<void> _loadRecentSearches() async {
    final prefs = await SharedPreferences.getInstance();
    recentSearches.value = prefs.getStringList('recentSearches') ?? [];
  }

  Future<void> addRecentSearch(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;
    final current = List<String>.from(recentSearches.value);
    current.remove(q);
    current.insert(0, q);
    if (current.length > 10) {
      current.removeLast();
    }
    recentSearches.value = current;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('recentSearches', current);
  }

  Future<void> removeRecentSearch(String query) async {
    final current = List<String>.from(recentSearches.value);
    current.remove(query);
    recentSearches.value = current;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('recentSearches', current);
  }

  Future<void> clearRecentSearches() async {
    recentSearches.value = [];
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('recentSearches');
  }

  Future<void> loadExploreData({bool force = false}) async {
    if (isLoadingExplore.value) return;
    final sources = providerRegistry.catalogOf(
        settingsSignal.enabledStreamingProviders.value);

    if (!force) {
      // 1. Try cache first for all enabled sources
      final cached = <SongSource, Map<String, dynamic>>{};
      final cachedMoods = <SongSource, Map<String, dynamic>>{};
      for (final src in sources) {
        try {
          final ds = providerRegistry.datasource(src);
          cached[src] = await ds.getCachedExplore() ?? {};
          cachedMoods[src] = await ds.getCachedMoodCategories() ?? {};
        } catch (_) {}
      }
      // If any source had a cache hit, populate and skip fetching
      if (cached.values.any((m) => m.isNotEmpty)) {
        exploreData = cached;
        moodCategories = cachedMoods;
        return;
      }
    }

    isLoadingExplore.value = true;
    try {
      final futures = <SongSource, Future<Map<String, dynamic>>>{};
      final moodFutures = <SongSource, Future<Map<String, dynamic>>>{};
      for (final src in sources) {
        final ds = providerRegistry.datasource(src);
        futures[src] = ds.getExplore();
        moodFutures[src] = ds.getMoodCategories();
      }
      final exploreResults = await Future.wait(futures.values);
      final moodResults = await Future.wait(moodFutures.values);
      final srcs = sources.toList();
      for (var i = 0; i < srcs.length; i++) {
        exploreData[srcs[i]] = exploreResults[i];
        moodCategories[srcs[i]] = moodResults[i];
      }
    } catch (e) {
      debugPrint('Error loading explore data: $e');
    } finally {
      isLoadingExplore.value = false;
    }
  }

  void cancelSearches() {
    _searchDebounce?.cancel();
    _searchDebounce = null;
    _localSearchDebounce?.cancel();
    _localSearchDebounce = null;
    _suggestionsDebounce?.cancel();
    _suggestionsDebounce = null;
  }
}

final searchSignal = SearchSignal();
