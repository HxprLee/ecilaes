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
import '../widgets/song_actions_sheet.dart';
import '../theme/app_theme_tokens.dart';

class YtAlbumScreen extends StatefulWidget {
  final String browseId;
  final String title;
  final String thumbnailUrl;

  const YtAlbumScreen({
    super.key,
    required this.browseId,
    required this.title,
    this.thumbnailUrl = '',
  });

  @override
  State<YtAlbumScreen> createState() => _YtAlbumScreenState();
}

class _YtAlbumScreenState extends State<YtAlbumScreen>
    with DetailHeaderArtBinding<YtAlbumScreen> {
  Map<String, dynamic> _albumData = {};
  bool _loading = true;

  @override
  bool get headerArtCoverIsNetwork => true;

  @override
  String? get headerArtCoverPath {
    final thumb = _albumData['thumbnailUrl'] ?? widget.thumbnailUrl;
    return thumb.isNotEmpty ? thumb : null;
  }

  @override
  String? get headerPageTitle =>
      _albumData['title']?.toString() ?? widget.title;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final data = await youtubeDatasource.getAlbumDetail(widget.browseId);
    if (mounted) {
      setState(() {
        _albumData = data;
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
    final title = _albumData['title'] ?? widget.title;
    final artist = _albumData['artistName'] ?? '';
    final year = _albumData['year'] ?? '';
    final thumbUrl = _albumData['thumbnailUrl'] ?? widget.thumbnailUrl;
    final tracks = (_albumData['tracks'] as List<Song>?) ?? [];

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: CustomScrollView(
        slivers: [
          DetailPageHeader(
            title: title,
            subtitle: [artist, if (year.toString().isNotEmpty) year]
                .join(' • '),
            songs: tracks,
            artNetworkUrl: thumbUrl,
            fallbackIcon: FontAwesomeIcons.compactDisc,
          ),

          if (_loading)
            const LoadingSliver()
          else if (tracks.isEmpty)
            const EmptySliver(message: 'No tracks found')
          else
            SongListView(
              songs: tracks,
              showIndex: true,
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