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
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:signals/signals_flutter.dart';
import '../models/playlist.dart';
import '../router/routes.dart';
import '../models/song.dart';
import '../signals/audio_signal.dart';
import '../utils/navigation.dart';
import '../widgets/components/delete_confirm_dialog.dart';
import '../widgets/components/detail_page_header.dart';
import '../widgets/components/sliver_page_header.dart';
import '../widgets/components/playlist_cover.dart';
import '../widgets/song_actions_sheet.dart';
import '../widgets/components/song_list_view.dart';
import '../widgets/components/standard_sliver_grid.dart';
import '../widgets/components/song_grid_card.dart';
import '../widgets/components/song_tile.dart';
import '../widgets/components/view_toggle_button.dart';
import '../theme/app_theme_tokens.dart';

class PlaylistScreen extends StatefulWidget {
  final Playlist playlist;

  const PlaylistScreen({super.key, required this.playlist});

  @override
  State<PlaylistScreen> createState() => _PlaylistScreenState();
}

class _PlaylistScreenState extends State<PlaylistScreen>
    with DetailHeaderArtBinding<PlaylistScreen> {
  @override
  String? get headerArtCoverPath => widget.playlist.imagePath;

  @override
  String? get headerPageTitle => widget.playlist.name;

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(
      builder: (context) {
        final playlists = audioSignal.playlists.value;
        final playlistMap = {for (final p in playlists) p.id: p};
        final currentPlaylist = playlistMap[widget.playlist.id] ?? widget.playlist;

        final allSongs = audioSignal.allSongs.value;
        final songMap = {for (final s in allSongs) s.path: s};
        final songsList = currentPlaylist.songPaths
            .map((path) => songMap[path] ?? Song.fromPath(path))
            .toList();

        final artDir = audioSignal.albumArtDir.value;
        final isGrid = audioSignal.isPlaylistDetailGridView.value;
        final screenWidth = MediaQuery.sizeOf(context).width;
        final isSmallScreen = screenWidth < 600;

        final moreOptionsMenu = PopupMenuButton<String>(
          onSelected: (value) async {
            if (value == 'change_cover') {
              const typeGroup = XTypeGroup(
                label: 'images',
                extensions: <String>['jpg', 'jpeg', 'png'],
              );
              final file = await openFile(
                acceptedTypeGroups: <XTypeGroup>[typeGroup],
              );
              if (file != null) {
                await audioSignal.setPlaylistCover(
                  currentPlaylist.id,
                  file.path,
                );
              }
            } else if (value == 'delete') {
              await DeleteConfirmDialog.show(
                context: context,
                title: 'Delete Playlist',
                message:
                    'Are you sure you want to delete "${currentPlaylist.name}"?',
                onConfirm: () {
                  navigateTab(context, AppRoutes.playlists);
                  audioSignal.deletePlaylist(currentPlaylist.id);
                },
              );
            }
          },
          itemBuilder: (context) => [
            const PopupMenuItem(
              value: 'change_cover',
              child: Row(
                children: [
                  Icon(Icons.image_outlined, size: 20),
                  SizedBox(width: 12),
                  Text('Change Cover'),
                ],
              ),
            ),
            if (currentPlaylist.id != 'favorites')
              const PopupMenuItem(
                value: 'delete',
                child: Row(
                  children: [
                    Icon(Icons.delete_outline, color: Colors.red, size: 20),
                    SizedBox(width: 12),
                    Text(
                      'Delete Playlist',
                      style: TextStyle(color: Colors.red),
                    ),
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
              SliverPageHeader(
                title: currentPlaylist.name,
                subtitle: '${songsList.length} songs',
                actions: [
                  ViewToggleButton(
                      isGrid: audioSignal.isPlaylistDetailGridView),
                ],
                leading: PlaylistCover(
                  playlist: currentPlaylist,
                  width: 120,
                  height: 120,
                  borderRadius: 12,
                ),
                topActions: isSmallScreen ? [moreOptionsMenu] : null,
                underTextActions: [
                  ElevatedButton.icon(
                    onPressed: () =>
                        audioSignal.playPlaylist(currentPlaylist),
                    icon: const FaIcon(FontAwesomeIcons.play, size: 14),
                    label: const Text('Play'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: context.colorScheme.secondary,
                      foregroundColor: context.colorScheme.onSecondary,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 8,
                      ),
                      shape: const StadiumBorder(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: () => audioSignal.playPlaylist(
                      currentPlaylist,
                      shuffle: true,
                    ),
                    style: OutlinedButton.styleFrom(
                      shape: const CircleBorder(),
                      padding: const EdgeInsets.all(12),
                      side: BorderSide(
                        color: context.accentBorder(0.3),
                      ),
                    ),
                    child: FaIcon(
                      FontAwesomeIcons.shuffle,
                      size: 14,
                      color: context.colorScheme.secondary,
                    ),
                  ),
                ],
                backgroundImage: currentPlaylist.imagePath != null
                    ? FileImage(File(currentPlaylist.imagePath!))
                    : null,
              ),

              if (isGrid)
                StandardSliverGrid<Song>(
                  items: songsList,
                  childAspectRatio: 0.8,
                  itemBuilder: (context, song, index) {
                    return SongGridCard(
                      song: song,
                      artPath: SongTile.getArtPath(song.path, artDir),
                      onTap: () =>
                          audioSignal.playSong(song, fromList: songsList),
                    );
                  },
                )
              else
                SongListView(
                  songs: songsList,
                  showIndex: false,
                  trailingBuilder: (context, song, index) {
                    return IconButton(
                      onPressed: () {
                        showSongMoreActionsSheet(
                          context: context,
                          song: song,
                          playlistId: currentPlaylist.id,
                        );
                      },
                      icon: FaIcon(
                        FontAwesomeIcons.ellipsisVertical,
                        color: context.mutedText(),
                        size: 16,
                      ),
                    );
                  },
                  emptyMessage: 'This playlist is empty',
                  playlistId: currentPlaylist.id,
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