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
import '../signals/audio_signal.dart';
import '../signals/search_signal.dart';
import '../models/song.dart';
import '../services/youtube_datasource.dart';
import '../widgets/components/detail_page_header.dart';
import '../widgets/components/empty_sliver.dart';
import '../widgets/components/loading_sliver.dart';
import '../widgets/components/song_list_view.dart';
import '../widgets/components/view_toggle_button.dart';
import '../widgets/song_actions_sheet.dart';
import '../theme/app_theme_tokens.dart';

class YtPlaylistScreen extends StatefulWidget {
  final String playlistId;
  final String title;
  final String thumbnailUrl;

  const YtPlaylistScreen({
    super.key,
    required this.playlistId,
    required this.title,
    this.thumbnailUrl = '',
  });

  @override
  State<YtPlaylistScreen> createState() => _YtPlaylistScreenState();
}

class _YtPlaylistScreenState extends State<YtPlaylistScreen>
    with DetailHeaderArtBinding<YtPlaylistScreen> {
  Map<String, dynamic> _playlistData = {};
  bool _loading = true;

  @override
  bool get headerArtCoverIsNetwork => true;

  @override
  String? get headerArtCoverPath {
    final thumb = _playlistData['thumbnailUrl'] ?? widget.thumbnailUrl;
    return thumb.toString().isNotEmpty ? thumb.toString() : null;
  }

  @override
  String? get headerPageTitle =>
      _playlistData['title']?.toString() ?? widget.title;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final data = await youtubeDatasource.getPlaylistDetail(widget.playlistId);
    if (mounted) {
      setState(() {
        _playlistData = data;
        _loading = false;
      });
      final tracks = data['tracks'] as List<Song>? ?? [];
      if (tracks.isNotEmpty) {
        searchSignal.ytBrowseResults.value = [
          ...searchSignal.ytBrowseResults.value,
          ...tracks,
        ];
        searchSignal.streamingBrowseResults[SongSource.youtubeMusic]!.value = [
          ...searchSignal.streamingBrowseResults[SongSource.youtubeMusic]!.value,
          ...tracks,
        ];
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = _playlistData['title'] ?? widget.title;
    final author = _playlistData['author'] ?? '';
    final thumbUrl = _playlistData['thumbnailUrl'] ?? widget.thumbnailUrl;
    final tracks = (_playlistData['tracks'] as List<Song>?) ?? [];
    final trackCount = _playlistData['trackCount'] ?? tracks.length;

    final moreOptionsMenu = PopupMenuButton<String>(
      onSelected: (value) {
        if (value == 'save') {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Saving YouTube playlists to the library is not supported yet.',
              ),
            ),
          );
        }
      },
      itemBuilder: (context) => [
        const PopupMenuItem(
          value: 'save',
          child: Row(
            children: [
              Icon(Icons.bookmark_add_outlined, size: 20),
              SizedBox(width: 12),
              Text('Save to Library'),
            ],
          ),
        ),
      ],
      child: Container(
        padding: const EdgeInsets.all(8),
        child: FaIcon(
          FontAwesomeIcons.ellipsisVertical,
          color: context.unselectedIcon(),
          size: 20,
        ),
      ),
    );

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: CustomScrollView(
        slivers: [
          DetailPageHeader(
            title: title,
            subtitle: [
              if (author.toString().isNotEmpty) author,
              '$trackCount songs',
            ].join(' • '),
            songs: tracks,
            artNetworkUrl: thumbUrl,
            fallbackIcon: FontAwesomeIcons.music,
            isCircular: true,
            actions: [
              ViewToggleButton(
                isGrid: audioSignal.isPlaylistDetailGridView,
              ),
            ],
            topActions: [moreOptionsMenu],
          ),

          if (_loading)
            const LoadingSliver()
          else if (tracks.isEmpty)
            const EmptySliver(message: 'No tracks found')
          else
            SongListView(
              songs: tracks,
              showIndex: false,
              addBottomPadding: false,
              trailingBuilder: (context, song, index) => IconButton(
                onPressed: () =>
                    showSongMoreActionsSheet(context: context, song: song),
                icon: FaIcon(
                  FontAwesomeIcons.ellipsisVertical,
                  size: 16,
                  color: context.mutedText(),
                ),
              ),
            ),

          SliverToBoxAdapter(
            child: SignalBuilder(
              builder: (context) =>
                  SizedBox(height: audioSignal.reservedHeight.value),
            ),
          ),
        ],
      ),
    );
  }
}