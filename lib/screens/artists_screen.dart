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
import 'package:material_ui/material_ui.dart';
import 'package:signals/signals_flutter.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import '../signals/audio_signal.dart';
import '../models/library_models.dart';
import '../services/song_cache.dart';
import '../utils/navigation.dart';
import '../widgets/components/standard_sliver_list.dart';
import '../widgets/components/standard_sliver_grid.dart';
import '../widgets/components/sliver_page_header.dart';
import '../widgets/components/thumbnail_tile.dart';
import '../widgets/components/tile_constants.dart';
import '../widgets/components/view_toggle_button.dart';
import '../theme/app_theme_tokens.dart';

class ArtistsScreen extends StatelessWidget {
  const ArtistsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(builder: (context) {
      final artists = audioSignal.artists.value;
      final artDir = audioSignal.albumArtDir.value;
      final isGrid = audioSignal.isArtistsGridView.value;

      return Scaffold(
        backgroundColor: Colors.transparent,
        body: CustomScrollView(
          slivers: [
            SliverPageHeader(
              title: 'Artists',
              subtitle: '${artists.length} artists',
              actions: [
                ViewToggleButton(isGrid: audioSignal.isArtistsGridView),
              ],
            ),
            if (isGrid)
              StandardSliverGrid<Artist>(
                items: artists,
                childAspectRatio: 0.8,
                itemBuilder: (context, artist, index) {
                  String? picturePath = artist.picturePath;
                  if ((picturePath == null || !File(picturePath).existsSync()) &&
                      artist.songs.isNotEmpty) {
                    final fallback = artist.songs.first.path;
                    final p = '$artDir/${SongCache.artFileName(fallback)}';
                    if (File(p).existsSync()) {
                      picturePath = p;
                    }
                  }
                  return GestureDetector(
                    onTap: () => navigatePush(
                      context,
                      '/artists/${Uri.encodeComponent(artist.name)}',
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Center(
                            child: ThumbnailTile.circular(
                              imagePath: picturePath,
                              fallbackIcon: FontAwesomeIcons.user,
                              size: 120,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          artist.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: context.colorScheme.secondary,
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                          ),
                        ),
                        Text(
                          '${artist.songCount} songs',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: context.subtitleText(),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              )
            else
              StandardSliverList<Artist>(
                items: artists,
                emptyMessage: 'No artists found',
                itemBuilder: (context, artist, index) {
                  String? picturePath = artist.picturePath;
                  if ((picturePath == null || !File(picturePath).existsSync()) &&
                      artist.songs.isNotEmpty) {
                    final fallback = artist.songs.first.path;
                    final p = '$artDir/${SongCache.artFileName(fallback)}';
                    if (File(p).existsSync()) {
                      picturePath = p;
                    }
                  }
                  return ListTile(
                    contentPadding: TileConstants.tileContentPadding,
                    leading: ThumbnailTile.circular(
                      imagePath: picturePath,
                      fallbackIcon: FontAwesomeIcons.user,
                    ),
                    title: Text(
                      artist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.colorScheme.secondary,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    subtitle: Text(
                      '${artist.songCount} songs • ${artist.albums.length} albums',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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
                      '/artists/${Uri.encodeComponent(artist.name)}',
                    ),
                  );
                },
              ),
          ],
        ),
      );
    });
  }
}