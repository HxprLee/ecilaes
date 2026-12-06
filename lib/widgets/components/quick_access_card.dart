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
import '../../theme/app_theme_tokens.dart';

/// A small icon + label tile used on the home dashboard and library
/// hub. Replaces the duplicated `_CategoryCard` / `_QuickAccessCard` /
/// `QuickActionCard` definitions.
class QuickAccessCard extends StatelessWidget {
  /// Glyph displayed above the label.
  final FaIconData icon;

  /// Label below the icon.
  final String title;

  /// Tap callback.
  final VoidCallback? onTap;

  /// Card size variant.
  final QuickAccessCardSize size;

  const QuickAccessCard({
    super.key,
    required this.icon,
    required this.title,
    this.onTap,
    this.size = QuickAccessCardSize.compact,
  });

  /// Large variant used by the library hub (`_CategoryCard`).
  const QuickAccessCard.large({
    super.key,
    required this.icon,
    required this.title,
    this.onTap,
  }) : size = QuickAccessCardSize.large;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final cs = context.colorScheme;

    final double width =
        size == QuickAccessCardSize.large ? 155 : 150;
    final double height =
        size == QuickAccessCardSize.large ? 90 : 85;
    final double iconSize =
        size == QuickAccessCardSize.large ? 18 : 18;
    final double fontSize =
        size == QuickAccessCardSize.large ? 15 : 14;
    final FontWeight fontWeight =
        size == QuickAccessCardSize.large ? FontWeight.w500 : FontWeight.w400;

    return SizedBox(
      width: width,
      height: height,
      child: Material(
        color: tokens.sidebarBackground,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: context.accentBorder(0.15)),
            ),
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                FaIcon(
                  icon,
                  size: iconSize,
                  color: cs.secondary,
                ),
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: cs.secondary,
                    fontWeight: fontWeight,
                    fontSize: fontSize,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum QuickAccessCardSize { compact, large }