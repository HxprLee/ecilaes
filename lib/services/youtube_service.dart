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

import 'dart:io';
import '../models/song.dart';
import 'streaming/youtube_stream_service.dart';
import 'youtube_datasource.dart';

/// Back-compat facade over [youtubeStreamService].
///
/// New code should import [youtubeStreamService] directly or use
/// `providerRegistry.streamService(SongSource.youtubeMusic)`.
class YoutubeService {
  static final YoutubeService _instance = YoutubeService._internal();
  factory YoutubeService() => _instance;
  YoutubeService._internal();

  String? get lastStreamMimeType => youtubeStreamService.lastStreamMimeType;
  int? get lastStreamBitrateKbps => youtubeStreamService.lastStreamBitrateKbps;

  Future<File?> downloadAudioToFile(String videoId, String outputPath) =>
      youtubeStreamService.downloadAudioToFile(videoId, outputPath);

  Future<List<Song>> searchSongs(String query) =>
      youtubeDatasource.searchSongs(query);

  Future<List<Map<String, dynamic>>> search(
    String query, {
    SearchFilterType? filter,
    int limit = 20,
  }) =>
      youtubeDatasource.search(query, filter: filter, limit: limit);
}

final youtubeService = YoutubeService();
