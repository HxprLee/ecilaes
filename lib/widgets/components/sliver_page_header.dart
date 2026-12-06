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
import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import '../../signals/audio_signal.dart';

/// A self-contained sliver header that collapses as the user scrolls.
///
/// Replaces the old [PageHeader] + global scroll listener approach.
/// This widget uses [SliverPersistentHeader] internally, so it must be
/// placed directly inside a [CustomScrollView]'s slivers list.
class SliverPageHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget>? actions;
  final Widget? leading;
  final List<Widget>? topActions;
  final List<Widget>? underTextActions;
  final double? maxWidth;
  final bool pinned;
  final PreferredSizeWidget? bottom;
  final ImageProvider? backgroundImage;

  const SliverPageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.actions,
    this.leading,
    this.topActions,
    this.underTextActions,
    this.maxWidth,
    this.pinned = false,
    this.bottom,
    this.backgroundImage,
  });

  @override
  Widget build(BuildContext context) {
    final isDesktop =
        Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    final topPadding = isDesktop
        ? 80.0 // Matches HomeShell headerHeight
        : 64.0 + MediaQuery.of(context).padding.top;

    // Calculate the max extent based on content
    double contentHeight = 0;
    contentHeight += 24.0; // top gap below header bar
    if (leading != null) {
      contentHeight += math.max(140.0, 120.0); // leading widget height
    } else {
      contentHeight += 42.0; // title text height estimate
    }
    contentHeight += 24.0; // bottom gap

    final bottomHeight = bottom?.preferredSize.height ?? 0.0;
    // maxExtent: room for the header bar + content gaps + optional bottom widget
    final maxExtent = topPadding + contentHeight + bottomHeight;
    // minExtent: match the WindowTitleBar height so content aligns perfectly
    // when the header is fully collapsed (no overlap with the pinned bar above).
    final minExtent = topPadding;

    return SliverPersistentHeader(
      pinned: pinned,
      delegate: _SliverPageHeaderDelegate(
        title: title,
        subtitle: subtitle,
        actions: actions,
        leading: leading,
        topActions: topActions,
        underTextActions: underTextActions,
        maxWidth: maxWidth,
        maxExtent: maxExtent,
        minExtent: minExtent,
        topPadding: topPadding,
        bottom: bottom,
        backgroundImage: backgroundImage,
      ),
    );
  }
}

class _SliverPageHeaderDelegate extends SliverPersistentHeaderDelegate {
  final String title;
  final String? subtitle;
  final List<Widget>? actions;
  final Widget? leading;
  final List<Widget>? topActions;
  final List<Widget>? underTextActions;
  final double? maxWidth;
  final double topPadding;
  final PreferredSizeWidget? bottom;
  final ImageProvider? backgroundImage;

  @override
  final double maxExtent;

  @override
  final double minExtent;

  _SliverPageHeaderDelegate({
    required this.title,
    this.subtitle,
    this.actions,
    this.leading,
    this.topActions,
    this.underTextActions,
    this.maxWidth,
    required this.maxExtent,
    required this.minExtent,
    required this.topPadding,
    this.bottom,
    this.backgroundImage,
  });

  @override
  Widget build(
      BuildContext context, double shrinkOffset, bool overlapsContent) {
    // Progress 0.0 = fully expanded, 1.0 = fully collapsed
    final range = maxExtent - minExtent;
    final progress = range > 0 ? (shrinkOffset / range).clamp(0.0, 1.0) : 0.0;

    // Sync to global signal so header bars can still show the title.
    // The write MUST be deferred to a post-frame callback: writing to a
    // signal during a build marks its subscribers as dirty, which calls
    // markNeedsBuild() on their elements while the framework is already in
    // the middle of a build pass — that throws a SignalEffectException
    // (inner: "setState() or markNeedsBuild() called during build").
    // The previous inline write triggered this on every scroll tick.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (audioSignal.headerTitleProgress.value != progress) {
        audioSignal.headerTitleProgress.value = progress;
      }
    });

    // Interpolations
    final fontSize = _lerp(32.0, 22.0, progress);
    final titleOpacity = (1.0 - progress * 1.5).clamp(0.0, 1.0);
    final currentTopGap = _lerp(24.0 + topPadding, topPadding, progress);
    final currentBottomGap = _lerp(24.0, 0.0, progress);

    final backgroundOpacity = (0.6 - progress * 0.6).clamp(0.0, 0.6);

    Widget content = Padding(
      padding: EdgeInsets.only(
        top: currentTopGap,
        left: 24.0,
        right: 24.0,
        bottom: currentBottomGap,
      ),
      child: ClipRect(
        child: Opacity(
          opacity: titleOpacity,
          child: OverflowBox(
            alignment: Alignment.topCenter,
            maxHeight: range + 48, // enough room for fully expanded content
            child: Transform.translate(
              offset: Offset(0, _lerp(0.0, -40.0, progress)),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      if (leading != null) ...[
                        Transform.scale(
                          scale: _lerp(1.0, 0.7, progress),
                          alignment: Alignment.bottomLeft,
                          child: leading!,
                        ),
                        const SizedBox(width: 16),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Expanded(
                                  child: Text(
                                    title,
                                    style: TextStyle(
                                      fontSize: fontSize,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(context).colorScheme.secondary,
                                      letterSpacing: -1,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                ...?actions,
                              ],
                            ),
                            if (subtitle != null) ...[
                              const SizedBox(height: 4),
                              Text(
                                subtitle!,
                                style: TextStyle(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .secondary
                                      .withValues(alpha: 0.7),
                                  fontSize: 14,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                            if (underTextActions != null) ...[
                              const SizedBox(height: 12),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: underTextActions!,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (topActions != null)
                    Positioned(
                      top: 0,
                      right: 0,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: topActions!,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if (maxWidth != null) {
      content = Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth!),
          child: content,
        ),
      );
    }

    if (bottom != null || backgroundImage != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          if (backgroundImage != null)
            Opacity(
              opacity: backgroundOpacity,
              child: Image(
                image: backgroundImage!,
                fit: BoxFit.cover,
                errorBuilder: (context, error, stackTrace) => const SizedBox(),
              ),
            ),
          content,
          if (bottom != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: bottom!,
            ),
        ],
      );
    }

    return SizedBox.expand(child: content);
  }

  @override
  bool shouldRebuild(covariant _SliverPageHeaderDelegate oldDelegate) {
    return title != oldDelegate.title ||
        subtitle != oldDelegate.subtitle ||
        actions != oldDelegate.actions ||
        leading != oldDelegate.leading ||
        topActions != oldDelegate.topActions ||
        underTextActions != oldDelegate.underTextActions ||
        maxExtent != oldDelegate.maxExtent ||
        minExtent != oldDelegate.minExtent ||
        topPadding != oldDelegate.topPadding ||
        maxWidth != oldDelegate.maxWidth ||
        bottom != oldDelegate.bottom ||
        backgroundImage != oldDelegate.backgroundImage;
  }

  double _lerp(double a, double b, double t) => a + (b - a) * t;
}
