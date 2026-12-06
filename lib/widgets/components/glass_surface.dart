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

import 'dart:ui' show ImageFilter;
import 'package:material_ui/material_ui.dart';
import '../../theme/app_theme_tokens.dart';

/// A blurred, optionally-tinted surface wrapper.
///
/// Encapsulates the `BackdropFilter(sigmaX: 20, sigmaY: 20) +
/// Container(color: sidebarBackground.withValues(alpha: 0.5)) +
/// BorderSide(accentBorder(0.15))` triplet that was previously
/// inlined in seven different files (morphing_player, sidebar,
/// flyout_sheet, app_dialog, app_toast, settings_section, custom_bottom_nav_bar).
class GlassSurface extends StatelessWidget {
  final Widget child;
  final double borderRadius;
  final Color? backgroundColor;
  final double backgroundOpacity;
  final bool showBorder;
  final EdgeInsetsGeometry? padding;
  final BoxShape shape;

  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = 12,
    this.backgroundColor,
    this.backgroundOpacity = 0.5,
    this.showBorder = true,
    this.padding,
    this.shape = BoxShape.rectangle,
  });

  /// Circle variant (window controls, transport buttons in headers).
  const GlassSurface.circular({
    super.key,
    required this.child,
    this.backgroundColor,
    this.backgroundOpacity = 0.3,
    this.showBorder = true,
    this.padding,
  })  : borderRadius = 0,
        shape = BoxShape.circle;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(borderRadius);
    final tint = (backgroundColor ?? context.tokens.sidebarBackground)
        .withValues(alpha: backgroundOpacity);

    return ClipRRect(
      borderRadius: shape == BoxShape.circle ? BorderRadius.circular(1000) : radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: Container(
          decoration: BoxDecoration(
            color: tint,
            shape: shape,
            borderRadius: shape == BoxShape.rectangle ? radius : null,
            border: showBorder
                ? Border.all(color: context.accentBorder(0.15))
                : null,
          ),
          padding: padding,
          child: child,
        ),
      ),
    );
  }
}