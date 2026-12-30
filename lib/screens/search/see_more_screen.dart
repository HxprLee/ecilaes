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
import '../../router/routes.dart';
import 'package:signals/signals_flutter.dart';
import '../../signals/audio_signal.dart';
import '../../services/youtube_datasource.dart';
import '../../utils/navigation.dart';
import '../../widgets/components/sliver_page_header.dart';
import '../../widgets/components/empty_sliver.dart';
import '../../widgets/components/loading_sliver.dart';

class SeeMoreScreen extends StatefulWidget {
  final String sectionKey;
  final String title;

  const SeeMoreScreen({
    super.key,
    required this.sectionKey,
    required this.title,
  });

  @override
  State<SeeMoreScreen> createState() => _SeeMoreScreenState();
}

class _SeeMoreScreenState extends State<SeeMoreScreen> {
  static const _exploreKeys = {
    'new_releases',
    'new_videos',
    'top_songs',
  };

  List<Map<String, dynamic>>? _items;
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);

    List<Map<String, dynamic>>? items;
    if (_exploreKeys.contains(widget.sectionKey)) {
      // Home and Explore screens prepend these sections from getExplore(),
      // so they do not exist in getHomeSections().
      try {
        final explore = await youtubeDatasource.getExplore();
        final raw = explore[widget.sectionKey];
        final list = raw is Map ? raw['items'] : raw;
        if (list is List) {
          items = list.whereType<Map>().map(Map<String, dynamic>.from).toList();
        }
      } catch (_) {}
    } else {
      try {
        final sections = await youtubeDatasource.getHomeSections();
        for (final section in sections) {
          final keyMatches = section['sectionKey'] == widget.sectionKey;
          final titleMatches = section['title'] == widget.title;
          if (!keyMatches && !titleMatches) continue;
          items = (section['items'] as List?)
              ?.whereType<Map>()
              .map(Map<String, dynamic>.from)
              .toList();
          break;
        }
      } catch (_) {}
    }

    if (!mounted) return;
    setState(() {
      _items = items ?? [];
      _isLoading = false;
      if (items == null) {
        _error = 'Section not found.';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: CustomScrollView(
        slivers: [
          SliverPageHeader(
            title: widget.title,
          ),
          if (_isLoading)
            const LoadingSliver()
          else if (_error != null)
            const EmptySliver(message: 'Section not found')
          else if (_items != null && _items!.isEmpty)
            const EmptySliver(message: 'No items found')
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 180,
                  mainAxisSpacing: 16,
                  crossAxisSpacing: 16,
                  childAspectRatio: 0.78,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final item = _items![index];
                    return _buildCard(context, item);
                  },
                  childCount: _items!.length,
                ),
              ),
            ),
          SliverToBoxAdapter(
            child: SignalBuilder(builder: (context) => SizedBox(height: audioSignal.reservedHeight.value)),
          ),
        ],
      ),
    );
  }

  Widget _buildCard(BuildContext context, Map<String, dynamic> item) {
    final titleText = item['title'] ?? item['name'] ?? 'Unknown';
    final isVideo = widget.sectionKey == 'new_videos' || item['resultType'] == 'video';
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
    } else if (item['thumbnailUrl'] != null && item['thumbnailUrl'].toString().isNotEmpty) {
      thumbnailUrl = youtubeDatasource.transformThumbnail(
        item['thumbnailUrl'].toString(),
        isYtVideo: isVideo,
      );
    }

    final artists = item['artists'];
    String subtitle = '';
    if (artists is List && artists.isNotEmpty) {
      subtitle = artists.map((a) => (a is Map) ? (a['name'] ?? '') : '').join(', ');
    } else if (item['description'] != null) {
      subtitle = item['description'].toString();
    } else if (item['views'] != null) {
      subtitle = item['views'].toString();
    }

    return InkWell(
      onTap: () => _onTap(context, item, titleText, thumbnailUrl),
      borderRadius: BorderRadius.circular(8),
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
                  image: thumbnailUrl.isNotEmpty
                      ? DecorationImage(image: NetworkImage(thumbnailUrl), fit: BoxFit.cover)
                      : null,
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
    );
  }

  void _onTap(BuildContext context, Map<String, dynamic> item, String titleText, String thumbnailUrl) {
    final videoId = item['videoId']?.toString() ?? '';
    final isVideo = widget.sectionKey == 'new_videos' || item['resultType'] == 'video';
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
  }
}
