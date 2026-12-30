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

import 'package:material_ui/material_ui.dart';
import '../../../router/routes.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:signals/signals_flutter.dart';
import '../../../signals/audio_signal.dart';
import '../../../signals/search_signal.dart';
import '../../../models/song.dart';
import '../../../services/youtube_datasource.dart';
import '../../../utils/navigation.dart';
import '../../../widgets/components/standard_sliver_list.dart';

class RawResultsList {
  static List<Widget> buildSlivers(
    BuildContext context, {
    required List<Map<String, dynamic>> results,
    required bool isSearching,
    required SearchFilterType filterType,
  }) {
    final resultsWidget = SignalBuilder(builder: (context) {
      final isSearchingYoutube = searchSignal.isSearchingYoutube.value;
      return StandardSliverList<Map<String, dynamic>>(
        items: results,
        isLoading: isSearchingYoutube && results.isEmpty,
        emptyMessage: isSearching
            ? 'No results found'
            : 'Start typing to search',
        itemBuilder: (context, item, index) {
          final title =
              item['title'] ??
              item['name'] ??
              item['artist'] ??
              item['author'] ??
              'Unknown';
          final artists = item['artists'];
          final subtitle = (artists is List && artists.isNotEmpty)
              ? artists.map((a) => (a as Map)['name'] ?? '').join(', ')
              : (item['author']?.toString() ??
                    item['subtitle']?.toString() ??
                    item['type']?.toString() ??
                    '');
          final thumbnails = item['thumbnails'];
          final isVideo = filterType == SearchFilterType.videos ||
              item['resultType'] == 'video';
          String thumbnailUrl = '';
          if (thumbnails is List && thumbnails.isNotEmpty) {
            for (var i = thumbnails.length - 1; i >= 0; i--) {
              final url = youtubeDatasource.transformThumbnail(
                thumbnails[i]['url']?.toString() ?? '',
                isYtVideo: isVideo,
              );
              if (url.isNotEmpty) {
                thumbnailUrl = url;
                break;
              }
            }
          }
          final isCircular = filterType == SearchFilterType.artists;

          return ListTile(
            contentPadding: const EdgeInsets.symmetric(
              vertical: 4,
              horizontal: 24,
            ),
            leading: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: isCircular
                    ? BorderRadius.circular(24)
                    : BorderRadius.circular(4),
                image: thumbnailUrl.isNotEmpty
                    ? DecorationImage(
                        image: ResizeImage(
                          NetworkImage(thumbnailUrl),
                          width: 200,
                        ),
                        fit: BoxFit.cover,
                      )
                    : null,
              ),
              child: thumbnailUrl.isEmpty
                  ? Center(
                      child: FaIcon(
                        _getPlaceholderIcon(filterType),
                        size: 18,
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.24),
                      ),
                    )
                  : null,
            ),
            title: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Theme.of(context).colorScheme.secondary,
                fontWeight: FontWeight.w600,
                fontSize: 14,
              ),
            ),
            subtitle: subtitle.isNotEmpty
                ? Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Theme.of(
                        context,
                      ).colorScheme.secondary.withValues(alpha: 0.7),
                      fontSize: 12,
                    ),
                  )
                : null,
            onTap: () {
              if (filterType == SearchFilterType.videos &&
                  (item['videoId']?.toString().isNotEmpty ?? false)) {
                final song = youtubeDatasource.mapToSong(item);
                if (song == null) return;
                searchSignal.ytBrowseResults.value = [
                  ...searchSignal.ytBrowseResults.value,
                  song,
                ];
                searchSignal.streamingBrowseResults[SongSource.youtubeMusic]!.value = [
                  ...searchSignal.streamingBrowseResults[SongSource.youtubeMusic]!.value,
                  song,
                ];
                audioSignal.playSong(song);
              } else if (filterType == SearchFilterType.albums &&
                  item['browseId'] != null) {
                navigatePush(
                  context,
                  '${AppRoutes.youtubeMusic}/album/${Uri.encodeComponent(item['browseId'])}',
                  extra: {'title': title, 'thumbnailUrl': thumbnailUrl},
                );
              } else if (filterType == SearchFilterType.artists &&
                  (item['browseId'] != null)) {
                navigatePush(
                  context,
                  '${AppRoutes.youtubeMusic}/artist/${Uri.encodeComponent(item['browseId'])}',
                  extra: {'name': title, 'thumbnailUrl': thumbnailUrl},
                );
              } else if ((filterType == SearchFilterType.community_playlists ||
                      filterType == SearchFilterType.featured_playlists ||
                      filterType == SearchFilterType.playlists) &&
                  item['browseId'] != null) {
                String playlistId = item['browseId'];
                if (playlistId.startsWith('VL')) {
                  playlistId = playlistId.substring(2);
                }
                navigatePush(
                  context,
                  '${AppRoutes.youtubeMusic}/playlist/${Uri.encodeComponent(playlistId)}',
                  extra: {'title': title, 'thumbnailUrl': thumbnailUrl},
                );
              } else if ((item['videoId']?.toString().isNotEmpty ?? false)) {
                final song = youtubeDatasource.mapToSong(item);
                if (song == null) return;
                searchSignal.ytBrowseResults.value = [
                  ...searchSignal.ytBrowseResults.value,
                  song,
                ];
                searchSignal.streamingBrowseResults[SongSource.youtubeMusic]!.value = [
                  ...searchSignal.streamingBrowseResults[SongSource.youtubeMusic]!.value,
                  song,
                ];
                audioSignal.playSong(song);
              }
            },
          );
        },
      );
    });

    return [resultsWidget];
  }

  static FaIconData _getPlaceholderIcon(SearchFilterType filterType) {
    switch (filterType) {
      case SearchFilterType.videos:
        return FontAwesomeIcons.video;
      case SearchFilterType.albums:
        return FontAwesomeIcons.recordVinyl;
      case SearchFilterType.artists:
        return FontAwesomeIcons.userGroup;
      case SearchFilterType.community_playlists:
      case SearchFilterType.featured_playlists:
      case SearchFilterType.playlists:
        return FontAwesomeIcons.list;
      case SearchFilterType.podcasts:
        return FontAwesomeIcons.podcast;
      case SearchFilterType.episodes:
        return FontAwesomeIcons.circlePlay;
      default:
        return FontAwesomeIcons.music;
    }
  }
}
