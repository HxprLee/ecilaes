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
import '../../../models/library_models.dart';
import '../../../models/playlist.dart';
import '../../../models/song.dart';
import '../../../router/routes.dart';
import '../../../signals/search_signal.dart';
import '../../../utils/navigation.dart';
import '../../../widgets/components/song_tile.dart';
import '../../../widgets/components/standard_sliver_list.dart';
import '../../../widgets/components/thumbnail_tile.dart';
import '../../../widgets/components/tile_constants.dart';
import '../../../theme/app_theme_tokens.dart';

class LocalResultsTab extends StatelessWidget {
  final LocalSearchFilter filter;
  final List<Song> songs;
  final bool isSearching;
  final String query;
  final String? artDirPath;

  const LocalResultsTab({
    super.key,
    required this.filter,
    required this.songs,
    required this.isSearching,
    required this.query,
    required this.artDirPath,
  });

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(builder: (context) {
      switch (filter) {
        case LocalSearchFilter.songs:
          return CustomScrollView(
            slivers: [
              StandardSliverList<Song>(
                items: songs,
                isLoading: false,
                emptyMessage: isSearching
                    ? 'No local songs found'
                    : 'Start typing to search',
                itemBuilder: (context, song, index) => SongTile(
                  song: song,
                  artDirPath: artDirPath,
                  trailing: Text(
                    song.duration == null || song.duration == Duration.zero
                        ? '--:--'
                        : '${song.duration!.inMinutes}:${song.duration!.inSeconds.remainder(60).toString().padLeft(2, '0')}',
                    style: TextStyle(
                      color: context.mutedText(),
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ],
          );
        case LocalSearchFilter.playlists:
          return LocalResultsList<Playlist>(
            items: searchSignal.localSearchPlaylists.value,
            isSearching: isSearching,
            emptyMessage: 'No playlists found',
            titleBuilder: (p) => p.name,
            subtitleBuilder: (p) => '${p.songPaths.length} songs',
            icon: FontAwesomeIcons.list,
            onTap: (p) => navigatePush(
              context,
              '${AppRoutes.playlists}/${p.id}',
            ),
          );
        case LocalSearchFilter.albums:
          return LocalResultsList<Album>(
            items: searchSignal.localSearchAlbums.value,
            isSearching: isSearching,
            emptyMessage: 'No albums found',
            titleBuilder: (a) => a.name,
            subtitleBuilder: (a) => '${a.artist} · ${a.songCount} songs',
            icon: FontAwesomeIcons.recordVinyl,
            onTap: (a) => navigatePush(
              context,
              '/albums/${Uri.encodeComponent(a.artist)}/${Uri.encodeComponent(a.name)}',
            ),
          );
        case LocalSearchFilter.artists:
          return LocalResultsList<Artist>(
            items: searchSignal.localSearchArtists.value,
            isSearching: isSearching,
            emptyMessage: 'No artists found',
            titleBuilder: (a) => a.name,
            subtitleBuilder: (a) => '${a.songCount} songs',
            icon: FontAwesomeIcons.userGroup,
            circularLeading: true,
            onTap: (a) => navigatePush(
              context,
              '/artists/${Uri.encodeComponent(a.name)}',
            ),
          );
        case LocalSearchFilter.folders:
          return LocalResultsList<String>(
            items: searchSignal.localSearchFolders.value,
            isSearching: isSearching,
            emptyMessage: 'No folders found',
            titleBuilder: (s) => s.split('/').last,
            subtitleBuilder: (s) => s,
            icon: FontAwesomeIcons.folder,
            onTap: (s) => navigatePush(context, AppRoutes.explorer),
          );
      }
    });
  }
}

/// Generic local-search results list shared by playlists, albums,
/// artists, and folders. Replaces the four duplicated
/// `_LocalXList` widgets that previously lived here.
class LocalResultsList<T> extends StatelessWidget {
  final List<T> items;
  final bool isSearching;
  final String emptyMessage;
  final String Function(T) titleBuilder;
  final String Function(T) subtitleBuilder;
  final FaIconData icon;
  final bool circularLeading;
  final void Function(T) onTap;

  const LocalResultsList({
    super.key,
    required this.items,
    required this.isSearching,
    required this.emptyMessage,
    required this.titleBuilder,
    required this.subtitleBuilder,
    required this.icon,
    required this.onTap,
    this.circularLeading = false,
  });

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      slivers: [
        StandardSliverList<T>(
          items: items,
          emptyMessage: isSearching ? emptyMessage : 'Start typing to search',
          itemBuilder: (context, item, index) {
            return ListTile(
              contentPadding: TileConstants.tileContentPadding,
              leading: circularLeading
                  ? ThumbnailTile.circular(
                      fallbackIcon: icon,
                      size: TileConstants.tileLeadingSize,
                    )
                  : ThumbnailTile(
                      fallbackIcon: icon,
                      borderRadius: 4,
                    ),
              title: Text(
                titleBuilder(item),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.colorScheme.secondary,
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
              subtitle: Text(
                subtitleBuilder(item),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.subtitleText(),
                  fontSize: 12,
                ),
              ),
              onTap: () => onTap(item),
            );
          },
        ),
      ],
    );
  }
}