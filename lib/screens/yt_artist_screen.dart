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
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:signals/signals_flutter.dart';
import '../router/routes.dart';
import '../signals/audio_signal.dart';
import '../signals/search_signal.dart';
import '../models/song.dart';
import '../services/youtube_datasource.dart';
import '../utils/navigation.dart';
import '../widgets/components/detail_page_header.dart';
import '../widgets/components/horizontal_card_row.dart';
import '../widgets/components/image_card.dart';
import '../widgets/components/loading_sliver.dart';
import '../widgets/components/song_list_view.dart';
import '../widgets/song_actions_sheet.dart';
import '../theme/app_theme_tokens.dart';

class YtArtistScreen extends StatefulWidget {
  final String channelId;
  final String name;
  final String thumbnailUrl;

  const YtArtistScreen({
    super.key,
    required this.channelId,
    required this.name,
    this.thumbnailUrl = '',
  });

  @override
  State<YtArtistScreen> createState() => _YtArtistScreenState();
}

class _YtArtistScreenState extends State<YtArtistScreen>
    with DetailHeaderArtBinding<YtArtistScreen> {
  late final Signal<Map<String, dynamic>> _artistData;
  late final Signal<bool> _loading;

  @override
  bool get headerArtCoverIsNetwork => true;

  @override
  String? get headerArtCoverPath {
    final data = _artistData.value;
    final thumb = data['thumbnailUrl'] ?? widget.thumbnailUrl;
    return thumb.toString().isNotEmpty ? thumb.toString() : null;
  }

  @override
  String? get headerPageTitle =>
      _artistData.value['name']?.toString() ?? widget.name;

  @override
  void initState() {
    super.initState();
    _artistData = signal<Map<String, dynamic>>({});
    _loading = signal<bool>(true);
    _load();
  }

  @override
  void dispose() {
    _artistData.dispose();
    _loading.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final data = await youtubeDatasource.getArtistDetail(widget.channelId);
    if (!mounted) return;
    _artistData.value = data;
    _loading.value = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final topSongs = data['topSongs'] as List<Song>? ?? [];
      if (topSongs.isNotEmpty) {
        searchSignal.ytBrowseResults.value = [
          ...searchSignal.ytBrowseResults.value,
          ...topSongs,
        ];
        searchSignal.streamingBrowseResults[SongSource.youtubeMusic]!.value = [
          ...searchSignal.streamingBrowseResults[SongSource.youtubeMusic]!.value,
          ...topSongs,
        ];
      }
    });
  }

  Widget _sectionHeader(BuildContext context, String text) {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 32, 24, 16),
        child: Text(
          text,
          style: Theme.of(context).textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.bold,
                letterSpacing: -0.5,
              ),
        ),
      ),
    );
  }

  String _artUrlForItem(Map<String, dynamic> item) {
    final thumbs = item['thumbnails'];
    if (thumbs is List && thumbs.isNotEmpty) {
      return youtubeDatasource.transformThumbnail(
        thumbs.last['url']?.toString() ?? '',
      );
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final data = _artistData.value;
        final loading = _loading.value;
        final name = data['name'] ?? widget.name;
        final thumbUrl = data['thumbnailUrl'] ?? widget.thumbnailUrl;
        final subscribers = data['subscribers'] ?? '';
        final topSongs = (data['topSongs'] as List<Song>?) ?? [];
        final albums = (data['albums'] as List<Map<String, dynamic>>?) ?? [];
        final singles = (data['singles'] as List<Map<String, dynamic>>?) ?? [];

        return Scaffold(
          backgroundColor: Colors.transparent,
          body: CustomScrollView(
            slivers: [
              DetailPageHeader(
                title: name,
                subtitle: subscribers.isNotEmpty
                    ? '$subscribers subscribers'
                    : null,
                songs: topSongs,
                artNetworkUrl: thumbUrl,
                fallbackIcon: FontAwesomeIcons.user,
                circularLeading: true,
              ),

              if (loading)
                const LoadingSliver()
              else ...[
                if (topSongs.isNotEmpty) ...[
                  _sectionHeader(context, 'Popular Songs'),
                  SongListView(
                    songs: topSongs,
                    showIndex: false,
                    addBottomPadding: false,
                    trailingBuilder: (context, song, index) => IconButton(
                      onPressed: () => showSongMoreActionsSheet(
                        context: context,
                        song: song,
                      ),
                      icon: FaIcon(
                        FontAwesomeIcons.ellipsisVertical,
                        size: 16,
                        color: context.mutedText(),
                      ),
                    ),
                  ),
                ],

                if (albums.isNotEmpty) ...[
                  _sectionHeader(context, 'Albums'),
                  HorizontalCardRow<Map<String, dynamic>>(
                    items: albums,
                    itemBuilder: (context, album) {
                      final artUrl = _artUrlForItem(album);
                      return ImageCard.square(
                        title: album['title'] ?? '',
                        subtitle: album['year']?.toString() ?? '',
                        imageUrl: artUrl,
                        onTap: () {
                          if (album['browseId'] != null) {
                            navigatePush(
                              context,
                              '${AppRoutes.youtube}/album/${Uri.encodeComponent(album['browseId'])}',
                              extra: {
                                'title': album['title'] ?? '',
                                'thumbnailUrl': artUrl,
                              },
                            );
                          }
                        },
                      );
                    },
                  ),
                ],

                if (singles.isNotEmpty) ...[
                  _sectionHeader(context, 'Singles'),
                  HorizontalCardRow<Map<String, dynamic>>(
                    items: singles,
                    itemBuilder: (context, single) {
                      final artUrl = _artUrlForItem(single);
                      return ImageCard.square(
                        title: single['title'] ?? '',
                        subtitle: single['year']?.toString() ?? '',
                        imageUrl: artUrl,
                        onTap: () {
                          if (single['browseId'] != null) {
                            navigatePush(
                              context,
                              '${AppRoutes.youtube}/album/${Uri.encodeComponent(single['browseId'])}',
                              extra: {
                                'title': single['title'] ?? '',
                                'thumbnailUrl': artUrl,
                              },
                            );
                          }
                        },
                      );
                    },
                  ),
                ],
              ],

              SliverToBoxAdapter(
                child: SignalBuilder(
                  builder: (context) =>
                      SizedBox(height: audioSignal.reservedHeight.value),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}