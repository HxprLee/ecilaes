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
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import '../../models/song.dart';
import '../../signals/audio_signal.dart';
import '../../theme/app_theme_tokens.dart';
import 'sliver_page_header.dart';

/// The standard detail-screen header: 120x120 leading art, title,
/// subtitle, and the Play + Shuffle action row.
///
/// Wraps a [SliverPageHeader] so it can be placed directly inside the
/// detail screen's `CustomScrollView(slivers: [...])` list.
///
/// Replaces the duplicated `SliverPageHeader + Container(120x120 +
/// BoxShadow + FileImage/NetworkImage) + ElevatedButton(Play) +
/// OutlinedButton(Shuffle)` pattern across six screens.
class DetailPageHeader extends StatelessWidget {
  /// Page title (e.g. album name, playlist name).
  final String title;

  /// Page subtitle (e.g. artist name, "12 songs • 3 albums").
  final String? subtitle;

  /// Songs that will be played in order when "Play" is pressed.
  final List<Song> songs;

  /// When true the Play/Shuffle buttons render with a circular shape
  /// (used by YT detail screens). Defaults to the stadium shape.
  final bool isCircular;

  /// Header "leading" widget override. If null, a 120x120 hero art
  /// is rendered from the resolved [artPath] / [artNetworkUrl].
  final Widget? leading;

  /// Local file path for the hero art. Mutually exclusive with
  /// [leading].
  final String? artPath;

  /// Network URL for the hero art. Used when [artPath] is empty/missing.
  final String? artNetworkUrl;

  /// Fallback icon when no art is available.
  final FaIconData fallbackIcon;

  /// When true the leading art is rendered as a circle (artist view).
  final bool circularLeading;

  /// List of icon-button widgets shown in the header's `actions` slot
  /// (e.g. grid/list toggle, overflow menu).
  final List<Widget>? actions;

  /// List of icon-button widgets shown in the header's `topActions`
  /// slot (e.g. popup menu).
  final List<Widget>? topActions;

  /// Optional `maxWidth` forwarded to the inner [SliverPageHeader].
  final double? maxWidth;

  /// Optional `pinned` forwarded to the inner [SliverPageHeader].
  final bool pinned;

  const DetailPageHeader({
    super.key,
    required this.title,
    this.subtitle,
    required this.songs,
    this.isCircular = false,
    this.leading,
    this.artPath,
    this.artNetworkUrl,
    this.fallbackIcon = FontAwesomeIcons.music,
    this.circularLeading = false,
    this.actions,
    this.topActions,
    this.maxWidth,
    this.pinned = false,
  });

  @override
  Widget build(BuildContext context) {
    return SliverPageHeader(
      title: title,
      subtitle: subtitle,
      maxWidth: maxWidth,
      pinned: pinned,
      actions: actions,
      topActions: topActions,
      leading: leading ?? _buildLeading(context),
      underTextActions: [
        PlayShuffleActionsInline(
          songs: songs,
          isCircular: isCircular,
        ),
      ],
    );
  }

  Widget _buildLeading(BuildContext context) {
    final shape = circularLeading ? BoxShape.circle : BoxShape.rectangle;
    final radius = circularLeading
        ? const BorderRadius.all(Radius.circular(60))
        : BorderRadius.circular(12);

    ImageProvider? image;
    if (artPath != null && artPath!.isNotEmpty) {
      final file = File(artPath!);
      if (file.existsSync()) {
        image = ResizeImage(FileImage(file), width: 240);
      }
    }
    if (image == null && artNetworkUrl != null && artNetworkUrl!.isNotEmpty) {
      image = NetworkImage(artNetworkUrl!);
    }

    return Container(
      width: 120,
      height: 120,
      decoration: BoxDecoration(
        shape: shape,
        borderRadius: circularLeading ? null : radius,
        color: context.placeholderBg(),
        image: image != null
            ? DecorationImage(image: image, fit: BoxFit.cover)
            : null,
        boxShadow: [
          BoxShadow(
            color: context.blackOf(0.35),
            blurRadius: circularLeading ? 20 : 24,
            offset: Offset(0, circularLeading ? 10 : 12),
          ),
        ],
      ),
      child: image == null
          ? Center(
              child: FaIcon(
                fallbackIcon,
                size: 48,
                color: context.disabledIcon(0.5),
              ),
            )
          : null,
    );
  }
}

/// Inline play + shuffle buttons sized for a [DetailPageHeader].
/// Re-exports [PlayShuffleActions]'s body without the wrapping `Row`.
class PlayShuffleActionsInline extends StatelessWidget {
  final List<Song> songs;
  final Song? shuffleStart;
  final bool isCircular;

  const PlayShuffleActionsInline({
    super.key,
    required this.songs,
    this.shuffleStart,
    this.isCircular = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final shape = isCircular
        ? const CircleBorder()
        : const StadiumBorder();

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ElevatedButton.icon(
          onPressed: songs.isEmpty
              ? null
              : () => audioSignal.playSong(
                    songs.first,
                    fromList: songs,
                  ),
          icon: const FaIcon(FontAwesomeIcons.play, size: 16),
          label: const Text('Play'),
          style: ElevatedButton.styleFrom(
            backgroundColor: cs.secondary,
            foregroundColor: cs.onSecondary,
            padding: const EdgeInsets.symmetric(
              horizontal: 24,
              vertical: 12,
            ),
            shape: shape,
          ),
        ),
        const SizedBox(width: 12),
        OutlinedButton.icon(
          onPressed: songs.isEmpty
              ? null
              : () => audioSignal.playShuffledFromList(
                    songs,
                    start: shuffleStart,
                  ),
          icon: const FaIcon(FontAwesomeIcons.shuffle, size: 16),
          label: const Text('Shuffle'),
          style: OutlinedButton.styleFrom(
            side: BorderSide(
              color: cs.secondary.withValues(alpha: 0.2),
            ),
            foregroundColor: cs.secondary,
            padding: const EdgeInsets.symmetric(
              horizontal: 24,
              vertical: 12,
            ),
            shape: shape,
          ),
        ),
      ],
    );
  }
}

/// Mixin for stateful detail screens that want a single-liner
/// `audioSignal.headerArtCover` lifecycle.
///
/// Usage:
///
/// ```dart
/// class _AlbumDetailScreenState extends State<AlbumDetailScreen>
///     with DetailHeaderArtBinding<AlbumDetailScreen> {
///   @override
///   String? get headerArtCoverPath => album.songs.isNotEmpty
///       ? album.songs.first.path
///       : null;
///   ...
/// }
/// ```
///
/// The mixin handles `addPostFrameCallback` and disposal.
mixin DetailHeaderArtBinding<T extends StatefulWidget> on State<T> {
  /// Path or URL of the art to push into `audioSignal.headerArtCover`.
  String? get headerArtCoverPath;

  /// Whether the path is a network URL (controls
  /// `audioSignal.headerArtCoverIsNetwork`).
  bool get headerArtCoverIsNetwork => false;

  /// Title to push into `audioSignal.headerPageTitle`.
  String? get headerPageTitle;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      audioSignal.headerArtCover.value = headerArtCoverPath;
      audioSignal.headerArtCoverIsNetwork.value = headerArtCoverIsNetwork;
      audioSignal.headerPageTitle.value = headerPageTitle;
    });
  }

  @override
  void dispose() {
    audioSignal.headerArtCover.value = null;
    audioSignal.headerArtCoverIsNetwork.value = false;
    audioSignal.headerPageTitle.value = null;
    super.dispose();
  }
}