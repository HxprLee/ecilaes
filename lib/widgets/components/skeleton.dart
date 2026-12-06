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

/// Owns its own `AnimationController` with a unique ticker so each
/// instance animates out of phase with others, producing a natural
/// staggered shimmer. Replaces the duplicated
/// `_UniqueTickerSkeleton` private class that lived in both
/// `search_skeleton.dart` and `yt_home_skeleton.dart`.
class UniqueTickerSkeleton extends StatefulWidget {
  final Widget Function(BuildContext context, double animValue) builder;
  final Duration duration;

  const UniqueTickerSkeleton({
    super.key,
    required this.builder,
    this.duration = const Duration(milliseconds: 1600),
  });

  @override
  State<UniqueTickerSkeleton> createState() => _UniqueTickerSkeletonState();
}

class _UniqueTickerSkeletonState extends State<UniqueTickerSkeleton>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  late Animation<double> _anim;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: widget.duration)
      ..repeat();
    _anim = Tween<double>(begin: -1.0, end: 2.0).animate(
      CurvedAnimation(parent: _ctrl, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _anim,
      builder: (context, _) => widget.builder(context, _anim.value),
    );
  }
}

/// A single shimmer rectangle. Used to compose larger skeleton
/// layouts. Replaces the duplicated `_SkeletonBox`/`_ShimmerLine`
/// private classes in `search_skeleton.dart` and `yt_home_skeleton.dart`.
class ShimmerBox extends StatelessWidget {
  /// Width of the box in logical pixels.
  final double? width;

  /// Height of the box in logical pixels.
  final double height;

  /// Corner radius.
  final double borderRadius;

  /// Base color of the shimmer.
  final Color baseColor;

  /// Shimmer band width as a fraction of the gradient. Defaults to 0.3.
  final double shimmerFraction;

  const ShimmerBox({
    super.key,
    this.width,
    required this.height,
    this.borderRadius = 6,
    required this.baseColor,
    this.shimmerFraction = 0.3,
  });

  @override
  Widget build(BuildContext context) {
    return UniqueTickerSkeleton(
      builder: (context, anim) {
        final stops = [
          (anim - shimmerFraction).clamp(0.0, 1.0),
          anim.clamp(0.0, 1.0),
          (anim + shimmerFraction).clamp(0.0, 1.0),
        ];
        return Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(borderRadius),
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              stops: stops,
              colors: [
                baseColor,
                baseColor.withValues(alpha: 0.5),
                baseColor,
              ],
            ),
          ),
        );
      },
    );
  }
}