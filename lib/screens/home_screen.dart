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
import 'package:signals/signals_flutter.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import '../router/routes.dart';
import '../signals/audio_signal.dart';
import '../models/song.dart';
import '../models/song_extensions.dart';
import '../services/song_cache.dart';
import '../widgets/components/sliver_page_header.dart';
import '../widgets/components/horizontal_card_row.dart';
import '../widgets/components/image_card.dart';
import '../widgets/components/quick_access_card.dart';
import '../widgets/components/section_title_row.dart';
import '../utils/navigation.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(builder: (context) {
      final recentAdded = audioSignal.recentlyAdded.value;
      final recentPlayed = audioSignal.recentlyPlayed.value;
      final artDir = audioSignal.albumArtDir.value;

      return Scaffold(
        backgroundColor: Colors.transparent,
        body: CustomScrollView(
          slivers: [
            const SliverPageHeader(title: 'Home'),

            // Quick Access Row
            SliverToBoxAdapter(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Row(
                  children: [
                    QuickAccessCard(
                      title: 'Favorites',
                      icon: FontAwesomeIcons.solidHeart,
                      onTap: () => navigatePush(
                        context,
                        '${AppRoutes.playlists}/favorites',
                      ),
                    ),
                    const SizedBox(width: 8),
                    QuickAccessCard(
                      title: 'Recently played',
                      icon: FontAwesomeIcons.clockRotateLeft,
                      onTap: () => navigateTab(
                        context,
                        AppRoutes.recentlyPlayed,
                      ),
                    ),
                    const SizedBox(width: 8),
                    QuickAccessCard(
                      title: 'Recently added',
                      icon: FontAwesomeIcons.bolt,
                      onTap: () => navigateTab(
                        context,
                        AppRoutes.recentlyAdded,
                      ),
                    ),
                    const SizedBox(width: 8),
                    QuickAccessCard(
                      title: 'Most played',
                      icon: FontAwesomeIcons.rotateLeft,
                      onTap: () => navigateTab(context, AppRoutes.mostPlayed),
                    ),
                    const SizedBox(width: 8),
                    QuickAccessCard(
                      title: 'Playlists',
                      icon: FontAwesomeIcons.list,
                      onTap: () => navigateTab(context, AppRoutes.playlists),
                    ),
                    const SizedBox(width: 8),
                    QuickAccessCard(
                      title: 'Shuffle',
                      icon: FontAwesomeIcons.shuffle,
                      onTap: () => audioSignal.toggleShuffle(),
                    ),
                    const SizedBox(width: 8),
                    QuickAccessCard(
                      title: 'Add',
                      icon: FontAwesomeIcons.plus,
                      onTap: () => navigateTab(context, AppRoutes.settingsLibrary),
                    ),
                  ],
                ),
              ),
            ),

            // Recently Added
            SliverToBoxAdapter(
              child: SectionTitleRow(
                title: 'Recently added',
                onChevronTap: () => navigateTab(
                  context,
                  AppRoutes.recentlyAdded,
                ),
              ),
            ),
            HorizontalCardRow<Song>(
              items: recentAdded,
              height: 130,
              separatorWidth: 12,
              itemBuilder: (context, song) {
                final artPath = _artPathFor(song, artDir);
                return ImageCard.landscape(
                  title: song.title,
                  subtitle: song.artist,
                  localImagePath: artPath.isNotEmpty ? artPath : null,
                  onTap: () => audioSignal.playSong(song),
                );
              },
            ),

            // Recently Played
            SliverToBoxAdapter(
              child: SectionTitleRow(
                title: 'Recently played',
                onChevronTap: () => navigateTab(
                  context,
                  AppRoutes.recentlyPlayed,
                ),
              ),
            ),
            HorizontalCardRow<Song>(
              items: recentPlayed,
              itemBuilder: (context, song) {
                return ImageCard.square(
                  title: song.title,
                  subtitle: song.artist,
                  localImagePath: _artPathFor(song, artDir),
                  onTap: () => audioSignal.playSong(song),
                );
              },
            ),

            // Bottom spacing
            SliverToBoxAdapter(
              child: SizedBox(height: audioSignal.reservedHeight.value),
            ),
          ],
        ),
      );
    });
  }

  static String _artPathFor(Song song, String? artDir) {
    if (artDir == null) return '';
    if (song.isYt) {
      // YT songs use ImageCard.square's imageUrl, not localImagePath.
      return '';
    }
    return '$artDir/${SongCache.artFileName(song.path)}';
  }
}
