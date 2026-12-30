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
import 'package:flutter/foundation.dart';

import 'fouca/frb_generated/api.dart' show YtCatalogBridge;
import '../signals/settings_signal.dart';
import 'streaming/search_filter_type.dart';

/// Dart facade over the native Rust InnerTube catalog bridge.
///
/// The Rust side returns encoded JSON so the FFI boundary stays a fixed set
/// of primitives; this class decodes it back into `Map<String, dynamic>` and
/// `List<Map<String, dynamic>>` shapes that `YoutubeDatasource` already
/// consumes, making it a drop-in replacement for `ytmusicapi_dart`.
class YtCatalogRust {
  static final YtCatalogRust _instance = YtCatalogRust._internal();
  factory YtCatalogRust() => _instance;
  YtCatalogRust._internal();

  final YtCatalogBridge _bridge = const YtCatalogBridge();
  bool _initialized = false;
  Future<void>? _initFuture;

  /// Initializes the shared Rust InnerTube client with the active cookie.
  Future<void> init({bool force = false}) {
    if (_initialized && !force) return Future.value();
    return _initFuture ??= _init().whenComplete(() => _initFuture = null);
  }

  Future<void> _init() async {
    final raw = settingsSignal.ytAuthCookie.value;
    final cookie = raw == null || raw.isEmpty
        ? null
        : raw.replaceAll(RegExp(r'[^\x20-\x7E]'), '');
    try {
      await _bridge.setAuth(
        cookie: cookie == null || cookie.isEmpty ? null : cookie,
      );
      _initialized = true;
    } catch (e) {
      debugPrint('YtCatalogRust init error: $e');
    }
  }

  List<Map<String, dynamic>> _decodeList(String raw) {
    final value = jsonDecode(raw);
    if (value is! List) return [];
    return value
        .map((e) => e is Map ? Map<String, dynamic>.from(e) : <String, dynamic>{})
        .toList();
  }

  Map<String, dynamic> _decodeMap(String raw) {
    final value = jsonDecode(raw);
    return value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};
  }

  /// Fetches one continuation page of search results, returning the raw
  /// items and the token for the following page.
  Future<({List<Map<String, dynamic>> items, String? continuation})> searchPage(
    String query, {
    SearchFilterType? filter,
  }) async {
    await init();
    if (settingsSignal.useRustYtCatalog.value) {
      try {
        final decoded = jsonDecode(await _bridge.searchPage(
          query: query,
          filter: filter?.name,
        ));
        final page = decoded is Map
            ? Map<String, dynamic>.from(decoded)
            : <String, dynamic>{};
        return (
          items: _items(page['items']),
          continuation: page['continuation']?.toString(),
        );
      } catch (e) {
        debugPrint('YtCatalogRust searchPage error: $e');
      }
    }
    return (items: <Map<String, dynamic>>[], continuation: null);
  }

  /// Fetches one continuation page of a search using the token returned by
  /// [searchPage] or a previous [searchContinuation] call.
  ///
  /// Returns an empty item list when the Rust catalog flag is off.
  Future<({List<Map<String, dynamic>> items, String? continuation})>
      searchContinuation(String token, {SearchFilterType? filter}) async {
    if (!settingsSignal.useRustYtCatalog.value) {
      return (items: <Map<String, dynamic>>[], continuation: null);
    }
    await init();
    try {
      final decoded = jsonDecode(await _bridge.searchContinuation(
        token: token,
        filter: filter?.name,
      ));
      final page = decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
      return (
        items: _items(page['items']),
        continuation: page['continuation']?.toString(),
      );
    } catch (e) {
      debugPrint('YtCatalogRust searchContinuation error: $e');
      return (items: <Map<String, dynamic>>[], continuation: null);
    }
  }

  List<Map<String, dynamic>> _items(dynamic raw) => raw is List
      ? raw
          .map((e) => e is Map ? Map<String, dynamic>.from(e) : <String, dynamic>{})
          .toList()
      : <Map<String, dynamic>>[];

  Future<List<Map<String, dynamic>>> search(
    String query, {
    SearchFilterType? filter,
    int limit = 20,
  }) async {
    await init();
    return _decodeList(await _bridge.search(
      query: query,
      filter: filter?.name,
      limit: limit,
      ignoreSpelling: false,
    ));
  }

  Future<List<String>> getSearchSuggestions(String query) async {
    await init();
    final items = _decodeList(await _bridge.suggestions(query: query));
    return items
        .map((e) => e['text']?.toString() ?? e.values.firstOrNull?.toString() ?? '')
        .where((s) => s.isNotEmpty)
        .toList();
  }

  Future<Map<String, dynamic>> getExplore() async =>
      _decodeMap(await _bridge.explore());

  Future<Map<String, dynamic>> getMoodCategories() async =>
      _decodeMap(await _bridge.moods());

  Future<List<Map<String, dynamic>>> getMoodPlaylists(String params) async =>
      _decodeList(await _bridge.moodPlaylists(params: params));

  Future<Map<String, dynamic>> getCharts({String country = 'ZZ'}) async =>
      _decodeMap(await _bridge.charts(country: country));

  Future<List<Map<String, dynamic>>> getHomeSections({int limit = 40}) async =>
      _decodeList(await _bridge.home(limit: limit));

  Future<Map<String, dynamic>> getAlbum(String browseId) async =>
      _decodeMap(await _bridge.album(browseId: browseId));

  Future<Map<String, dynamic>> getArtist(String channelId) async =>
      _decodeMap(await _bridge.artist(channelId: channelId));

  Future<Map<String, dynamic>> getPlaylist(String playlistId, {int? limit}) async =>
      _decodeMap(await _bridge.playlist(
        playlistId: playlistId,
        limit: limit,
        related: false,
        suggestionsLimit: 0,
      ));

  Future<Map<String, dynamic>> getWatchPlaylist(String videoId, {int limit = 25}) async =>
      _decodeMap(await _bridge.watchPlaylist(
        videoId: videoId,
        limit: limit,
        radio: false,
        shuffle: false,
      ));

  Future<Map<String, dynamic>> getRadio(String videoId, {int limit = 51}) async =>
      _decodeMap(await _bridge.watchPlaylist(
        videoId: videoId,
        limit: limit,
        radio: true,
        shuffle: false,
      ));

  Future<String?> getAccountName() => _bridge.accountName();

  Future<String> ytRequest(
    String endpoint,
    Map<String, dynamic> body, {
    String additionalParams = '',
  }) =>
      _bridge.ytRequest(
        endpoint: endpoint,
        body: jsonEncode(body),
        additionalParams: additionalParams,
      );
}
