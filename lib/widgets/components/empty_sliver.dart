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

/// A sliver that fills the remaining viewport with a centered
/// "empty" message.
///
/// Replaces the inline `SliverFillRemaining(Center(Text(...)))`
/// pattern that was repeated across twelve screens.
class EmptySliver extends StatelessWidget {
  /// The message to display.
  final String message;

  /// Optional icon shown above the message.
  final FaIconData? icon;

  /// Optional font size override.
  final double fontSize;

  const EmptySliver({
    super.key,
    required this.message,
    this.icon,
    this.fontSize = 14,
  });

  @override
  Widget build(BuildContext context) {
    return SliverFillRemaining(
      hasScrollBody: false,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              FaIcon(
                icon,
                size: 32,
                color: context.mutedText(0.38),
              ),
              const SizedBox(height: 12),
            ],
            Text(
              message,
              style: TextStyle(
                color: context.mutedText(0.38),
                fontSize: fontSize,
              ),
            ),
          ],
        ),
      ),
    );
  }
}