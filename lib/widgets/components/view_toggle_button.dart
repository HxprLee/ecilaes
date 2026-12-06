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
import '../../theme/app_theme_tokens.dart';

/// A toggle button that flips between grid and list views.
///
/// Wraps the `IconButton(FaIcon(borderAll|list))` pattern that was
/// previously inlined in ten different screens, each with its own
/// slightly-different color and size. Pass the boolean signal that
/// already drives the screen's grid mode and the widget handles the
/// rest.
class ViewToggleButton extends StatelessWidget {
  /// The boolean signal controlling grid vs list mode.
  ///
  /// When the signal value is `true`, the list icon is shown
  /// (clicking switches to list mode).
  final Signal<bool> isGrid;

  /// Icon size in logical pixels.
  final double iconSize;

  const ViewToggleButton({
    super.key,
    required this.isGrid,
    this.iconSize = 18,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: () => isGrid.value = !isGrid.value,
      icon: FaIcon(
        isGrid.value
            ? FontAwesomeIcons.list
            : FontAwesomeIcons.borderAll,
        color: context.colorScheme.secondary,
        size: iconSize,
      ),
    );
  }
}