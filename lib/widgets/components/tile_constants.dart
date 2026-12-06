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

/// Canonical padding and sizing constants for list/grid tiles.
///
/// Consumers: [ThumbnailTile], [MediaListTile] (when it lands), and any
/// inline `ListTile(contentPadding: EdgeInsets.symmetric(vertical: 4,
/// horizontal: 24))` site.
abstract final class TileConstants {
  /// Default vertical padding for a list tile's content area.
  static const double tileContentVertical = 4;

  /// Default horizontal padding for a list tile's content area.
  static const double tileContentHorizontal = 24;

  /// Default `EdgeInsets` for `ListTile.contentPadding`.
  static const EdgeInsets tileContentPadding = EdgeInsets.symmetric(
    vertical: tileContentVertical,
    horizontal: tileContentHorizontal,
  );

  /// Default size (width + height) for a leading thumbnail tile.
  static const double tileLeadingSize = 48;

  /// Default gap between a leading thumbnail and its label.
  static const double tileLeadingGap = 16;
}