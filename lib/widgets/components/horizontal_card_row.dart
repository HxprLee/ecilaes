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

/// A horizontally-scrolling row of card widgets wrapped in a
/// `SliverToBoxAdapter` so it can be dropped into any `CustomScrollView`
/// alongside the canonical `SliverPageHeader` + content slivers
/// pattern.
///
/// Replaces the inline `SizedBox(height: 220, child: ListView.separated(
/// scrollDirection: Axis.horizontal, padding: EdgeInsets.symmetric(
/// horizontal: 16/24), separator: SizedBox(width: 12/16),
/// itemBuilder))` pattern duplicated in six sites.
class HorizontalCardRow<T> extends StatelessWidget {
  /// Items to render.
  final List<T> items;

  /// Builder for each item.
  final Widget Function(BuildContext, T) itemBuilder;

  /// Row height.
  final double height;

  /// Width of each separator between items.
  final double separatorWidth;

  /// Horizontal padding applied to the row.
  final double paddingHorizontal;

  /// Optional leading widget rendered before [items] (e.g. a
  /// "Create Playlist" tile).
  final Widget? leadingItem;

  const HorizontalCardRow({
    super.key,
    required this.items,
    required this.itemBuilder,
    this.height = 220,
    this.separatorWidth = 16,
    this.paddingHorizontal = 24,
    this.leadingItem,
  });

  @override
  Widget build(BuildContext context) {
    return SliverToBoxAdapter(
      child: SizedBox(
        height: height,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: paddingHorizontal),
          itemCount: items.length + (leadingItem != null ? 1 : 0),
          separatorBuilder: (_, _) => SizedBox(width: separatorWidth),
          itemBuilder: (context, index) {
            if (leadingItem != null && index == 0) {
              return leadingItem!;
            }
            final i = leadingItem != null ? index - 1 : index;
            return itemBuilder(context, items[i]);
          },
        ),
      ),
    );
  }
}