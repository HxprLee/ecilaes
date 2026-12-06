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
import '../../theme/app_theme_tokens.dart';

/// A leading-thumbnail widget for list tiles, albums, artists, and
/// playlists. Renders a local file image when [imagePath] exists on
/// disk, otherwise a network image from [networkUrl], otherwise a
/// centered fallback [FaIcon] on `placeholderBg()`.
///
/// Replaces the inline `Container(width: 48, height: 48,
/// decoration: BoxDecoration(...))` pattern duplicated in eight screens.
class ThumbnailTile extends StatelessWidget {
  /// Local file path. If the file exists it is used as the source.
  final String? imagePath;

  /// Network URL used when [imagePath] is null/empty/missing.
  final String? networkUrl;

  /// Fallback icon when neither source is available.
  final FaIconData fallbackIcon;

  /// Size in logical pixels (width and height).
  final double size;

  /// Corner radius. Use `size/2` for a circular shape.
  final double borderRadius;

  /// Icon size relative to [size]. Defaults to `size * 0.4`.
  final double? iconSize;

  /// Optional foreground color override for the fallback icon.
  final Color? iconColor;

  const ThumbnailTile({
    super.key,
    this.imagePath,
    this.networkUrl,
    this.fallbackIcon = FontAwesomeIcons.music,
    this.size = 48,
    this.borderRadius = 8,
    this.iconSize,
    this.iconColor,
  });

  /// Circular variant — convenient for artist portraits.
  factory ThumbnailTile.circular({
    Key? key,
    String? imagePath,
    String? networkUrl,
    FaIconData fallbackIcon = FontAwesomeIcons.user,
    double size = 48,
    Color? iconColor,
  }) {
    return ThumbnailTile(
      key: key,
      imagePath: imagePath,
      networkUrl: networkUrl,
      fallbackIcon: fallbackIcon,
      size: size,
      borderRadius: size / 2,
      iconColor: iconColor,
    );
  }

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(borderRadius);
    final effectiveIconSize = iconSize ?? size * 0.4;
    final placeholderIconColor = iconColor ?? context.placeholderIcon();

    if (imagePath != null && imagePath!.isNotEmpty) {
      final file = File(imagePath!);
      if (file.existsSync()) {
        return _image(ResizeImage(FileImage(file), width: size.round()), radius);
      }
    }

    if (networkUrl != null && networkUrl!.isNotEmpty) {
      return _image(
        ResizeImage(NetworkImage(networkUrl!), width: size.round()),
        radius,
      );
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: context.placeholderBg(),
        borderRadius: radius,
      ),
      child: Center(
        child: FaIcon(
          fallbackIcon,
          size: effectiveIconSize,
          color: placeholderIconColor,
        ),
      ),
    );
  }

  Widget _image(ImageProvider provider, BorderRadius radius) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: radius,
        image: DecorationImage(image: provider, fit: BoxFit.cover),
      ),
    );
  }
}