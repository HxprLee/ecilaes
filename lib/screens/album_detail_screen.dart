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

class AlbumDetailScreen extends StatefulWidget {
  final String albumName;
  final String artistName;

  const AlbumDetailScreen({
    super.key,
    required this.albumName,
    required this.artistName,
  });

  @override
  State<AlbumDetailScreen> createState() => _AlbumDetailScreenState();
}

class _AlbumDetailScreenState extends State<AlbumDetailScreen>
    with DetailHeaderArtBinding<AlbumDetailScreen> {
  @override
  String? get headerArtCoverPath {
    final album = audioSignal.albums.value.firstWhere(
      (a) => a.name == widget.albumName && a.artist == widget.artistName,
      orElse: () => Album(
        name: widget.albumName,
        artist: widget.artistName,
        songs: [],
      ),
    );
    return album.songs.isNotEmpty ? album.firstSongPath : null;
  }

  @override
  String? get headerPageTitle => widget.albumName;

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final albums = audioSignal.albums.value;
        final albumMap = {for (final a in albums) '${a.name}|${a.artist}': a};
        final album = albumMap['${widget.albumName}|${widget.artistName}'] ??
            Album(
              name: widget.albumName,
              artist: widget.artistName,
              songs: [],
            );

        final artDir = audioSignal.albumArtDir.value;
        final artPath = album.songs.isNotEmpty
            ? SongTile.getArtPath(album.firstSongPath, artDir)
            : '';

        final isEmpty = album.songs.isEmpty;

        return Scaffold(
          backgroundColor: Colors.transparent,
          body: CustomScrollView(
            slivers: [
              DetailPageHeader(
                title: album.name,
                subtitle: album.artist,
                songs: album.songs,
                artPath: artPath,
                fallbackIcon: FontAwesomeIcons.compactDisc,
                actions: [
                  ViewToggleButton(isGrid: audioSignal.isAlbumDetailGridView),
                ],
              ),

              if (isEmpty)
                const EmptySliver(message: 'No tracks in this album')
              else if (audioSignal.isAlbumDetailGridView.value)
                StandardSliverGrid<Song>(
                  items: album.songs,
                  childAspectRatio: 0.8,
                  itemBuilder: (context, song, index) {
                    return SongGridCard(
                      song: song,
                      artPath: SongTile.getArtPath(song.path, artDir),
                      onTap: () =>
                          audioSignal.playSong(song, fromList: album.songs),
                    );
                  },
                )
              else
                SongListView(
                  songs: album.songs,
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