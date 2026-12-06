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

/// A sliver that fills the remaining viewport with a centered
/// [CircularProgressIndicator].
///
/// Replaces the inline `SliverFillRemaining(Center(spinner))` pattern
/// that appeared in five screens.
class LoadingSliver extends StatelessWidget {
  /// Spinner size in logical pixels.
  final double size;

  /// Optional spinner color override.
  final Color? color;

  const LoadingSliver({
    super.key,
    this.size = 24,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    return SliverFillRemaining(
      hasScrollBody: false,
      child: Center(
        child: SizedBox(
          width: size,
          height: size,
          child: CircularProgressIndicator(
            strokeWidth: 2.4,
            color: color ?? Theme.of(context).colorScheme.secondary,
          ),
        ),
      ),
    );
  }
}