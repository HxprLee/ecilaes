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
import '../utils/navigation.dart';
import '../widgets/components/sliver_page_header.dart';
import '../widgets/dialogs/playlist_dialogs.dart';
import '../widgets/components/playlist_cover.dart';
import '../widgets/components/standard_sliver_list.dart';
import '../widgets/components/standard_sliver_grid.dart';
import '../widgets/components/grid_card.dart';
import '../widgets/components/tile_constants.dart';
import '../widgets/components/view_toggle_button.dart';
import '../theme/app_theme_tokens.dart';
import '../models/playlist.dart';

class PlaylistsScreen extends StatelessWidget {
  const PlaylistsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(builder: (context) {
      final allPlaylists = audioSignal.playlists.value;
      final isGrid = audioSignal.isPlaylistsGridView.value;

      return Scaffold(
        backgroundColor: Colors.transparent,
        body: CustomScrollView(
          slivers: [
            SliverPageHeader(
              title: 'Playlists',
              subtitle: 'Your music collections',
              actions: [
                ViewToggleButton(isGrid: audioSignal.isPlaylistsGridView),
              ],
            ),

            if (isGrid)
              StandardSliverGrid<Playlist>(
                items: allPlaylists,
                leadingItems: [
                  GridCard(
                    title: 'Create Playlist',
                    image: PlaylistCover(
                      playlist: Playlist(
                        id: 'create',
                        name: 'Create Playlist',
                        songPaths: [],
                        createdAt: DateTime.now(),
                      ),
                      borderRadius: 12,
                      iconOverride: FontAwesomeIcons.plus,
                    ),
                    onTap: () => CreatePlaylistDialog.show(context),
                  ),
                ],
                itemBuilder: (context, playlist, index) {
                  return GridCard(
                    title: playlist.name,
                    subtitle: '${playlist.songPaths.length} songs',
                    image: PlaylistCover(
                      playlist: playlist,
                      borderRadius: 12,
                      iconOverride: playlist.id == 'favorites'
                          ? FontAwesomeIcons.solidHeart
                          : FontAwesomeIcons.list,
                    ),
                    onTap: () => navigatePush(
                      context,
                      '${AppRoutes.playlist}/${Uri.encodeComponent(playlist.id)}',
                    ),
                  );
                },
              )
            else
              StandardSliverList<Playlist>(
                items: allPlaylists,
                emptyMessage: 'No playlists found',
                leadingItems: [
                  ListTile(
                    contentPadding: TileConstants.tileContentPadding,
                    leading: PlaylistCover(
                      playlist: Playlist(
                        id: 'create',
                        name: 'Create Playlist',
                        songPaths: [],
                        createdAt: DateTime.now(),
                      ),
                      borderRadius: 8,
                      iconOverride: FontAwesomeIcons.plus,
                    ),
                    title: Text(
                      'Create Playlist',
                      style: TextStyle(
                        color: context.colorScheme.secondary,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    onTap: () => CreatePlaylistDialog.show(context),
                  ),
                ],
                itemBuilder: (context, playlist, index) {
                  return ListTile(
                    contentPadding: TileConstants.tileContentPadding,
                    leading: PlaylistCover(
                      playlist: playlist,
                      width: TileConstants.tileLeadingSize,
                      height: TileConstants.tileLeadingSize,
                      borderRadius: 8,
                      iconOverride: playlist.id == 'favorites'
                          ? FontAwesomeIcons.solidHeart
                          : FontAwesomeIcons.list,
                    ),
                    title: Text(
                      playlist.name,
                      style: TextStyle(
                        color: context.colorScheme.secondary,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    subtitle: Text(
                      '${playlist.songPaths.length} songs',
                      style: TextStyle(
                        color: context.subtitleText(),
                        fontSize: 12,
                      ),
                    ),
                    trailing: Icon(
                      Icons.chevron_right,
                      size: 20,
                      color: context.mutedText(),
                    ),
                    onTap: () => navigatePush(
                      context,
                      '${AppRoutes.playlist}/${Uri.encodeComponent(playlist.id)}',
                    ),
                  );
                },
              ),

            SliverToBoxAdapter(
              child: SizedBox(height: audioSignal.reservedHeight.value),
            ),
          ],
        ),
      );
    });
  }
}