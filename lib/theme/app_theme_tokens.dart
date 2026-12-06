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
import 'app_theme_extension.dart';

/// Ergonomic access to the app's theme tokens from any [BuildContext].
///
/// Widgets should read theme colors through this extension instead of
/// reaching for `Theme.of(context).extension<AppThemeExtension>()!` chains
/// or hand-rolling `colorScheme.secondary.withValues(alpha: ...)` blocks.
extension AppThemeTokens on BuildContext {
  /// The semantic tokens for the current theme.
  AppThemeExtension get tokens =>
      Theme.of(this).extension<AppThemeExtension>()!;

  /// The active [ColorScheme].
  ColorScheme get colorScheme => Theme.of(this).colorScheme;

  // ── Raw accent / surface accessors ──────────────────────────────────

  /// The accent color with the given [opacity] applied.
  ///
  /// Replaces the very common
  /// `Theme.of(context).colorScheme.secondary.withValues(alpha: x)` pattern.
  Color accentOf([double opacity = 1.0]) =>
      colorScheme.secondary.withValues(alpha: opacity);

  /// The on-surface color with the given [opacity] applied.
  Color onSurfaceOf([double opacity = 1.0]) =>
      colorScheme.onSurface.withValues(alpha: opacity);

  /// Black with the given [opacity] applied. Use for shadows / scrims.
  Color blackOf([double opacity = 1.0]) =>
      Colors.black.withValues(alpha: opacity);

  /// White with the given [opacity] applied.
  Color whiteOf([double opacity = 1.0]) =>
      Colors.white.withValues(alpha: opacity);

  // ── Pre-canned semantic tokens ──────────────────────────────────────

  /// Tinted accent border color (e.g. for card outlines).
  Color accentBorder([double opacity = 0.15]) => accentOf(opacity);

  /// Tinted on-surface divider color.
  Color subtleDivider([double opacity = 0.05]) => onSurfaceOf(opacity);

  /// Tinted on-surface icon color for muted/disabled states.
  Color mutedIcon([double opacity = 0.3]) => onSurfaceOf(opacity);

  /// Primary text color (full opacity on-surface).
  Color textPrimary() => colorScheme.onSurface;

  /// Secondary text color (60% on-surface) — for unselected nav items,
  /// body labels, and section metadata.
  Color textSecondary([double opacity = 0.6]) => onSurfaceOf(opacity);

  /// Muted text color — for placeholder copy, "no results" messages, and
  /// disabled labels.
  Color mutedText([double opacity = 0.38]) => onSurfaceOf(opacity);

  /// Disabled icon color — for inactive controls and unselected glyphs.
  Color disabledIcon([double opacity = 0.38]) => onSurfaceOf(opacity);

  /// Unselected icon color (54% on-surface) — for nav bar items and
  /// toolbar buttons in resting state.
  Color unselectedIcon([double opacity = 0.54]) => onSurfaceOf(opacity);

  /// Tertiary text color (24% on-surface) — for very faint metadata
  /// like counters and "now playing" elapsed time.
  Color tertiaryText([double opacity = 0.24]) => onSurfaceOf(opacity);

  /// Subtitle text color — the dominant "secondary caption" tint
  /// (70% accent).
  Color subtitleText([double opacity = 0.7]) => accentOf(opacity);

  /// Accent tint background — for selected pills, soft chips, and
  /// tinted backgrounds (e.g. 0.7 or 0.2).
  Color accentTint([double opacity = 0.7]) => accentOf(opacity);

  /// Hover overlay color — for row hovers, list-tile hover states.
  Color hoverOverlay([double opacity = 0.05]) => onSurfaceOf(opacity);

  /// Modal scrim color — black with 30% opacity by default.
  Color scrim([double opacity = 0.3]) => blackOf(opacity);

  /// Background for missing-artwork placeholder tiles. Uses
  /// [AppThemeExtension.placeholderBg] when available, otherwise falls
  /// back to a tinted on-surface fill so widgets don't have to branch
  /// on theme style.
  Color placeholderBg() {
    final ext = tokens;
    if (ext.placeholderBg != null) return ext.placeholderBg!;
    if (isMaterial3) {
      return colorScheme.surfaceContainerHighest.withValues(alpha: 0.7);
    }
    return Color.lerp(colorScheme.surface, Colors.white, 0.05)!
        .withValues(alpha: 0.7);
  }

  /// Foreground color used by the missing-artwork placeholder icon.
  Color placeholderIcon() => tokens.placeholderIcon;

  // ── Tile radius tokens ──────────────────────────────────────────────

  /// Small radius (4 px) — chips, pill buttons.
  double get tileRadiusSm => tokens.tileRadiusSm;

  /// Medium radius (8 px) — leading thumbnails, list tiles, dialogs.
  double get tileRadiusMd => tokens.tileRadiusMd;

  /// Large radius (12 px) — cards, hero art, large surfaces.
  double get tileRadiusLg => tokens.tileRadiusLg;

  /// Whether the current theme is a Material 3 / dynamic-color scheme.
  bool get isMaterial3 => tokens.scheme == AppColorScheme.material3;
}