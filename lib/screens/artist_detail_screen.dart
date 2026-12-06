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
import '../models/song.dart';
import '../models/library_models.dart';
import '../widgets/components/detail_page_header.dart';
import '../widgets/components/empty_sliver.dart';
import '../widgets/components/song_list_view.dart';
import '../widgets/song_actions_sheet.dart';
import '../widgets/components/song_tile.dart';
import '../widgets/components/standard_sliver_grid.dart';
import '../widgets/components/song_grid_card.dart';
import '../widgets/components/view_toggle_button.dart';
import '../theme/app_theme_tokens.dart';

class ArtistDetailScreen extends StatefulWidget {
  final String artistName;

  const ArtistDetailScreen({super.key, required this.artistName});

  @override
  State<ArtistDetailScreen> createState() => _ArtistDetailScreenState();
}

class _ArtistDetailScreenState extends State<ArtistDetailScreen>
    with DetailHeaderArtBinding<ArtistDetailScreen> {
  Artist get _artist {
    final artists = audioSignal.artists.value;
    final map = {for (final a in artists) a.name: a};
    return map[widget.artistName] ?? Artist(name: widget.artistName, songs: []);
  }

  @override
  String? get headerArtCoverPath => _artist.picturePath ??
      (_artist.songs.isNotEmpty ? _artist.songs.first.path : null);

  @override
  String? get headerPageTitle => widget.artistName;

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final artist = _artist;
        final artDir = audioSignal.albumArtDir.value;

        String fallbackArtPath = '';
        if (artist.songs.isNotEmpty) {
          final firstSongWithArt = artist.songs.firstWhere(
            (s) => s.path.isNotEmpty,
            orElse: () => artist.songs.first,
          );
          if (firstSongWithArt.path.isNotEmpty) {
            fallbackArtPath =
                SongTile.getArtPath(firstSongWithArt.path, artDir);
          }
        }

        final isEmpty = artist.songs.isEmpty;

        return Scaffold(
          backgroundColor: Colors.transparent,
          body: CustomScrollView(
            slivers: [
              DetailPageHeader(
                title: artist.name,
                subtitle:
                    '${artist.songCount} songs • ${artist.albums.length} albums',
                songs: artist.songs,
                artPath: artist.picturePath ?? fallbackArtPath,
                fallbackIcon: FontAwesomeIcons.user,
                circularLeading: true,
                actions: [
                  ViewToggleButton(isGrid: audioSignal.isArtistDetailGridView),
                ],
              ),

              if (isEmpty)
                const EmptySliver(message: 'No tracks for this artist')
              else if (audioSignal.isArtistDetailGridView.value)
                StandardSliverGrid<Song>(
                  items: artist.songs,
                  childAspectRatio: 0.8,
                  itemBuilder: (context, song, index) {
                    return SongGridCard(
                      song: song,
                      artPath: SongTile.getArtPath(song.path, artDir),
                      onTap: () =>
                          audioSignal.playSong(song, fromList: artist.songs),
                    );
                  },
                )
              else
                SongListView(
                  songs: artist.songs,
                  showIndex: true,
                  addBottomPadding: false,
                  trailingBuilder: (context, song, index) => IconButton(
                    onPressed: () => showSongMoreActionsSheet(
                      context: context,
                      song: song,
                    ),
                    icon: FaIcon(
                      FontAwesomeIcons.ellipsisVertical,
                      size: 16,
                      color: context.mutedText(0.38),
                    ),
                  ),
                ),

              SliverToBoxAdapter(
                child: SizedBox(height: audioSignal.reservedHeight.value),
              ),
            ],
          ),
        );
      },
    );
  }
}