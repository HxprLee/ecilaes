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

/// A reusable image-bearing card used in horizontal scrollers, search
/// carousels, and the home dashboard.
///
/// Supports two variants: [square] (album tiles, playlists, artists) and
/// [landscape] (recently added section with play icon overlay).
class ImageCard extends StatelessWidget {
  /// Card title (1-2 lines).
  final String title;

  /// Optional subtitle (single line).
  final String? subtitle;

  /// Network image URL. Used when [localImagePath] is null/missing.
  final String? imageUrl;

  /// Local file path. Used when the file exists.
  final String? localImagePath;

  /// Fallback icon shown when no image is available.
  final FaIconData fallbackIcon;

  /// Tap callback.
  final VoidCallback? onTap;

  /// Card width.
  final double width;

  /// Card height (total, including labels).
  final double height;

  /// Height of the artwork/image area. Defaults to [height].
  final double imageHeight;

  /// Corner radius.
  final double borderRadius;

  /// Whether the title is rendered with a stronger weight.
  final bool titleBold;

  /// Optional padding override around the card content.
  final EdgeInsets padding;

  /// Whether this card renders in landscape mode (play icon, overlay).
  final bool isLandscape;

  const ImageCard({
    super.key,
    required this.title,
    this.subtitle,
    this.imageUrl,
    this.localImagePath,
    this.fallbackIcon = FontAwesomeIcons.music,
    this.onTap,
    this.width = 160,
    this.height = 220,
    this.imageHeight = 220,
    this.borderRadius = 8,
    this.titleBold = true,
    this.padding = const EdgeInsets.all(0),
    this.isLandscape = false,
  });

  /// A 160×160 square card (e.g. album tiles).
  const ImageCard.square({
    super.key,
    required this.title,
    this.subtitle,
    this.imageUrl,
    this.localImagePath,
    this.fallbackIcon = FontAwesomeIcons.music,
    this.onTap,
    this.borderRadius = 8,
    this.titleBold = true,
  })  : width = 160,
        height = 192,
        imageHeight = 152,
        padding = const EdgeInsets.all(0),
        isLandscape = false;

  /// A 220×130 landscape card with play icon overlay and accent border.
  const ImageCard.landscape({
    super.key,
    required this.title,
    this.subtitle,
    this.imageUrl,
    this.localImagePath,
    this.fallbackIcon = FontAwesomeIcons.music,
    this.onTap,
    this.borderRadius = 8,
    this.titleBold = true,
  })  : width = 230,
        height = 130,
        imageHeight = 130,
        padding = const EdgeInsets.all(0),
        isLandscape = true;

  ImageProvider? _resolveImage() {
    if (localImagePath != null && localImagePath!.isNotEmpty) {
      final file = File(localImagePath!);
      if (file.existsSync()) {
        return ResizeImage(FileImage(file), width: 320);
      }
    }
    if (imageUrl != null && imageUrl!.isNotEmpty) {
      return ResizeImage(NetworkImage(imageUrl!), width: 320);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final image = _resolveImage();

    if (isLandscape) {
      return _LandscapeCardBuild(
        title: title,
        subtitle: subtitle,
        image: image,
        fallbackIcon: fallbackIcon,
        onTap: onTap,
        width: width,
        imageHeight: imageHeight,
        borderRadius: borderRadius,
      );
    }

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(borderRadius),
      child: Padding(
        padding: padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Use ClipRRect with fixed dimensions for a guaranteed perfect square,
            // instead of Expanded+AspectRatio which can stretch unpredictably in a Column.
            ClipRRect(
              borderRadius: BorderRadius.circular(borderRadius),
              child: SizedBox(
                width: width,
                height: imageHeight,
                child: image != null
                    ? Image(
                        image: image,
                        fit: BoxFit.cover,
                        width: width,
                        height: imageHeight,
                        errorBuilder: (context, error, stackTrace) => _FallbackBox(
                          fallbackIcon: fallbackIcon,
                          color: context.placeholderBg(),
                          iconColor: context.placeholderIcon(),
                        ),
                      )
                    : _FallbackBox(
                        fallbackIcon: fallbackIcon,
                        color: context.placeholderBg(),
                        iconColor: context.placeholderIcon(),
                      ),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: width,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: cs.secondary,
                  fontWeight: titleBold ? FontWeight.w600 : FontWeight.w500,
                  fontSize: 13,
                ),
              ),
            ),
            if (subtitle != null && subtitle!.isNotEmpty) ...[
              const SizedBox(height: 2),
              SizedBox(
                width: width,
                child: Text(
                  subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.subtitleText(),
                    fontSize: 11,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _LandscapeCardBuild extends StatelessWidget {
  final String title;
  final String? subtitle;
  final ImageProvider? image;
  final FaIconData fallbackIcon;
  final VoidCallback? onTap;
  final double width;
  final double imageHeight;
  final double borderRadius;

  const _LandscapeCardBuild({
    required this.title,
    required this.subtitle,
    required this.image,
    required this.fallbackIcon,
    required this.onTap,
    required this.width,
    required this.imageHeight,
    required this.borderRadius,
  });

  @override
  Widget build(BuildContext context) {
    final overlayColor = context.isMaterial3
        ? context.colorScheme.onSurface.withValues(alpha: 0.3)
        : context.blackOf(0.3);

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(borderRadius),
      child: Container(
        width: width,
        height: imageHeight,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(borderRadius),
          border: Border.all(color: context.accentBorder(0.15)),
          image: image != null
              ? DecorationImage(
                  image: image!,
                  fit: BoxFit.cover,
                  colorFilter: ColorFilter.mode(overlayColor, BlendMode.darken),
                )
              : null,
          color: context.placeholderBg(),
        ),
        child: Stack(
          alignment: Alignment.topLeft,
          children: [
            Positioned(
              top: 18,
              left: 18,
              child: FaIcon(
                FontAwesomeIcons.play,
                color: context.colorScheme.secondary,
                size: 22,
              ),
            ),
            Positioned(
              bottom: 16,
              left: 18,
              right: 18,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.colorScheme.secondary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.colorScheme.secondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FallbackBox extends StatelessWidget {
  final FaIconData fallbackIcon;
  final Color color;
  final Color iconColor;

  const _FallbackBox({
    required this.fallbackIcon,
    required this.color,
    required this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: color,
      child: Center(
        child: FaIcon(
          fallbackIcon,
          size: 32,
          color: iconColor,
        ),
      ),
    );
  }
}