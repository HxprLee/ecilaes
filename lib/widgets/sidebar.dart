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

import 'dart:ui';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:go_router/go_router.dart';
import 'package:signals/signals_flutter.dart';
import '../signals/audio_signal.dart';
import '../signals/settings_signal.dart';
import '../router/routes.dart';
import '../utils/navigation.dart';
import '../theme/app_theme_tokens.dart';
import '../services/streaming/provider_registry.dart';
import '../models/playlist.dart';
import 'components/playlist_cover.dart';
import 'dialogs/manage_sidebar_playlists_dialog.dart';
import 'dart:io';

class Sidebar extends StatefulWidget {
  final bool isCollapsed;
  final VoidCallback onToggle;
  final bool isDrawer;

  const Sidebar({
    super.key,
    required this.isCollapsed,
    required this.onToggle,
    this.isDrawer = false,
  });

  @override
  State<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends State<Sidebar> with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    if (!widget.isCollapsed) {
      _controller.value = 1.0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Maps provider [iconName] strings (from StreamingDatasource) to FontAwesome icons.
  FaIconData _providerIcon(String iconName) {
    switch (iconName) {
      case 'youtube':
        return FontAwesomeIcons.youtube;
      default:
        return FontAwesomeIcons.music;
    }
  }

  @override
  void didUpdateWidget(Sidebar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isCollapsed != oldWidget.isCollapsed) {
      if (widget.isCollapsed) {
        _controller.reverse();
      } else {
        _controller.forward();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final location = GoRouterState.of(context).uri.toString();
    final isSettings = location.startsWith('/settings');

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final value = _controller.value;
        final expandedWidth = lerpDouble(70.0, 250.0, value)!;

        return Container(
          margin: widget.isDrawer
              ? const EdgeInsets.all(12)
              : const EdgeInsets.all(8),
          child: SafeArea(
            child: ClipRRect(
              borderRadius: widget.isDrawer
                  ? BorderRadius.circular(8)
                  : BorderRadius.circular(6),
              child: RepaintBoundary(
                child: BackdropFilter(
                  filter: settingsSignal.enableGlobalBlur.value
                      ? ImageFilter.blur(sigmaX: 20, sigmaY: 20)
                      : ImageFilter.blur(sigmaX: 0, sigmaY: 0),
                  child: Container(
                    width: expandedWidth,
                    decoration: BoxDecoration(
                      color: context.tokens.sidebarBackground.withValues(
                        alpha: settingsSignal.enableGlobalBlur.value
                            ? 0.67
                            : 1.0,
                      ),
                      border: Border.all(color: context.accentBorder(0.15)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 16),
                        // Menu Toggle (hide on mobile drawer)
                        if (!widget.isDrawer)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.start,
                              children: [
                                Tooltip(
                                  message: value < 0.5
                                      ? (widget.isCollapsed
                                            ? 'Expand Sidebar'
                                            : 'Collapse Sidebar')
                                      : '',
                                  child: InkWell(
                                    onTap: widget.onToggle,
                                    borderRadius: BorderRadius.circular(8),
                                    child: SizedBox(
                                      width: 52,
                                      height: 48,
                                      child: Center(
                                        child: SvgPicture.asset(
                                          'assets/app_icon.svg',
                                          width: 24,
                                          height: 24,
                                          colorFilter: ColorFilter.mode(
                                            Theme.of(
                                              context,
                                            ).colorScheme.secondary,
                                            BlendMode.srcIn,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                if (value > 0.05)
                                  Expanded(
                                    child: Opacity(
                                      opacity: value,
                                      child: Transform.translate(
                                        offset: Offset(
                                          lerpDouble(-20, 0, value)!,
                                          0,
                                        ),
                                        child: Padding(
                                          padding: const EdgeInsets.only(
                                            left: 12,
                                          ),
                                          child: Text(
                                            'ecilaes',
                                            style: TextStyle(
                                              fontSize: 22,
                                              fontWeight: FontWeight.bold,
                                              color: Theme.of(
                                                context,
                                              ).colorScheme.secondary,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.fade,
                                            softWrap: false,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        if (!widget.isDrawer) const SizedBox(height: 10),

                        // Navigation Items
                        Expanded(
                          child: ScrollConfiguration(
                            behavior: ScrollConfiguration.of(
                              context,
                            ).copyWith(scrollbars: false),
                            child: SingleChildScrollView(
                              child: SignalBuilder(
                                builder: (context) {
                                  final pinnedItemsIds =
                                      settingsSignal.pinnedSidebarItems.value;
                                  final currentLocation = GoRouterState.of(
                                    context,
                                  ).uri.toString();

                                  final allAvailableItems = {
                                    'albums': {
                                      'icon': FontAwesomeIcons.compactDisc,
                                      'label': 'Albums',
                                      'onTap': () => navigateTab(
                                        context,
                                        AppRoutes.albums,
                                      ),
                                      'isSelected':
                                          currentLocation == '/albums',
                                    },
                                    'songs': {
                                      'icon': FontAwesomeIcons.music,
                                      'label': 'Songs',
                                      'onTap': () =>
                                          navigateTab(context, AppRoutes.songs),
                                      'isSelected': currentLocation == '/songs',
                                    },
                                    'playlists': {
                                      'icon': FontAwesomeIcons.list,
                                      'label': 'Playlists',
                                      'onTap': () => navigateTab(
                                        context,
                                        AppRoutes.playlists,
                                      ),
                                      'isSelected': currentLocation.startsWith(
                                        '/playlists',
                                      ),
                                    },
                                    'folders': {
                                      'icon': FontAwesomeIcons.solidFolder,
                                      'label': 'Folders',
                                      'onTap': () => navigateTab(
                                        context,
                                        AppRoutes.explorer,
                                      ),
                                      'isSelected': currentLocation.startsWith(
                                        '/explorer',
                                      ),
                                    },
                                    'artists': {
                                      'icon': FontAwesomeIcons.user,
                                      'label': 'Artists',
                                      'onTap': () => navigateTab(
                                        context,
                                        AppRoutes.artists,
                                      ),
                                      'isSelected':
                                          currentLocation == '/artists',
                                    },
                                    'downloaded': {
                                      'icon': FontAwesomeIcons.circleCheck,
                                      'label': 'Downloaded',
                                      'onTap': () {}, // Placeholder
                                      'isSelected':
                                          currentLocation == '/downloaded',
                                    },
                                  };

                                  final pinnedItems = pinnedItemsIds
                                      .where(
                                        (id) =>
                                            allAvailableItems.containsKey(id),
                                      )
                                      .map((id) => allAvailableItems[id]!)
                                      .toList();

                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      _buildNavItem(
                                        FontAwesomeIcons.solidHouse,
                                        'Home',
                                        value,
                                        isSelected: currentLocation == '/',
                                        onTap: () => navigateTab(
                                          context,
                                          AppRoutes.home,
                                        ),
                                      ),
                                      // Streaming provider tabs (catalog
                                      // providers only; an audio-only
                                      // provider has no tab).
                                      ...providerRegistry
                                          .catalogOf(settingsSignal
                                              .enabledStreamingProviders.value)
                                          .map((src) {
                                            final ds = providerRegistry
                                                .datasource(src);
                                            return _buildNavItem(
                                              _providerIcon(ds.iconName),
                                              ds.displayName,
                                              value,
                                              isSelected:
                                                  currentLocation ==
                                                  '/${src.name}',
                                              onTap: () => navigateTab(
                                                context,
                                                '/${src.name}',
                                              ),
                                            );
                                          }),
                                      _buildNavItem(
                                        FontAwesomeIcons.recordVinyl,
                                        'Library',
                                        value,
                                        isSelected: currentLocation.startsWith(
                                          '/library',
                                        ),
                                        onTap: () => navigateTab(
                                          context,
                                          AppRoutes.library,
                                        ),
                                      ),
                                      if (pinnedItems.isNotEmpty) ...[
                                        Divider(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurface
                                              .withValues(alpha: 0.1),
                                          height: 24,
                                        ),
                                        if (value > 0.5)
                                          _buildSectionTitle('Library', value),
                                      ],
                                      ...pinnedItems.map(
                                        (item) => _buildNavItem(
                                          item['icon'] as FaIconData,
                                          item['label'] as String,
                                          value,
                                          isSelected:
                                              item['isSelected'] as bool,
                                          onTap: item['onTap'] as VoidCallback?,
                                        ),
                                      ),
                                      Divider(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurface
                                            .withValues(alpha: 0.1),
                                        height: 24,
                                      ),
                                      if (value > 0.5)
                                        _buildSectionTitle(
                                          'Playlists',
                                          value,
                                          action: IconButton(
                                            icon: Icon(
                                              Icons.settings_outlined,
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onSurface
                                                  .withValues(alpha: 0.54),
                                              size: 16,
                                            ),
                                            onPressed: () =>
                                                _showManagePlaylistsDialog(
                                                  context,
                                                ),
                                            padding: EdgeInsets.zero,
                                            constraints: const BoxConstraints(),
                                          ),
                                        ),
                                      SignalBuilder(
                                        builder: (context) {
                                          final playlists =
                                              audioSignal.playlists.value;
                                          final pinnedIds = settingsSignal
                                              .pinnedPlaylistIds
                                              .value;

                                          if (pinnedIds.isEmpty) {
                                            return const SizedBox.shrink();
                                          }

                                          // Filter and sort pinned playlists
                                          final pinnedPlaylists = <Playlist>[];
                                          for (final id in pinnedIds) {
                                            try {
                                              final p = playlists.firstWhere(
                                                (p) => p.id == id,
                                              );
                                              pinnedPlaylists.add(p);
                                            } catch (_) {}
                                          }

                                          return Column(
                                            children: pinnedPlaylists.map((
                                              playlist,
                                            ) {
                                              final playlistPath =
                                                  '${AppRoutes.playlist}/${Uri.encodeComponent(playlist.id)}';
                                              return _buildNavItem(
                                                FontAwesomeIcons.list,
                                                playlist.name,
                                                value,
                                                isSelected: currentLocation
                                                    .startsWith(playlistPath),
                                                onTap: () => navigatePush(
                                                  context,
                                                  playlistPath,
                                                ),
                                                imagePath: playlist.imagePath,
                                              );
                                            }).toList(),
                                          );
                                        },
                                      ),
                                      const SizedBox(height: 100),
                                    ],
                                  );
                                },
                              ),
                            ),
                          ),
                        ),

                        // Settings at bottom (hide on mobile drawer)
                        _buildNavItem(
                          FontAwesomeIcons.gear,
                          'Settings',
                          value,
                          isSelected: isSettings,
                          onTap: () => navigateTab(context, AppRoutes.settings),
                        ),
                        const SizedBox(height: 12),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSectionTitle(String title, double value, {Widget? action}) {
    return Opacity(
      opacity: value,
      child: Transform.translate(
        offset: Offset(lerpDouble(-20, 0, value)!, 0),
        child: Padding(
          padding: const EdgeInsets.only(left: 12, right: 10, bottom: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: Theme.of(
                    context,
                  ).colorScheme.onSurface.withValues(alpha: 0.54),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              ?action,
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNavItem(
    FaIconData icon,
    String title,
    double value, {
    bool isSelected = false,
    VoidCallback? onTap,
    String? imagePath,
  }) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: isSelected
            ? Theme.of(context).colorScheme.secondary
            : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Tooltip(
        message: value < 0.5 ? title : '',
        child: InkWell(
          onTap: onTap ?? () {},
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.start,
              children: [
                SizedBox(
                  width: 24,
                  child: Center(
                    child: SignalBuilder(
                      builder: (context) {
                        final playlists = audioSignal.playlists.value;
                        final playlistMap = {
                          for (final p in playlists) p.name: p,
                        };
                        final playlist = playlistMap[title];

                        if (playlist != null) {
                          return PlaylistCover(
                            playlist: playlist,
                            width: 18,
                            height: 18,
                            borderRadius: 4,
                            iconColor: isSelected
                                ? Theme.of(context).colorScheme.onSecondary
                                : Theme.of(context).colorScheme.secondary,
                          );
                        }

                        return imagePath != null
                            ? ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: Image.file(
                                  File(imagePath),
                                  width: 18,
                                  height: 18,
                                  fit: BoxFit.cover,
                                ),
                              )
                            : FaIcon(
                                icon,
                                color: isSelected
                                    ? Theme.of(context).colorScheme.onSecondary
                                    : Theme.of(context).colorScheme.secondary,
                                size: 18,
                              );
                      },
                    ),
                  ),
                ),
                if (value > 0.05)
                  Expanded(
                    child: Opacity(
                      opacity: value,
                      child: Transform.translate(
                        offset: Offset(lerpDouble(-20, 0, value)!, 0),
                        child: Padding(
                          padding: const EdgeInsets.only(left: 16),
                          child: Text(
                            title,
                            style: TextStyle(
                              color: isSelected
                                  ? Theme.of(context).colorScheme.onSecondary
                                  : Theme.of(context).colorScheme.secondary
                                        .withValues(alpha: 0.6),
                              fontSize: 14,
                              fontWeight: FontWeight.w400,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.fade,
                            softWrap: false,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showManagePlaylistsDialog(BuildContext context) {
    ManageSidebarPlaylistsDialog.show(context);
  }
}
