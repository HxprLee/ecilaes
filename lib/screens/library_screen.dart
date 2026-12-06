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
import '../signals/settings_signal.dart';
import '../utils/navigation.dart';
import '../widgets/components/sliver_page_header.dart';
import '../theme/app_theme_tokens.dart';

class LibraryScreen extends StatelessWidget {
  const LibraryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(builder: (context) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: CustomScrollView(
          slivers: [
            const SliverPageHeader(title: 'Library', subtitle: 'Local library'),

            _CategoryGrid(
              items: [
                _CategoryItem('Favorites', FontAwesomeIcons.solidHeart,
                    () => navigatePush(
                          context,
                          '${AppRoutes.playlists}/favorites',
                        )),
                _CategoryItem('Most Played', FontAwesomeIcons.fireFlameCurved,
                    () => navigatePush(context, AppRoutes.mostPlayed)),
                _CategoryItem('Recently Played',
                    FontAwesomeIcons.clockRotateLeft,
                    () => navigatePush(context, AppRoutes.recentlyPlayed)),
                _CategoryItem('Albums', FontAwesomeIcons.compactDisc,
                    () => navigatePush(context, AppRoutes.albums)),
                _CategoryItem('Songs', FontAwesomeIcons.music,
                    () => navigatePush(context, AppRoutes.songs)),
                _CategoryItem('Playlists', FontAwesomeIcons.list,
                    () => navigatePush(context, AppRoutes.playlists)),
                _CategoryItem('Artists', FontAwesomeIcons.user,
                    () => navigatePush(context, AppRoutes.artists)),
                _CategoryItem('Downloaded', FontAwesomeIcons.circleCheck,
                    () => navigatePush(context, AppRoutes.explorer)),
                _CategoryItem('Folders', FontAwesomeIcons.solidFolder,
                    () => navigatePush(context, AppRoutes.explorer)),
              ],
            ),

            const SliverToBoxAdapter(child: SizedBox(height: 32)),

            const SliverPageHeader(
              title: 'YouTube Music',
              subtitle: 'Saved from YouTube',
            ),

            SignalBuilder(builder: (context) {
              final hasCookie = settingsSignal.ytAuthCookie.value != null &&
                  settingsSignal.ytAuthCookie.value!.isNotEmpty;

              if (!hasCookie) {
                return SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 32,
                    ),
                    child: Center(
                      child: Column(
                        children: [
                          FaIcon(
                            FontAwesomeIcons.youtube,
                            size: 48,
                            color: context.onSurfaceOf(0.3),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'Connect your account in Settings to access your YouTube Music library.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: context.textSecondary(),
                            ),
                          ),
                          const SizedBox(height: 16),
                          FilledButton(
                            onPressed: () => navigateTab(
                              context,
                              AppRoutes.library,
                            ),
                            child: const Text('Go to Settings'),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }

              return _CategoryGrid(
                items: [
                  _CategoryItem(
                    'Liked Songs',
                    FontAwesomeIcons.solidThumbsUp,
                    () => navigatePush(context, AppRoutes.ytPlaylistLM),
                  ),
                  _CategoryItem(
                    'Playlists',
                    FontAwesomeIcons.list,
                    () => navigatePush(context, AppRoutes.ytLibraryPlaylists),
                  ),
                  _CategoryItem('Albums', FontAwesomeIcons.compactDisc,
                      () => navigatePush(context, AppRoutes.ytLibraryAlbums)),
                  _CategoryItem('Artists', FontAwesomeIcons.user,
                      () => navigatePush(context, AppRoutes.ytLibraryArtists)),
                ],
              );
            }),

            SliverToBoxAdapter(
              child: SizedBox(height: audioSignal.reservedHeight.value),
            ),
          ],
        ),
      );
    });
  }
}

class _CategoryItem {
  final String title;
  final FaIconData icon;
  final VoidCallback onTap;

  const _CategoryItem(this.title, this.icon, this.onTap);
}

class _CategoryGrid extends StatelessWidget {
  final List<_CategoryItem> items;

  const _CategoryGrid({required this.items});

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      sliver: SliverGrid(
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 200,
          mainAxisSpacing: 24,
          crossAxisSpacing: 24,
          childAspectRatio: 0.85,
        ),
        delegate: SliverChildListDelegate(
          items.map((item) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: InkWell(
                    onTap: item.onTap,
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      decoration: BoxDecoration(
                        color: context.placeholderBg(),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: context.accentBorder(0.15)),
                      ),
                      child: Center(
                        child: FaIcon(
                          item.icon,
                          color: context.colorScheme.secondary,
                          size: 48,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  item.title,
                  style: TextStyle(
                    color: context.textSecondary(),
                    fontSize: 14,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ],
            );
          }).toList(),
        ),
      ),
    );
  }
}