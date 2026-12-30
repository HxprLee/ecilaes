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
import 'package:signals/signals_flutter.dart';
import '../../signals/search_signal.dart';
import '../../signals/audio_signal.dart';
import '../../router/routes.dart';
import '../../utils/navigation.dart';
import '../../widgets/components/sliver_page_header.dart';
import '../../services/youtube_datasource.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  @override
  void initState() {
    super.initState();
    searchSignal.loadExploreData();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SignalBuilder(builder: (context) {
        final recentSearches = searchSignal.recentSearches.value;
        final isLoading = searchSignal.isLoadingExplore.value;
        final exploreData = searchSignal.currentExploreData.value;
        final moodCategories = searchSignal.currentMoodCategories.value;

        return NotificationListener<OverscrollIndicatorNotification>(
          onNotification: (notification) {
            if (notification.leading) {
              searchSignal.loadExploreData(force: true);
            }
            return false;
          },
          child: CustomScrollView(
          slivers: [
            const SliverPageHeader(
              title: 'Search',
              subtitle: 'Discover music',
            ),
            if (recentSearches.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(left: 24, right: 24, top: 16, bottom: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Recent Searches',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      TextButton(
                        onPressed: () => searchSignal.clearRecentSearches(),
                        child: const Text('Clear'),
                      ),
                    ],
                  ),
                ),
              ),
            if (recentSearches.isNotEmpty)
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final query = recentSearches[index];
                      return ListTile(
                        leading: const Icon(Icons.history, size: 20),
                        title: Text(query),
                        trailing: IconButton(
                          icon: const Icon(Icons.close, size: 16),
                          onPressed: () {
                            searchSignal.removeRecentSearch(query);
                          },
                        ),
                        onTap: () {
                          // TODO: Set text field value in header somehow?
                          // The header controllers are internal to the shells.
                          // Setting the signal alone might not update the TextField unless it's bound.
                          // We'll just push to results for now.
                          searchSignal.searchQuery.value = query;
                          navigatePush(context, AppRoutes.searchResult);
                        },
                      );
                    },
                    childCount: recentSearches.length,
                  ),
                ),
              ),

            if (isLoading)
              const SliverFillRemaining(
                child: Center(child: CircularProgressIndicator()),
              )
            else ...[
              if (exploreData['new_videos'] != null)
                _buildSection(context, 'New Music Videos', 'new_videos', exploreData['new_videos']),

              if (exploreData['new_releases'] != null)
                _buildSection(context, 'New Releases', 'new_releases', exploreData['new_releases']),

              if (exploreData['top_songs'] != null && exploreData['top_songs']['items'] != null)
                _buildSection(context, 'Top Songs', 'top_songs', exploreData['top_songs']['items']),

              if (exploreData['moods_and_genres'] != null)
                _buildMoods(context, 'Mood & Genres', exploreData['moods_and_genres']),
              
              if (moodCategories.isNotEmpty)
                ...moodCategories.entries.map((e) => _buildMoods(context, e.key, e.value)),
            ],

            SliverToBoxAdapter(
              child: SizedBox(height: audioSignal.reservedHeight.value),
            ),
          ],
          ),
        );
      }),
    );
  }

  Widget _buildSection(BuildContext context, String title, String sectionKey, List<dynamic> items) {
    if (items.isEmpty) return const SliverToBoxAdapter(child: SizedBox.shrink());

    return SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 8, 16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.chevron_right),
                  onPressed: () => navigatePush(context, AppRoutes.seeMore, extra: {'sectionKey': sectionKey, 'title': title}),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 220,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: items.length,
              itemBuilder: (context, index) {
                final item = items[index] as Map<String, dynamic>;
                final titleText = item['title'] ?? item['name'] ?? 'Unknown';
                final isVideo = sectionKey == 'new_videos' || item['resultType'] == 'video';
                final thumbnails = item['thumbnails'];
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
                } else if (item['thumbnailUrl'] != null) {
                  thumbnailUrl = youtubeDatasource.transformThumbnail(
                    item['thumbnailUrl'].toString(),
                    isYtVideo: isVideo,
                  );
                }
                
                final artists = item['artists'];
                String subtitle = '';
                if (artists is List && artists.isNotEmpty) {
                  subtitle = artists.map((a) => (a as Map)['name'] ?? '').join(', ');
                } else if (item['views'] != null) {
                  subtitle = item['views'];
                }

                return SizedBox(
                  width: 160,
                  child: InkWell(
                    onTap: () {
                      final videoId = item['videoId']?.toString() ?? '';
                      if (videoId.isNotEmpty) {
                        final song = youtubeDatasource.mapToSong({
                          ...item,
                          'title': titleText,
                          'videoId': videoId,
                          'thumbnails': thumbnailUrl.isNotEmpty ? [{'url': thumbnailUrl}] : null,
                          'resultType': isVideo ? 'video' : item['resultType'],
                        });
                        if (song != null) audioSignal.playSong(song);
                      } else if (item['browseId'] != null) {
                        final browseId = item['browseId'].toString();
                        if (item['type'] == 'Album' || browseId.startsWith('MPRE')) {
                          navigatePush(
                            context,
                            '${AppRoutes.youtubeMusic}/album/${Uri.encodeComponent(browseId)}',
                            extra: {'title': titleText, 'thumbnailUrl': thumbnailUrl},
                          );
                        } else if (browseId.startsWith('UC') || browseId.startsWith('MPLA')) {
                          navigatePush(
                            context,
                            '${AppRoutes.youtubeMusic}/artist/${Uri.encodeComponent(browseId)}',
                            extra: {'name': titleText, 'thumbnailUrl': thumbnailUrl},
                          );
                        } else {
                          final playlistId = browseId.startsWith('VL') ? browseId.substring(2) : browseId;
                          navigatePush(
                            context,
                            '${AppRoutes.youtubeMusic}/playlist/${Uri.encodeComponent(playlistId)}',
                            extra: {'title': titleText, 'thumbnailUrl': thumbnailUrl},
                          );
                        }
                      }
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.all(8.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: AspectRatio(
                              aspectRatio: 1.0,
                              child: Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(8),
                                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                                  image: thumbnailUrl.isNotEmpty ? DecorationImage(
                                    image: NetworkImage(thumbnailUrl),
                                    fit: BoxFit.cover,
                                  ) : null,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            titleText,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                          ),
                          if (subtitle.isNotEmpty)
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMoods(BuildContext context, String title, List<dynamic> items) {
    if (items.isEmpty) return const SliverToBoxAdapter(child: SizedBox.shrink());

    return SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
            child: Text(
              title,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: items.map((item) {
                final map = item as Map<String, dynamic>;
                return ActionChip(
                  label: Text(map['title'] ?? ''),
                  onPressed: () {
                    if (map['params'] != null) {
                       navigatePush(context, '${AppRoutes.mood}/${Uri.encodeComponent(map['params'])}', extra: map['title']);
                    } else {
                       searchSignal.searchQuery.value = map['title'] ?? '';
                       navigatePush(context, AppRoutes.searchResult);
                    }
                  },
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }
}
