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

/// A section title row with optional chevron action.
///
/// Replaces the inline `Padding(EdgeInsets.fromLTRB(24, 32, 24, 16)) +
/// Row(Text(fontSize: 20, w500, secondary) + IconButton(chevron_right))`
/// pattern duplicated across home, youtube_music, and search screens.
class SectionTitleRow extends StatelessWidget {
  /// Section title.
  final String title;

  /// Optional chevron `onPressed`. When null, the chevron is hidden.
  final VoidCallback? onChevronTap;

  /// Padding around the row.
  final EdgeInsets padding;

  /// Title font size.
  final double fontSize;

  /// Title font weight.
  final FontWeight fontWeight;

  const SectionTitleRow({
    super.key,
    required this.title,
    this.onChevronTap,
    this.padding = const EdgeInsets.fromLTRB(24, 32, 24, 16),
    this.fontSize = 20,
    this.fontWeight = FontWeight.w500,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: fontWeight,
              color: context.colorScheme.secondary,
            ),
          ),
          if (onChevronTap != null)
            IconButton(
              onPressed: onChevronTap,
              icon: FaIcon(
                FontAwesomeIcons.chevronRight,
                color: context.colorScheme.secondary,
                size: 16,
              ),
            ),
        ],
      ),
    );
  }
}