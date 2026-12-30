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
import 'dart:ui';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:signals/signals_flutter.dart';
import 'package:audio_service/audio_service.dart';
import '../models/song.dart';
import '../models/song_extensions.dart';
import '../services/album_art_cache.dart';
import '../signals/audio_signal.dart';
import '../signals/queue_signal.dart' as q;
import 'dialogs/playlist_dialogs.dart';
import 'dialogs/song_info_dialog.dart';
import 'dialogs/playback_info_dialog.dart';
import 'dialogs/sleep_timer_dialog.dart';
import 'dialogs/playback_speed_dialog.dart';
import '../signals/settings_signal.dart';
import '../services/youtube_datasource.dart';
import '../services/share_intent_service.dart';
import 'components/app_toast.dart';
import '../theme/app_theme_tokens.dart';
import 'package:marquee/marquee.dart';
import 'package:path/path.dart' as p;
import 'song_actions_sheet.dart';
import 'player/queue_view.dart';
import 'player/queue_list_core.dart';
import 'player/lyrics_sheet.dart';
import '../services/fouca/fouca_engine.dart';

import 'mobile_lyrics_view.dart';
import 'morphing_player/player_layout_spec.dart';
import 'morphing_player/player_layout_calculator.dart';

/// Cached `ImageFilter.blur` instances used by the player backdrops. They
/// only depend on the global blur toggle, so caching them at module scope
/// removes two allocations per animation tick from the morphing player.
/// `ImageFilter.blur` does not have a const constructor, so these are
/// lazy-initialized via the [_kBlurOn] / [_kBlurOff] getters below; the
/// indirection keeps the cost to one allocation per (process, sigma)
/// pair instead of one per frame.
ImageFilter? _kBlurOnCached;
ImageFilter? _kBlurOffCached;

ImageFilter get _kBlurOn =>
    _kBlurOnCached ??= ImageFilter.blur(sigmaX: 20, sigmaY: 20);
ImageFilter get _kBlurOff =>
    _kBlurOffCached ??= ImageFilter.blur(sigmaX: 0, sigmaY: 0);

Color placeholderIconColor(BuildContext context) {
  return context.tokens.placeholderIcon;
}

class _LyricsQueueShell extends StatefulWidget {
  final Song? currentSong;
  final bool isDesktopLayoutMode;
  final double screenWidth;
  final dynamic expandedLayout;
  final double groupLeft;
  final double maxPaneWidth;
  final double paneGap;
  final bool showControls;
  final AnimationController lyricsController;
  final VoidCallback onUserScrollBack;

  const _LyricsQueueShell({
    required this.currentSong,
    required this.isDesktopLayoutMode,
    required this.screenWidth,
    required this.expandedLayout,
    required this.groupLeft,
    required this.maxPaneWidth,
    required this.paneGap,
    required this.showControls,
    required this.lyricsController,
    required this.onUserScrollBack,
  });

  @override
  State<_LyricsQueueShell> createState() => _LyricsQueueShellState();
}

class _LyricsQueueShellState extends State<_LyricsQueueShell> {
  bool _showQueue = false;
  void Function()? _queueEffectDispose;

  @override
  void initState() {
    super.initState();
    _showQueue = audioSignal.showQueueInPlayer.value;
    _queueEffectDispose = effect(() {
      final next = audioSignal.showQueueInPlayer.value;
      if (next != _showQueue && mounted) {
        setState(() => _showQueue = next);
      }
    });
  }

  @override
  void dispose() {
    _queueEffectDispose?.call();
    super.dispose();
  }

  void _localResetImmersionTimer() {
    widget.onUserScrollBack();
  }

  Widget _buildLyricsBodyInline(BuildContext context, double width) {
    if (widget.currentSong == null) return const SizedBox.shrink();

    final topPadding = widget.isDesktopLayoutMode
        ? 80.0
        : (widget.expandedLayout.art.top + 46.0);

    final lyrics = audioSignal.currentLyrics.value;

    final bottomEdge = widget.isDesktopLayoutMode
        ? MediaQuery.of(context).size.height
        : (lyrics != null
              ? (widget.showControls
                    ? widget.expandedLayout.controls.top
                    : MediaQuery.of(context).size.height - 24.0)
              : widget.expandedLayout.seekbar.top);

    final availableHeight = bottomEdge - topPadding;

    Widget content;
    if (lyrics == null) {
      final loadingHeight = widget.expandedLayout.seekbar.top - topPadding;
      content = SizedBox(
        width: width,
        height: loadingHeight,
        child: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: Theme.of(
                context,
              ).colorScheme.secondary.withValues(alpha: 0.5),
            ),
          ),
        ),
      );
    } else if (lyrics.isEmpty) {
      content = SizedBox(
        width: width,
        height: availableHeight,
        child: Center(
          child: Text(
            'No lyrics available',
            style: TextStyle(
              color: Theme.of(
                context,
              ).colorScheme.secondary.withValues(alpha: 0.5),
              fontSize: 16,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      );
    } else {
      final lyricsWidget = MobileLyricsView(
        lyricsText: lyrics,
        onUserScrollBack: _localResetImmersionTimer,
      );

      content = AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
        width: width,
        height: availableHeight,
        child: lyricsWidget,
      );
    }

    return Padding(
      padding: EdgeInsets.only(top: topPadding),
      child: content,
    );
  }

  Widget _buildQueueBodyInline(BuildContext context, double width) {
    final topPadding = widget.isDesktopLayoutMode
        ? 80.0
        : (widget.expandedLayout.art.top + 46.0);

    final bottomEdge = widget.isDesktopLayoutMode
        ? MediaQuery.of(context).size.height
        : widget.expandedLayout.controls.top;

    final availableHeight = !widget.showControls
        ? MediaQuery.of(context).size.height - 24.0 - topPadding
        : bottomEdge - topPadding;

    return Padding(
      padding: EdgeInsets.only(top: topPadding),
      child: SizedBox(
        height: availableHeight,
        child: QueueListCore(
          showNowPlaying: false,
          showBackToTop: true,
          tileHorizontalPadding: 32,
        ),
      ),
    );
  }

  Widget _buildContent(double width) {
    final lyricsBody = audioSignal.currentLyrics.value != null
        ? _buildLyricsBodyInline(context, width)
        : const SizedBox.shrink();
    final queueBody = _buildQueueBodyInline(context, width);
    return AnimatedCrossFade(
      crossFadeState: _showQueue
          ? CrossFadeState.showSecond
          : CrossFadeState.showFirst,
      duration: const Duration(milliseconds: 300),
      firstChild: KeyedSubtree(
        key: const ValueKey('lyrics'),
        child: lyricsBody,
      ),
      secondChild: KeyedSubtree(key: const ValueKey('queue'), child: queueBody),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rawLyricsValue = Curves.easeOutCubic.transform(
      widget.lyricsController.value,
    );
    if (rawLyricsValue <= 0) return const SizedBox.shrink();

    final opacity = rawLyricsValue.clamp(0.0, 1.0);

    if (widget.isDesktopLayoutMode) {
      final left = lerpDouble(
        widget.screenWidth,
        widget.groupLeft + widget.maxPaneWidth + widget.paneGap,
        rawLyricsValue,
      )!;
      return Positioned(
        top: 0,
        bottom: 0,
        left: left,
        width: widget.maxPaneWidth,
        child: Opacity(
          opacity: opacity,
          child: IgnorePointer(
            ignoring: opacity < 0.8,
            child: _buildContent(widget.maxPaneWidth),
          ),
        ),
      );
    }

    return Opacity(
      opacity: opacity,
      child: IgnorePointer(
        ignoring: opacity < 0.8,
        child: _buildContent(widget.screenWidth),
      ),
    );
  }
}

class MorphingPlayer extends StatefulWidget {
  final double bottomOffset;
  final double leftOffset;

  const MorphingPlayer({super.key, this.bottomOffset = 0, this.leftOffset = 0});

  @override
  State<MorphingPlayer> createState() => _MorphingPlayerState();
}

// Expanded-player layout constants now live in
// `morphing_player/player_layout_spec.dart` (ExpandedLayoutConstants) and the
// calculator in `morphing_player/player_layout_calculator.dart`. They are
// referenced by `PlayerBarSpec` and `PlayerLayoutCalculator`.

class _MorphingPlayerState extends State<MorphingPlayer>
    with TickerProviderStateMixin {
  late AnimationController _controller;
  late AnimationController _visibilityController;
  late AnimationController _lyricsController;
  File? _currentAlbumArt;
  String? _currentSongPath;
  String? _codecBitrate;
  /// Whether [_codecBitrate]'s number is a derived average, which can still
  /// improve as the stream's size becomes known.
  bool _badgeIsAverage = false;
  bool _isSeeking = false;

  // Layout Configuration
  // Using getters to allow dynamic updates if needed, though mostly constant
  double get _barHeight => 80.0;
  double get _miniArtSize => 50.0;

  // Inner padding for the album art in the mini bar.
  // Compact: 15 (mobile, was 16 on desktop — now collapsed to 15).
  // Full: 16.
  double get _compactPadding => 15.0;

  // Full Layout Specs
  double get _fullPadding => 16.0; // Reduced from 20.0
  double get _leftControlsWidth => 180.0; // Reduced slightly for tighter look
  double get _artSpacing => -10.0; // Comfortable spacing

  double get _startTop => 0.0; // Centered for full bar height (80px)

  // Opens lyrics/queue as bottom sheets instead of inline flyout when screen is too small
  bool _isCramped(double screenWidth, double screenHeight) =>
      screenWidth < 500 || screenHeight < 400;

  double _dragStartValue = 0.0;
  double _dragDownOffset = 0.0;
  late AnimationController _dragResetController;
  late AnimationController _bufferingSeekbarController;
  late AnimationController _bufferingRingController;

  // Cached Layout
  dynamic _cachedLayout;
  ExpandedPlayerSpec? _cachedRawExpandedSpec;

  // The expanded layout is memoized on values that stay stable across a
  // window resize. Keying it on the raw pixel size (playerWidth/screenHeight)
  // meant the cache could never hit while the user dragged a window edge:
  // every resize frame changed the key, so `calculateExpandedLayout` ran and
  // a fresh `ExpandedPlayerSpec` was allocated each frame.
  //
  // `playerWidth` is the width the expanded player actually occupies, which
  // is the screen width on the compact layout and the pane width otherwise.
  // Both are quantized below so that a drag resize hits the cache instead of
  // missing it by a pixel.
  static const double _layoutQuantum = 8.0;
  double? _lastLayoutPlayerWidth;
  double? _lastLayoutScreenHeight;
  EdgeInsets? _lastPadding;
  bool? _lastIsCompact;
  double? _lastLyricsValue;

  Timer? _immersionTimer;
  bool _showControls = true;
  final List<void Function()> _effectDisposals = [];
  final List<StreamSubscription<dynamic>> _engineSubscriptions = [];

  void _resetImmersionTimer() {
    _immersionTimer?.cancel();
    if (mounted) {
      setState(() {
        _showControls = true;
      });
    }

    final lyrics = audioSignal.currentLyrics.value;
    final hasSyncedLyrics =
        lyrics != null && RegExp(r'\[\d{2}:\d{2}').hasMatch(lyrics);

    // Desktop layout (wide screens) doesn't auto-hide controls
    final isDesktopLayout = MediaQuery.of(context).size.width >= 900;

    if (audioSignal.showLyrics.value &&
        audioSignal.isPlaying.value &&
        hasSyncedLyrics &&
        !isDesktopLayout) {
      _immersionTimer = Timer(const Duration(seconds: 5), () {
        if (mounted) {
          setState(() {
            _showControls = false;
          });
        }
      });
    }
  }

  /// The codec label and bitrate (kbps) of the playing track.
  ///
  /// The engine publishes its stats just before it reports the track
  /// ready, so this waits for that state event instead of polling. A song
  /// change always precedes its own load, so the next settled state is
  /// this track's. Both values come from the same snapshot, because the
  /// decoder is the only thing that knows which codec it actually chose.
  ///
  /// This is the only source for the badge: the Playback info sheet reads
  /// the same stats, so the two can never disagree.
  Future<({String? codec, int? kbps, bool average})> _engineTrackInfo(
    String path,
  ) async {
    const unknown = (codec: null, kbps: null, average: false);
    final engine = audioSignal.audioHandler.engine;
    if (engine == null) return unknown;

    bool settled(FoucaEngineState s) =>
        s == FoucaEngineState.ready ||
        s == FoucaEngineState.playing ||
        s == FoucaEngineState.error;

    // stateStream is a broadcast stream: if the engine settled before this
    // wait began, no event is coming and firstWhere would block until the
    // timeout with the previous track's badge still on screen. Only wait
    // while the engine is actually still loading.
    if (!settled(engine.state)) {
      try {
        await engine.stateStream
            .firstWhere(settled)
            .timeout(const Duration(seconds: 15));
      } catch (_) {
        return unknown;
      }
    }
    if (!mounted || _currentSongPath != path) return unknown;
    try {
      final stats = await engine.stats();
      // A lossless stream states no bitrate, so the average is its size
      // over its length. The signal's duration lands with the load event;
      // the engine is asked only when it hasn't.
      final fromSignal = audioSignal.duration.value;
      final duration = fromSignal > Duration.zero
          ? fromSignal
          : await engine.duration();
      final bitrate = stats.bitrateFor(duration);
      return (
        codec: stats.codec,
        kbps: bitrate?.kbps,
        average: bitrate?.average ?? false,
      );
    } catch (e) {
      debugPrint('Codec badge: could not read engine stats: $e');
      return unknown;
    }
  }

  void _handleSongChange(Song? song) async {
    if (song == null) {
      if (mounted) {
        setState(() {
          _currentSongPath = null;
          _currentAlbumArt = null;
          _codecBitrate = null;
          _badgeIsAverage = false;
        });
      }
      return;
    }

    if (song.path == _currentSongPath) return;
    _currentSongPath = song.path;
    // Drop the previous track's badge immediately; it is refilled below.
    if (mounted && _codecBitrate != null) {
      setState(() {
        _codecBitrate = null;
        _badgeIsAverage = false;
      });
    }

    // Load Art
    final art = await AlbumArtCache().getArt(song.path);
    if (mounted && song.path == _currentSongPath) {
      setState(() => _currentAlbumArt = art);
    }

    // Load Metadata (async). Both the stream and the local file read the
    // engine's stats, so the badge and the Playback info sheet show the
    // same number: the engine is the one decoder that knows them both.
    await _refreshBadge(song);
  }

  /// Re-reads the badge for the current song when the engine hints that
  /// something changed.
  ///
  /// The position stream ticks constantly and a stats read is a bridge
  /// round-trip, so this is throttled by [throttle] and stops once the badge
  /// is final.
  DateTime? _lastBadgeRefresh;

  void _refreshBadgeIfPlaying({Duration throttle = Duration.zero}) {
    final song = audioSignal.currentSong.value;
    if (song == null || !mounted) return;
    // A stated bitrate never changes mid-track; only a derived one improves,
    // as a fragment stream's size grows toward the whole song.
    if (_codecBitrate != null && !_badgeIsAverage) return;
    final now = DateTime.now();
    if (throttle > Duration.zero &&
        _lastBadgeRefresh != null &&
        now.difference(_lastBadgeRefresh!) < throttle) {
      return;
    }
    _lastBadgeRefresh = now;
    unawaited(_refreshBadge(song));
  }

  /// Rebuilds the badge from the engine's current stats.
  ///
  /// A song change is announced before its track is loaded, so a single read
  /// at that moment can still answer for the *previous* track. The engine's
  /// duration stream fires once the new track's decoder is open, which is the
  /// event that makes the answer this track's; the position stream covers the
  /// rest, because a fragment stream only learns its total size as it
  /// downloads.
  Future<void> _refreshBadge(Song song) async {
    final info = await _engineTrackInfo(song.path);
    final metadata = codecBadgeLabel(
      song,
      codec: info.codec,
      kbps: info.kbps,
      average: info.average,
    );

    if (mounted && song.path == _currentSongPath && metadata != _codecBitrate) {
      setState(() {
        _codecBitrate = metadata;
        _badgeIsAverage = info.average;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _controller =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 650),
        )..addListener(() {
          // Update signal for global UI coordination (like hiding navbar)
          audioSignal.playerExpansion.value = _controller.value;

          // Automatically hide keyboard when expanding
          if (_controller.value > 0.05 &&
              FocusManager.instance.primaryFocus != null) {
            FocusManager.instance.primaryFocus?.unfocus();
          }

          // Automatically disable lyrics / queue view when minimized
          if (_controller.value < 1.0) {
            if (audioSignal.showLyrics.value) {
              audioSignal.showLyrics.value = false;
            }
            if (audioSignal.showQueueInPlayer.value) {
              audioSignal.showQueueInPlayer.value = false;
            }
          }
        });

    // Listen to song changes via effect to trigger metadata/art loading
    _effectDisposals.add(
      effect(() {
        _handleSongChange(audioSignal.currentSong.value);
      }),
    );

    // The badge's numbers settle after the song change that announces them:
    // the duration lands when the new decoder opens, and a fragment stream's
    // total size only when its download ends. Re-read on both, so the badge
    // agrees with the Playback info sheet instead of freezing on the
    // previous track's snapshot.
    final engine = audioSignal.audioHandler.engine;
    if (engine != null) {
      _engineSubscriptions.add(
        engine.durationStream.listen((_) => _refreshBadgeIfPlaying()),
      );
      _engineSubscriptions.add(
        engine.positionStream.listen(
          (_) => _refreshBadgeIfPlaying(throttle: const Duration(seconds: 5)),
        ),
      );
    }

    _visibilityController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );

    _lyricsController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );
    _effectDisposals.add(
      effect(() {
        if (audioSignal.showLyrics.value ||
            audioSignal.showQueueInPlayer.value) {
          _lyricsController.forward();
        } else {
          _lyricsController.reverse();
        }
      }),
    );

    _dragResetController =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 300),
        )..addListener(() {
          setState(() {
            _dragDownOffset = lerpDouble(
              _dragDownOffset,
              0.0,
              _dragResetController.value,
            )!;
          });
        });

    _bufferingSeekbarController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    _bufferingRingController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    );
    _effectDisposals.add(
      effect(() {
        if (audioSignal.isBuffering.value) {
          if (!_bufferingSeekbarController.isAnimating) {
            _bufferingSeekbarController.repeat();
          }
          if (!_bufferingRingController.isAnimating) {
            _bufferingRingController.repeat();
          }
        } else {
          _bufferingSeekbarController.stop();
          _bufferingRingController.stop();
        }
      }),
    );

    // Initial state check
    if (audioSignal.currentSong.value != null) {
      _visibilityController.value = 1.0;
    }

    // specific listener for song changes to drive visibility
    _effectDisposals.add(
      effect(() {
        final song = audioSignal.currentSong.value;
        // On desktop, we always want the player to be visible
        final isDesktop =
            !kIsWeb &&
            (Platform.isLinux || Platform.isWindows || Platform.isMacOS);

        if (song != null || isDesktop) {
          _visibilityController.forward();
        } else {
          _visibilityController.reverse();
        }
      }),
    );

    // Listener for back button minimization from shell
    _effectDisposals.add(
      effect(() {
        final _ = audioSignal.minimizePlayerTrigger.value;
        if (_controller.value > 0) {
          _controller.animateTo(0.0, curve: Curves.fastLinearToSlowEaseIn);
        }
      }),
    );

    // Listener for Immersion Mode
    _effectDisposals.add(
      effect(() {
        final showLyrics = audioSignal.showLyrics.value;
        final isPlaying = audioSignal.isPlaying.value;

        if (showLyrics && isPlaying) {
          _resetImmersionTimer();
        } else {
          // Force show and cancel timer when lyrics are dismissed OR playback is paused
          _immersionTimer?.cancel();
          if (mounted && !_showControls) {
            setState(() {
              _showControls = true;
            });
          }
        }
      }),
    );
  }

  @override
  void dispose() {
    for (final dispose in _effectDisposals) {
      dispose();
    }
    _effectDisposals.clear();
    for (final sub in _engineSubscriptions) {
      sub.cancel();
    }
    _engineSubscriptions.clear();

    _controller.dispose();
    _visibilityController.dispose();
    _dragResetController.dispose();
    _lyricsController.dispose();
    _bufferingSeekbarController.dispose();
    _bufferingRingController.dispose();
    _immersionTimer?.cancel();
    super.dispose();
  }

  void _handleDragStart(DragStartDetails details) {
    _dragStartValue = _controller.value;
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (_controller.value == 0 && settingsSignal.swipeDownToStop.value) {
      final delta = details.primaryDelta!;
      if (delta > 0 || _dragDownOffset > 0) {
        setState(() {
          _dragDownOffset += delta;
          if (_dragDownOffset < 0) _dragDownOffset = 0;
        });
        if (_dragDownOffset > 0) return;
      }
    }

    final screenHeight = MediaQuery.of(context).size.height;
    final delta = details.primaryDelta!;

    // Case 1: Player is expanded and we are swiping down to close the player
    if (_controller.value == 1.0 && delta > 0) {
      _controller.value -= delta / screenHeight;
      return;
    }

    // Default: Handle main player expansion/collapse
    _controller.value -= delta / screenHeight;
  }

  void _handleDragEnd(DragEndDetails details) {
    if (_dragDownOffset > 0) {
      final velocity = details.primaryVelocity ?? 0;
      if (_dragDownOffset > 80 || velocity > 500) {
        // Synchronize visibility controller with current drag position
        // so the animation starts from the current visual position.
        final syncValue = (1.0 - (_dragDownOffset / (_barHeight + 20.0))).clamp(
          0.0,
          1.0,
        );
        _visibilityController.value = syncValue;

        audioSignal.stop();
        _dragDownOffset = 0;
      } else {
        _dragResetController.forward(from: 0);
      }
      return;
    }

    final velocity = details.primaryVelocity ?? 0;
    final value = _controller.value;

    // 1. Swipe down to stop (early exit for this specific gesture)
    if (velocity > 500 && value == 0 && settingsSignal.swipeDownToStop.value) {
      audioSignal.stop();
      return;
    }

    // 2. Flinging (High Velocity)
    if (velocity < -500) {
      // Fling Up -> Open
      _controller.animateTo(1.0, curve: Curves.fastLinearToSlowEaseIn);
      return;
    }
    if (velocity > 500) {
      // Fling Down -> Close
      _controller.animateTo(0.0, curve: Curves.fastLinearToSlowEaseIn);
      return;
    }

    // 2. Dragging (Low Velocity)
    // Determine direction based on start value
    final isDraggingUp = value > _dragStartValue;

    if (isDraggingUp) {
      // Opening: Threshold 0.2
      if (value > 0.2) {
        _controller.animateTo(1.0, curve: Curves.fastLinearToSlowEaseIn);
      } else {
        _controller.animateTo(0.0, curve: Curves.fastLinearToSlowEaseIn);
      }
    } else {
      // Closing: Threshold 0.8
      if (value < 0.8) {
        _controller.animateTo(0.0, curve: Curves.fastLinearToSlowEaseIn);
      } else {
        _controller.animateTo(1.0, curve: Curves.fastLinearToSlowEaseIn);
      }
    }
  }

  String _formatDuration(Duration duration) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    final seconds = duration.inSeconds.remainder(60);

    if (hours > 0) {
      return '$hours:${twoDigits(minutes)}:${twoDigits(seconds)}';
    }
    return '$minutes:${twoDigits(seconds)}';
  }

  @override
  Widget build(BuildContext context) {
    final isActualMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    final isMobile = isActualMobile; // Use platform check for layout style

    return SignalBuilder(
      builder: (context) {
        final currentSong = audioSignal.currentSong.value;
        final isPlaying = audioSignal.isPlaying.value;
        final duration = audioSignal.duration.value;

        // The window size is read here rather than in the widget's own
        // `build()` so that a resize invalidates this subtree only, and not
        // the widget above it. `MediaQuery.sizeOf` also registers a finer
        // dependency than `MediaQuery.of`: a padding-only change (safe area,
        // keyboard) no longer rebuilds the player.
        final screenSize = MediaQuery.sizeOf(context);
        final screenWidth = screenSize.width;
        final screenHeight = screenSize.height;

        // Calculate availability-based compactness
        final availableBarWidth = screenWidth - widget.leftOffset;
        // Switch to compact layout if space is < 800px or screen is < 600px
        final isCompact = availableBarWidth < 700 || screenWidth < 600;
        final barSpec = isCompact ? PlayerBarSpec.compact : PlayerBarSpec.full;

        // Layout-mode-dependent values are now derived from `barSpec`.
        // Note: previously `startArtLeft` differed between compact-mobile (15)
        // and compact-desktop (16). Spec collapses both to 15, so compact is
        // visually identical across platforms (the explicit goal of this work).
        final margin = barSpec.outerMargin;
        final startArtLeft = barSpec.artLeft;

        return AnimatedBuilder(
          animation: Listenable.merge([
            _controller,
            _visibilityController,
            _lyricsController,
          ]),
          builder: (context, child) {
            final value = _controller.value;

            final mediaPadding = MediaQuery.paddingOf(context);
            final topPadding = mediaPadding.top;
            final bottomPadding = mediaPadding.bottom;
            final currentTopPadding = lerpDouble(0, topPadding, value)!;

            final rawLyricsValue = Curves.easeOutCubic.transform(
              _lyricsController.value,
            );
            // Layout mode: Desktop if width >= 900, otherwise Mobile
            final isDesktopLayoutMode =
                screenWidth >= 900 && !_isCramped(screenWidth, screenHeight);

            // On desktop side-by-side, don't morph the art/text — keep them in place
            final lyricsValue = isDesktopLayoutMode ? 0.0 : rawLyricsValue;

            // --- Layout Interpolation ---
            // Clamping and Centering Logic for Desktop
            const panegapValue = 48.0;
            final maxpanewidthValue = ((screenWidth - panegapValue - 64.0) / 2)
                .clamp(0.0, 600.0);

            // Calculate the target width for the player part
            final playerWidth = isDesktopLayoutMode
                ? lerpDouble(screenWidth, maxpanewidthValue, rawLyricsValue)!
                : screenWidth;

            // Memoize Layout Calculation
            //
            // The cache key is quantized so a drag-resize reuses the previous
            // layout instead of reallocating one per pixel of movement. The
            // quantization is visible as a sub-8px jitter of the expanded
            // player while resizing, which is imperceptible next to a
            // reallocated layout every frame.
            final isCompactLayout = isCompact || isMobile;
            final layoutPlayerWidth =
                (playerWidth / _layoutQuantum).round() * _layoutQuantum;
            final layoutScreenHeight =
                (screenHeight / _layoutQuantum).round() * _layoutQuantum;
            if (_cachedLayout == null ||
                _lastLayoutPlayerWidth != layoutPlayerWidth ||
                _lastLayoutScreenHeight != layoutScreenHeight ||
                _lastPadding != mediaPadding ||
                _lastIsCompact != isCompactLayout ||
                _lastLyricsValue != rawLyricsValue) {
              final rawLayout = PlayerLayoutCalculator.calculateExpandedLayout(
                playerWidth: layoutPlayerWidth,
                screenHeight: layoutScreenHeight,
                topPadding: topPadding,
                bottomPadding: bottomPadding,
                useFullWidth: isCompactLayout,
              );

              // Calculate how much to shift the player to the left to center the group
              final groupWidth = maxpanewidthValue * 2 + panegapValue;
              final groupLeft = (screenWidth - groupWidth) / 2;
              final playershiftValue = isDesktopLayoutMode
                  ? lerpDouble(0, groupLeft, rawLyricsValue)!
                  : 0.0;

              _cachedLayout = (
                art: rawLayout.art.shift(Offset(playershiftValue, 0)),
                info: rawLayout.info.shift(Offset(playershiftValue, 0)),
                seekbar: rawLayout.seekbar.shift(Offset(playershiftValue, 0)),
                controls: rawLayout.controls.shift(Offset(playershiftValue, 0)),
                actions: rawLayout.actions.shift(Offset(playershiftValue, 0)),
                shift: playershiftValue,
                groupLeft: groupLeft,
                maxPaneWidth: maxpanewidthValue,
                paneGap: panegapValue,
              );
              _cachedRawExpandedSpec = rawLayout;

              _lastLayoutPlayerWidth = layoutPlayerWidth;
              _lastLayoutScreenHeight = layoutScreenHeight;
              _lastPadding = mediaPadding;
              _lastIsCompact = isCompactLayout;
              _lastLyricsValue = rawLyricsValue;
            }

            final expandedLayout = _cachedLayout;
            final groupLeft = expandedLayout.groupLeft;
            final maxPaneWidth = expandedLayout.maxPaneWidth;
            final paneGap = expandedLayout.paneGap;
            // The unshifted spec is needed by the calculator for the lyrics
            // header target rect. The shift is on x only, and the lyrics rect
            // depends only on art.top (y) and info.right - info.left (invariant
            // under x-shift), so passing the unshifted spec is safe.
            final rawExpandedSpec = _cachedRawExpandedSpec!;

            final currentHeight = lerpDouble(_barHeight, screenHeight, value)!;
            final currentBottom = lerpDouble(
              widget.bottomOffset + margin,
              0,
              value,
            )!;

            // Calculate collapsed state values via the layout calculator.
            // `barSpec.outerMargin` is the single source of truth; before the
            // refactor this was `isMobile ? _compactMargin : _fullMargin`.
            final barLayout = PlayerLayoutCalculator.computeBarLayout(
              screenWidth: screenWidth,
              leftOffset: widget.leftOffset,
              isCompact: isCompact,
              spec: barSpec,
            );
            final collapsedWidth = barLayout.collapsedWidth;
            final collapsedLeft = barLayout.collapsedLeft;

            final currentWidth = lerpDouble(
              collapsedWidth,
              screenWidth,
              value,
            )!;

            final currentLeft = lerpDouble(collapsedLeft, 0, value)!;

            // Opacities
            final fullOpacity = ((value - 0.2) * 5).clamp(0.0, 1.0);

            // Art Layout
            final startArtTop =
                13.3; // Perfectly centered in 80px bar: (80-50)/2
            final baseArtTop = lerpDouble(
              startArtTop,
              expandedLayout.art.top,
              value,
            )!;
            final baseArtLeft = lerpDouble(
              startArtLeft,
              expandedLayout.art.left,
              value,
            )!;
            final baseArtSize = lerpDouble(
              _miniArtSize,
              expandedLayout.art.width,
              value,
            )!;

            final targetLyricsArtLeft = expandedLayout.info.left;
            final targetLyricsArtTop = expandedLayout.art.top;
            final targetLyricsArtSize = 56.0;

            final artTop = lerpDouble(
              baseArtTop,
              targetLyricsArtTop,
              lyricsValue,
            )!;
            final artLeft = lerpDouble(
              baseArtLeft,
              targetLyricsArtLeft,
              lyricsValue,
            )!;
            final artSize = lerpDouble(
              baseArtSize,
              targetLyricsArtSize,
              lyricsValue,
            )!;

            final targetLyricsInfoRect =
                PlayerLayoutCalculator.computeLyricsLayout(
                  expandedSpec: rawExpandedSpec,
                ).infoRect;

            // --- Visibility Interpolation ---
            final visibilityCurve = Curves.easeInOut;
            final visibilityValue = visibilityCurve.transform(
              _visibilityController.value,
            );
            final visibilityOffset =
                (1.0 - visibilityValue) * (currentHeight + 20.0);
            final effectiveBottom =
                currentBottom - visibilityOffset - _dragDownOffset;

            return Positioned(
              left: currentLeft,
              width: currentWidth,
              bottom: effectiveBottom,
              height: currentHeight,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: _handleDragStart,
                onVerticalDragUpdate: _handleDragUpdate,
                onVerticalDragEnd: _handleDragEnd,
                onTap: value == 0
                    ? () => _controller.animateTo(
                        1.0,
                        curve: Curves.fastLinearToSlowEaseIn,
                      )
                    : () {
                        if (audioSignal.showLyrics.value) {
                          _resetImmersionTimer();
                        }
                      },
                child: Material(
                  type: MaterialType.transparency,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(
                      lerpDouble(50, 0, value)!,
                    ),
                    child: RepaintBoundary(
                      child: BackdropFilter(
                        filter: settingsSignal.enableGlobalBlur.value
                            ? _kBlurOn
                            : _kBlurOff,
                        child: Container(
                          decoration: BoxDecoration(
                            color: Color.lerp(
                              context.tokens.playerBarBackground.withValues(
                                alpha: settingsSignal.enableGlobalBlur.value
                                    ? 0.67
                                    : 1.0,
                              ),
                              context.colorScheme.surface,
                              value,
                            ),
                            borderRadius: BorderRadius.circular(
                              lerpDouble(50, 0, value)!,
                            ),
                            border: Border.all(
                              color: Color.lerp(
                                Theme.of(
                                  context,
                                ).colorScheme.secondary.withValues(alpha: 0.15),
                                Colors.transparent,
                                value,
                              )!,
                              width: lerpDouble(2, 0, value)!,
                            ),
                            boxShadow: [
                              if (value > 0)
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.3),
                                  blurRadius: 10,
                                  offset: const Offset(0, -2),
                                ),
                            ],
                          ),
                          child: Stack(
                            children: [
                              // 2. Full Screen Background
                              if (currentSong != null)
                                _PlayerBackground(
                                  song: currentSong,
                                  opacity: fullOpacity,
                                  albumArt: _currentAlbumArt,
                                ),

                              Positioned.fill(
                                child: Stack(
                                  children: [
                                    // 2. Lyrics / Queue Layer
                                    // Lyrics/queue rendering lives in
                                    // `_LyricsQueueShell` so that animation ticks
                                    // don't tear down MobileLyricsView/QueueListCore
                                    // on every frame — the heavy subtrees stay
                                    // mounted under stable KeyedSubtree keys.
                                    // The wrapping SignalBuilder is required so the shell
                                    // rebuilds when either flag flips; the local
                                    // `_showQueue` flag inside the shell only
                                    // syncs inside `build`, so we must rebuild
                                    // the shell itself for the crossfade to flip.
                                    if (rawLyricsValue > 0)
                                      SignalBuilder(
                                        builder: (_) {
                                          audioSignal.showLyrics.value;
                                          audioSignal.showQueueInPlayer.value;
                                          return _LyricsQueueShell(
                                            currentSong: currentSong,
                                            isDesktopLayoutMode:
                                                isDesktopLayoutMode,
                                            screenWidth: screenWidth,
                                            expandedLayout: expandedLayout,
                                            groupLeft: groupLeft,
                                            maxPaneWidth: maxPaneWidth,
                                            paneGap: paneGap,
                                            showControls: _showControls,
                                            lyricsController: _lyricsController,
                                            onUserScrollBack:
                                                _resetImmersionTimer,
                                          );
                                        },
                                      ),

                                    // 3. Album Art
                                    Positioned(
                                      top: artTop,
                                      left: artLeft,
                                      width: artSize,
                                      height: artSize,
                                      child: SignalBuilder(
                                        builder: (context) {
                                          final position =
                                              audioSignal.position.value;
                                          return _buildMorphingArt(
                                            currentSong,
                                            value,
                                            artSize,
                                            isPlaying,
                                            duration,
                                            position,
                                          );
                                        },
                                      ),
                                    ),

                                    // 4. Song Info (Text)
                                    _buildMorphingText(
                                      value,
                                      lyricsValue,
                                      collapsedWidth,
                                      currentSong,
                                      isPlaying,
                                      expandedLayout.info,
                                      targetLyricsInfoRect,
                                      isCompact,
                                      isMobile,
                                    ),

                                    // 4. Playback Controls
                                    _buildMorphingControls(
                                      value,
                                      screenWidth,
                                      screenHeight,
                                      collapsedWidth,
                                      isPlaying,
                                      isCompact,
                                      expandedLayout.controls,
                                    ),

                                    // 5. Seekbar
                                    SignalBuilder(
                                      builder: (context) {
                                        final position =
                                            audioSignal.position.value;
                                        final lyrics =
                                            audioSignal.currentLyrics.value;
                                        final hasLyrics = lyrics != null;
                                        final showQueue =
                                            audioSignal.showQueueInPlayer.value;
                                        return _buildMorphingSeekbar(
                                          isMobile,
                                          value,
                                          lyricsValue,
                                          hasLyrics,
                                          showQueue,
                                          position,
                                          duration,
                                          screenWidth,
                                          expandedLayout.seekbar,
                                          isDesktopLayoutMode:
                                              isDesktopLayoutMode,
                                        );
                                      },
                                    ),

                                    // 6. Expanded Content (Actions)
                                    _buildMorphingActions(
                                      currentSong,
                                      value,
                                      expandedLayout.actions,
                                      collapsedWidth,
                                      isCompact,
                                      screenWidth,
                                      screenHeight,
                                    ),
                                  ],
                                ),
                              ),

                              // 7. Collapse Button
                              if (fullOpacity > 0)
                                Positioned(
                                  top: 8 + currentTopPadding,
                                  left: screenWidth / 2 - 24,
                                  child: Opacity(
                                    opacity: fullOpacity,
                                    child: IconButton(
                                      icon: Icon(
                                        Icons.keyboard_arrow_down,
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.secondary,
                                        size: 24,
                                      ),
                                      onPressed: () => _controller.animateTo(
                                        0.0,
                                        curve: Curves.fastLinearToSlowEaseIn,
                                      ),
                                    ),
                                  ),
                                ),

                              // 8. Reserved Space for Morphings (removed redundancy)
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildMorphingSeekbar(
    bool isMobile,
    double value,
    double lyricsValue,
    bool hasLyrics,
    bool showQueue,
    Duration position,
    Duration duration,
    double screenWidth,
    Rect targetRect, {
    bool isDesktopLayoutMode = false,
  }) {
    if (value < 0.9) return const SizedBox.shrink();

    // Fade out seekbar if lyrics or queue is showing
    final effectLyricsOpacity = isDesktopLayoutMode
        ? 0.0
        : (hasLyrics ? lyricsValue : 0.0);
    final effectQueueOpacity = isDesktopLayoutMode
        ? 0.0
        : (showQueue ? 1.0 : 0.0);
    final seekbarOpacity =
        ((value - 0.9) * 10).clamp(0.0, 1.0) *
        (1.0 - effectLyricsOpacity) *
        (1.0 - effectQueueOpacity);

    if (seekbarOpacity <= 0) return const SizedBox.shrink();

    // Interpolate
    // Start state isn't really visible, so we can just interpolate to target
    final currentTop = targetRect.top;
    final currentLeft = targetRect.left;
    final currentWidth = targetRect.width;

    return Positioned(
      top: currentTop,
      left: currentLeft,
      width: currentWidth,
      child: IgnorePointer(
        ignoring:
            value < 0.9 ||
            effectLyricsOpacity >
                0.5, // Only interactive when fully expanded and lyrics hidden
        child: Opacity(
          opacity: seekbarOpacity,
          child: Column(
            spacing: 8,
            children: [
              TweenAnimationBuilder<double>(
                duration: const Duration(milliseconds: 150),
                curve: Curves.easeIn,
                tween: Tween<double>(begin: 6.0, end: _isSeeking ? 14.0 : 6.0),
                builder: (context, height, child) {
                  final secondary = Theme.of(context).colorScheme.secondary;
                  return Stack(
                    alignment: Alignment.center,
                    children: [
                      SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: height,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 0,
                          ),
                          overlayShape: const RoundSliderOverlayShape(
                            overlayRadius: 6,
                          ),
                          activeTrackColor: secondary,
                          inactiveTrackColor: secondary.withValues(alpha: 0.3),
                          thumbColor: secondary,
                        ),
                        child: Slider(
                          value:
                              (position.inMilliseconds /
                                      (duration.inMilliseconds > 0
                                          ? duration.inMilliseconds
                                          : 1))
                                  .clamp(0.0, 1.0),
                          onChangeStart: (v) {
                            setState(() {
                              _isSeeking = true;
                            });
                          },
                          onChangeEnd: (v) {
                            setState(() {
                              _isSeeking = false;
                            });
                          },
                          onChanged: (v) {
                            final pos = v * duration.inMilliseconds;
                            audioSignal.seek(
                              Duration(milliseconds: pos.round()),
                            );
                          },
                        ),
                      ),
                      Positioned.fill(
                        child: IgnorePointer(
                          child: SignalBuilder(
                            builder: (_) {
                              final isBuffering = audioSignal.isBuffering.value;
                              return AnimatedOpacity(
                                duration: const Duration(milliseconds: 200),
                                opacity: isBuffering ? 1.0 : 0.0,
                                child: isBuffering
                                    ? _BufferingSeekbarSweep(
                                        animation: _bufferingSeekbarController,
                                        trackHeight: height,
                                        color: secondary,
                                      )
                                    : const SizedBox.shrink(),
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Text(
                    _formatDuration(position),
                    style: TextStyle(
                      color: Theme.of(
                        context,
                      ).colorScheme.secondary.withValues(alpha: 0.6),
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (_codecBitrate != null)
                    GestureDetector(
                      onTap: () => showPlaybackInfoSheet(context),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.secondary,
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: Theme.of(
                                context,
                              ).colorScheme.secondary.withValues(alpha: 0.2),
                            ),
                          ),
                          child: SignalBuilder(builder: (context) {
                            final quality =
                                audioSignal.servingQualityLabel.value;
                            final label = quality == null
                                ? _codecBitrate!
                                : '$quality | $_codecBitrate';
                            return Text(
                              label,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.onSecondary,
                                fontWeight: FontWeight.w900,
                                fontSize: 10,
                              ),
                            );
                          }),
                        ),
                      ),
                    ),
                  Text(
                    _formatDuration(duration),
                    style: TextStyle(
                      color: Theme.of(
                        context,
                      ).colorScheme.secondary.withValues(alpha: 0.6),
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMorphingText(
    double value,
    double lyricsValue,
    double collapsedWidth,
    Song? currentSong,
    bool isPlaying,
    Rect targetRect,
    Rect lyricsTargetRect,
    bool isCompact,
    bool isMobile,
  ) {
    final startArtLeft = isCompact
        ? (isMobile ? _compactPadding : _fullPadding)
        : _fullPadding + _leftControlsWidth + _artSpacing;

    final fixedStartLeft = startArtLeft + 50.0 + 16;
    final fixedStartHeight = 50.0; // Perfectly match art height
    final fixedStartTop = 13.0; // Perfectly centered in 80px bar: (80-50)/2

    // Calculate start width based on layout (Compact vs Full)
    final rightControlsWidth = isCompact
        ? 130.0 // Balanced buffer for mobile (100px controls + 30px buffer)
        : 300.0; // Balanced buffer for desktop (280px controls + padding + margin)
    final fixedStartWidth =
        (collapsedWidth - fixedStartLeft - rightControlsWidth).clamp(
          10.0,
          1200.0,
        );

    // Interpolation (Mini -> Expanded)
    final baseLeft = lerpDouble(fixedStartLeft, targetRect.left, value)!;
    final baseTop = lerpDouble(fixedStartTop, targetRect.top, value)!;
    final baseWidth = lerpDouble(fixedStartWidth, targetRect.width, value)!;
    final baseHeight = lerpDouble(fixedStartHeight, targetRect.height, value)!;

    // Interpolation (Expanded -> Lyrics Header)
    final currentLeft = lerpDouble(
      baseLeft,
      lyricsTargetRect.left,
      lyricsValue,
    )!;
    final currentTop = lerpDouble(baseTop, lyricsTargetRect.top, lyricsValue)!;
    final currentWidth = lerpDouble(
      baseWidth,
      lyricsTargetRect.width,
      lyricsValue,
    )!;
    final currentHeight = lerpDouble(
      baseHeight,
      lyricsTargetRect.height,
      lyricsValue,
    )!;

    // Text Styles (Mini -> Expanded)
    final baseTitleStyle = TextStyle.lerp(
      TextStyle(
        color: Theme.of(context).colorScheme.secondary,
        fontWeight: FontWeight.w500,
        fontSize: 14,
        height: 1.2,
      ),
      TextStyle(
        color: Theme.of(context).colorScheme.secondary,
        fontSize: 20,
        fontWeight: FontWeight.w600,
        height: 1.4,
      ),
      value,
    )!;

    final baseArtistStyle = TextStyle.lerp(
      TextStyle(
        color: Theme.of(context).colorScheme.secondary.withValues(alpha: 0.8),
        fontSize: 12,
        height: 1.2,
      ),
      TextStyle(
        color: Theme.of(context).colorScheme.secondary.withValues(alpha: 0.7),
        fontWeight: FontWeight.w500,
        fontSize: 16,
        height: 1.4,
      ),
      value,
    )!;

    // Morph to Lyrics Header Styles
    final lyricsTitleStyle = TextStyle(
      color: Theme.of(context).colorScheme.secondary,
      fontWeight: FontWeight.bold,
      fontSize: 20,
      height: 1.3,
    );
    final lyricsArtistStyle = TextStyle(
      color: Theme.of(context).colorScheme.secondary.withValues(alpha: 0.7),
      fontWeight: FontWeight.w500,
      fontSize: 16,
      height: 1.3,
    );

    final titleStyle = TextStyle.lerp(
      baseTitleStyle,
      lyricsTitleStyle,
      lyricsValue,
    )!;
    final artistStyle = TextStyle.lerp(
      baseArtistStyle,
      lyricsArtistStyle,
      lyricsValue,
    )!;

    return Positioned(
      left: currentLeft,
      top: currentTop,
      width: currentWidth,
      height: currentHeight,
      child: RepaintBoundary(
        child: Align(
          alignment: Alignment.centerLeft,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: value > 0.1
                    ? ShaderMask(
                        shaderCallback: (Rect bounds) {
                          return const LinearGradient(
                            begin: Alignment.centerLeft,
                            end: Alignment.centerRight,
                            colors: [Colors.black, Colors.transparent],
                            stops: [0.9, 1.0],
                          ).createShader(bounds);
                        },
                        blendMode: BlendMode.dstIn,
                        child: ClipRect(
                          child: _buildTextContent(
                            currentSong,
                            titleStyle,
                            artistStyle,
                            isPlaying,
                            value,
                          ),
                        ),
                      )
                    : _buildTextContent(
                        currentSong,
                        titleStyle,
                        artistStyle,
                        isPlaying,
                        value,
                      ),
              ),
              if (value > 0.5)
                Opacity(
                  opacity: ((value - 0.5) * 2).clamp(0.0, 1.0),
                  child: Padding(
                    padding: const EdgeInsets.only(left: 16),
                    child: SignalBuilder(
                      builder: (context) {
                        final isFav =
                            currentSong != null &&
                            audioSignal.isFavorite(currentSong.path);
                        return IconButton(
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                          icon: FaIcon(
                            isFav
                                ? FontAwesomeIcons.solidHeart
                                : FontAwesomeIcons.heart,
                            color: Theme.of(context).colorScheme.secondary,
                            size: 24,
                          ),
                          onPressed: () {
                            if (currentSong != null) {
                              audioSignal.toggleFavorite(currentSong.path);
                            }
                          },
                        );
                      },
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTextContent(
    Song? currentSong,
    TextStyle titleStyle,
    TextStyle artistStyle,
    bool isPlaying,
    double value,
  ) {
    final title = currentSong?.title ?? 'No song playing';

    return Column(
      spacing: value <= 0.5 ? 0 : 1,
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final textPainter = TextPainter(
              text: TextSpan(text: title, style: titleStyle),
              maxLines: 1,
              textDirection: TextDirection.ltr,
              textScaler: MediaQuery.textScalerOf(context),
            )..layout(maxWidth: double.infinity);

            if (textPainter.size.width <= constraints.maxWidth) {
              return Text(
                title,
                style: titleStyle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              );
            }

            return SizedBox(
              height:
                  (titleStyle.fontSize ?? 16.0) * (titleStyle.height ?? 1.2),
              child: isPlaying
                  ? Marquee(
                      text: title,
                      style: titleStyle,
                      scrollAxis: Axis.horizontal,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      blankSpace: 50.0,
                      velocity: 30.0,
                      pauseAfterRound: const Duration(seconds: 4),
                      startPadding: 0.0,
                      accelerationDuration: const Duration(milliseconds: 500),
                      accelerationCurve: Curves.linear,
                      decelerationDuration: const Duration(milliseconds: 500),
                      decelerationCurve: Curves.easeOut,
                    )
                  : Text(
                      title,
                      style: titleStyle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
            );
          },
        ),
        SizedBox(height: 6),
        Text(
          currentSong?.artist ?? '',
          style: artistStyle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }

  Widget _buildMorphingArt(
    Song? currentSong,
    double value,
    double artSize,
    bool isPlaying,
    Duration duration,
    Duration position,
  ) {
    final isYoutube = currentSong?.isYt ?? false;
    final ytThumbnailUrl = isYoutube
        ? youtubeDatasource.getCachedSongArtworkUrl(currentSong!)
        : null;

    return IgnorePointer(
      ignoring:
          value > 0.1 && value < 0.9, // Let controls catch hits during morph
      child: RepaintBoundary(
        child: Stack(
          alignment: Alignment.center,
          children: [
            // Circular Progress (mini bar only — fades out during morph)
            Opacity(
              opacity: (1.0 - value).clamp(0.0, 1.0),
              child: SizedBox(
                width: 50,
                height: 50,
                child: SignalBuilder(
                  builder: (_) {
                    final isBuffering = audioSignal.isBuffering.value;
                    final progress = duration.inMilliseconds > 0
                        ? position.inMilliseconds / duration.inMilliseconds
                        : 0.0;
                    return CustomPaint(
                      painter: _BufferingRingPainter(
                        progress: progress,
                        buffering: isBuffering,
                        bufferValue: _bufferingRingController,
                        color: Theme.of(
                          context,
                        ).colorScheme.secondary.withValues(alpha: 0.8),
                        backgroundColor: Theme.of(
                          context,
                        ).colorScheme.secondary.withValues(alpha: 0.2),
                      ),
                    );
                  },
                ),
              ),
            ),

            // Art / Play Button
            GestureDetector(
              onTap: () {
                if (value < 0.1) {
                  if (isPlaying) {
                    audioSignal.pause();
                  } else {
                    audioSignal.play();
                  }
                }
              },
              child: Hero(
                tag: 'player-artwork',
                child: Container(
                  width: lerpDouble(42, artSize, value),
                  height: lerpDouble(42, artSize, value),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(
                      lerpDouble(50, 8, value)!,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: 0.5 * value.clamp(0.0, 1.0),
                        ),
                        blurRadius: lerpDouble(0, 30, value)!,
                        offset: Offset(0, lerpDouble(0, 10, value)!),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(
                      lerpDouble(50, 8, value)!,
                    ),
                    child: isYoutube
                        ? (ytThumbnailUrl == null || ytThumbnailUrl.isEmpty)
                            ? Container(
                                color: Colors.grey[800],
                                child: Icon(
                                  Icons.music_note,
                                  color: Theme.of(context).colorScheme.onSurface,
                                ),
                              )
                            : Image.network(
                                ytThumbnailUrl,
                                fit: BoxFit.cover,
                                cacheWidth: 400,
                                cacheHeight: 400,
                                errorBuilder: (c, e, s) => Container(
                                  color: Colors.grey[800],
                                  child: Icon(
                                    Icons.music_note,
                                    color: Theme.of(context).colorScheme.onSurface,
                                  ),
                                ),
                              )
                        : _currentAlbumArt != null
                        ? Image.file(
                            _currentAlbumArt!,
                            fit: BoxFit.cover,
                            cacheWidth: 400,
                            cacheHeight: 400,
                          )
                        : Opacity(
                            opacity: (1.0 - value).clamp(0.0, 1.0),
                            child: Center(
                              child: FaIcon(
                                isPlaying
                                    ? FontAwesomeIcons.pause
                                    : FontAwesomeIcons.play,
                                color: Theme.of(context).colorScheme.secondary,
                                size: 14,
                              ),
                            ),
                          ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMorphingControls(
    double value,
    double screenWidth,
    double screenHeight,
    double collapsedWidth,
    bool isPlaying,
    bool isCompact,
    Rect targetRect,
  ) {
    // Detect if we're on mobile based on platform
    final isMobile = Platform.isAndroid || Platform.isIOS;

    final song = audioSignal.currentSong.value;
    final hasSong = song != null;
    final show = _showControls || value < 0.9;

    return SignalBuilder(
      builder: (context) {
        // Playback controls are now fixed as per user request
        final miniButtons = ['previous', 'play_pause', 'next'];
        final expandedButtons = ['previous', 'play_pause', 'next'];

        // Union layout for the Row (fixed controls)
        final allButtons = ['previous', 'play_pause', 'next'];

        // Start State (Mini)
        double startRight;
        double startLeft;
        double startTop = (isMobile ? _startTop - 1.0 : _startTop);
        double startWidth;

        if (isCompact) {
          startRight = 0.0;
          startWidth =
              (miniButtons.length * 48.0 + (miniButtons.length - 1) * 2.0)
                  .clamp(48.0, 200.0);
          startLeft = collapsedWidth - startRight - startWidth;
        } else {
          startLeft = 0;
          startWidth = _leftControlsWidth;
        }

        // Interpolate overall container
        final currentLeft = lerpDouble(startLeft, targetRect.left, value)!;
        final currentTop = lerpDouble(startTop, targetRect.top, value)!;
        final currentWidth = lerpDouble(startWidth, targetRect.width, value)!;

        // Button Spacing
        final buttonPadding = EdgeInsets.lerp(
          isMobile
              ? EdgeInsets.zero
              : const EdgeInsets.symmetric(horizontal: 8),
          const EdgeInsets.symmetric(horizontal: 28, vertical: 8),
          value,
        )!;

        return Positioned(
          top: currentTop,
          left: currentLeft,
          width: currentWidth,
          height: lerpDouble(_barHeight, targetRect.height, value),
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 300),
            opacity: show ? 1.0 : 0.0,
            child: IgnorePointer(
              ignoring: !show,
              child: Listener(
                onPointerDown: (_) => _resetImmersionTimer(),
                child: RepaintBoundary(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (final buttonId in allButtons) ...[
                        Builder(
                          builder: (context) {
                            final inMini = miniButtons.contains(buttonId);
                            final inExpanded = expandedButtons.contains(
                              buttonId,
                            );

                            // Calculate opacity
                            double opacity;
                            if (inMini && inExpanded) {
                              opacity = 1.0; // Always visible
                            } else if (inMini) {
                              opacity = (1.0 - value * 2).clamp(
                                0.0,
                                1.0,
                              ); // Fade out
                            } else {
                              opacity = ((value - 0.5) * 2).clamp(
                                0.0,
                                1.0,
                              ); // Fade in
                            }

                            if (opacity <= 0) return const SizedBox.shrink();

                            // Calculate size
                            final miniSize = inMini
                                ? (isCompact && buttonId == 'play_pause'
                                      ? 0.0
                                      : 24.0)
                                : 0.0;
                            final expandedSize = inExpanded
                                ? (buttonId == 'play_pause' ? 56.0 : 40.0)
                                : 0.0;
                            final size = lerpDouble(
                              miniSize,
                              expandedSize,
                              value,
                            )!;

                            if (size < 1) return const SizedBox.shrink();

                            return Opacity(
                              opacity: opacity,
                              child: _buildPlayerButtonById(
                                context: context,
                                id: buttonId,
                                iconSize: size,
                                isPlaying: isPlaying,
                                hasSong: hasSong,
                                buttonPadding: buttonPadding,
                                isCompact: isCompact,
                                value: value,
                                screenWidth: screenWidth,
                                screenHeight: screenHeight,
                              ),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPlayerButtonById({
    required BuildContext context,
    required String id,
    required double iconSize,
    required bool isPlaying,
    required bool hasSong,
    required EdgeInsets buttonPadding,
    required bool isCompact,
    required double value,
    required double screenWidth,
    required double screenHeight,
  }) {
    final color = hasSong
        ? Theme.of(context).colorScheme.secondary
        : Theme.of(context).colorScheme.secondary.withValues(alpha: 0.5);

    switch (id) {
      case 'previous':
        return IconButton(
          padding: buttonPadding,
          constraints: isCompact ? const BoxConstraints() : null,
          splashColor: value > 0.05 ? Colors.transparent : null,
          highlightColor: value > 0.05 ? Colors.transparent : null,
          hoverColor: value > 0.05 ? Colors.transparent : null,
          icon: FaIcon(
            FontAwesomeIcons.backwardStep,
            color: color,
            size: iconSize,
          ),
          onPressed: hasSong ? audioSignal.skipPrevious : null,
        );
      case 'play_pause':
        return Container(
          alignment: Alignment.center,
          padding: EdgeInsets.symmetric(
            horizontal: Platform.isAndroid || Platform.isIOS
                ? lerpDouble(0, 6, value)!
                : 6,
          ),
          child: IconButton(
            padding: buttonPadding,
            constraints: isCompact ? const BoxConstraints() : null,
            splashColor: value > 0.05 ? Colors.transparent : null,
            highlightColor: value > 0.05 ? Colors.transparent : null,
            hoverColor: value > 0.05 ? Colors.transparent : null,
            icon: FaIcon(
              isPlaying ? FontAwesomeIcons.pause : FontAwesomeIcons.play,
              color: color,
              size: iconSize,
            ),
            onPressed: hasSong
                ? () {
                    if (isPlaying) {
                      audioSignal.pause();
                    } else {
                      audioSignal.play();
                    }
                  }
                : null,
          ),
        );
      case 'next':
        return IconButton(
          padding: buttonPadding,
          constraints: isCompact ? const BoxConstraints() : null,
          splashColor: value > 0.05 ? Colors.transparent : null,
          highlightColor: value > 0.05 ? Colors.transparent : null,
          hoverColor: value > 0.05 ? Colors.transparent : null,
          icon: FaIcon(
            FontAwesomeIcons.forwardStep,
            color: color,
            size: iconSize,
          ),
          onPressed: hasSong ? audioSignal.skipNext : null,
        );
      default:
        // Delegate to the existing actions builder for shuffle, repeat, etc.
        return _buildActionById(
          context: context,
          id: id,
          iconSize: iconSize,
          screenWidth: screenWidth,
          screenHeight: screenHeight,
          currentSong: audioSignal.currentSong.value,
          isExpanded: false,
        );
    }
  }

  Widget _buildMorphingActions(
    Song? currentSong,
    double value,
    Rect targetRect,
    double collapsedWidth,
    bool isCompact,
    double screenWidth,
    double screenHeight,
  ) {
    return SignalBuilder(
      builder: (context) {
        // Start State (Desktop Bar)
        // Right aligned: Shuffle, Repeat, List, More
        // Total width approx: 4 * 40 (icon + padding) + 3 * 12 (gap) = 160 + 36 = 196
        // Start Right = 20
        // Start Top = (80 - 48) / 2 = 16

        final startRight = 16.0;
        final startTop = 16.0; // (80 - 48) / 2

        // IconButton is usually 48x48, spacing is 12
        final actionsCount = settingsSignal.playerBarActions.value.length;
        final maxActionsWidth = isCompact ? (collapsedWidth * 0.45) : 600.0;
        final startWidth = (actionsCount * 48.0 + (actionsCount - 1) * 12.0)
            .clamp(0.0, maxActionsWidth);
        final startLeft = collapsedWidth - startRight - startWidth;

        // End State (Expanded)
        // TargetRect is bottom anchored

        // Interpolate Position
        final currentLeft = lerpDouble(startLeft, targetRect.left, value)!;
        final currentTop = lerpDouble(startTop, targetRect.top, value)!;
        final currentWidth = lerpDouble(startWidth, targetRect.width, value)!;
        final currentHeight = lerpDouble(48, targetRect.height, value)!;

        // Opacity for Actions (Always visible on large Desktop bar, fade in on Compact/Mobile)
        final actionsOpacity = isCompact ? value : 1.0;

        // Interpolate Icon Size
        final iconSize = lerpDouble(24, 24, value)!;

        // Interpolate Spacing
        final spacing = lerpDouble(12, 18, value)!;

        final show = _showControls || value < 0.9;

        return Positioned(
          top: currentTop,
          left: currentLeft,
          width: currentWidth,
          height: currentHeight,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 150),
            opacity: show ? actionsOpacity : 0.0,
            child: IgnorePointer(
              ignoring: (isCompact && value < 0.05) || !show,
              child: Listener(
                onPointerDown: (_) => _resetImmersionTimer(),
                child: Stack(
                  alignment: Alignment.bottomCenter, // Align to bottom
                  children: [
                    // Action Buttons (Pinned to bottom)
                    Positioned(
                      bottom: lerpDouble(0, 8, value)!,
                      left: 0,
                      right: 0,
                      height: 48,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          for (int i = 0; i < actionsCount; i++) ...[
                            if (i > 0) SizedBox(width: spacing),
                            _buildActionById(
                              context: context,
                              id: settingsSignal.playerBarActions.value[i],
                              iconSize: iconSize,
                              screenWidth: screenWidth,
                              screenHeight: screenHeight,
                              currentSong: currentSong,
                              isExpanded: value >= 1.0,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  // ─────────────────────────────────────────────────────────────────────────────
  // Lyrics / Queue rendering now lives in `_LyricsQueueShell` (top-level, above
  // `_MorphingPlayerState`). It owns the AnimatedCrossFade + heavy subtrees so
  // that animation ticks only rebuild the outer Opacity/Positioned layer; the
  // underlying MobileLyricsView and QueueListCore are element-matched via
  // KeyedSubtree and survive the crossfade.
  // ─────────────────────────────────────────────────────────────────────────────

  Widget _buildActionById({
    required BuildContext context,
    required String id,
    required double iconSize,
    required double screenWidth,
    required double screenHeight,
    Song? currentSong,
    bool isExpanded = true,
  }) {
    switch (id) {
      case 'shuffle':
        return SignalBuilder(
          builder: (context) {
            final isShuffle = q.queueSignal.isShuffleEnabled.value;
            return IconButton(
              icon: FaIcon(
                FontAwesomeIcons.shuffle,
                color: isShuffle
                    ? Theme.of(context).colorScheme.secondary
                    : Theme.of(
                        context,
                      ).colorScheme.secondary.withValues(alpha: 0.4),
                size: iconSize,
              ),
              onPressed: audioSignal.toggleShuffle,
            );
          },
        );
      case 'repeat':
        return SignalBuilder(
          builder: (context) {
            final mode = audioSignal.repeatMode.value;
            final isNone = mode == AudioServiceRepeatMode.none;
            final isOne = mode == AudioServiceRepeatMode.one;
            return IconButton(
              icon: Stack(
                alignment: Alignment.center,
                children: [
                  FaIcon(
                    FontAwesomeIcons.repeat,
                    color: !isNone
                        ? Theme.of(context).colorScheme.secondary
                        : Theme.of(
                            context,
                          ).colorScheme.secondary.withValues(alpha: 0.4),
                    size: iconSize,
                  ),
                  if (isOne)
                    Positioned(
                      bottom: -2,
                      right: -2,
                      child: Container(
                        padding: const EdgeInsets.all(1),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surface,
                          shape: BoxShape.circle,
                        ),
                        child: Text(
                          '1',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: Theme.of(context).colorScheme.secondary,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              onPressed: audioSignal.toggleRepeat,
            );
          },
        );
      case 'lyrics':
        return SignalBuilder(
          builder: (context) {
            final showLyrics = audioSignal.showLyrics.value;
            final showQueue = audioSignal.showQueueInPlayer.value;
            return IconButton(
              icon: FaIcon(
                FontAwesomeIcons.music,
                color: showLyrics
                    ? Theme.of(context).colorScheme.primary
                    : Theme.of(context).colorScheme.secondary,
                size: iconSize,
              ),
              onPressed: () {
                if (!isExpanded) {
                  showLyricsSheet(context);
                } else if (showLyrics) {
                  audioSignal.showLyrics.value = false;
                } else if (showQueue) {
                  audioSignal.showQueueInPlayer.value = false;
                  audioSignal.showLyrics.value = true;
                } else {
                  audioSignal.showLyrics.value = true;
                }
              },
            );
          },
        );
      case 'queue':
        return SignalBuilder(
          builder: (context) {
            final showLyrics = audioSignal.showLyrics.value;
            final showQueue = audioSignal.showQueueInPlayer.value;
            return IconButton(
              icon: FaIcon(
                FontAwesomeIcons.listUl,
                color: showQueue
                    ? Theme.of(context).colorScheme.primary
                    : Theme.of(context).colorScheme.secondary,
                size: iconSize,
              ),
              onPressed: () {
                if (!isExpanded) {
                  showQueueSheet(context);
                } else if (showQueue) {
                  audioSignal.showQueueInPlayer.value = false;
                } else if (showLyrics) {
                  audioSignal.showLyrics.value = false;
                  audioSignal.showQueueInPlayer.value = true;
                } else {
                  audioSignal.showQueueInPlayer.value = true;
                }
              },
            );
          },
        );
      case 'more':
        return IconButton(
          icon: FaIcon(
            FontAwesomeIcons.ellipsis,
            color: Theme.of(context).colorScheme.secondary,
            size: iconSize,
          ),
          onPressed: () {
            if (currentSong != null) {
              showSongMoreActionsSheet(
                context: context,
                song: currentSong,
                albumArt: _currentAlbumArt,
              );
            }
          },
        );
      case 'add_to_playlist':
        return IconButton(
          icon: Icon(
            Icons.playlist_add,
            color: Theme.of(context).colorScheme.secondary,
            size: iconSize + 4,
          ),
          onPressed: currentSong != null
              ? () => PlaylistPickerDialog.show(context, song: currentSong)
              : null,
        );
      case 'play_next':
        return IconButton(
          icon: Icon(
            Icons.playlist_play,
            color: Theme.of(context).colorScheme.secondary,
            size: iconSize + 4,
          ),
          onPressed: currentSong != null
              ? () => audioSignal.playNext(currentSong)
              : null,
        );
      case 'add_to_queue':
        return IconButton(
          icon: Icon(
            Icons.queue_music,
            color: Theme.of(context).colorScheme.secondary,
            size: iconSize + 4,
          ),
          onPressed: currentSong != null
              ? () => audioSignal.addToQueue(currentSong)
              : null,
        );
      case 'go_to_album':
        return IconButton(
          icon: Icon(
            Icons.album_outlined,
            color: Theme.of(context).colorScheme.secondary,
            size: iconSize + 4,
          ),
          onPressed: () {},
        );
      case 'go_to_artist':
        return IconButton(
          icon: Icon(
            Icons.person_outline,
            color: Theme.of(context).colorScheme.secondary,
            size: iconSize + 4,
          ),
          onPressed: () {},
        );
      case 'info':
        return IconButton(
          icon: Icon(
            Icons.info_outline,
            color: Theme.of(context).colorScheme.secondary,
            size: iconSize + 4,
          ),
          onPressed: currentSong != null
              ? () => showSongInfoDialog(context, currentSong)
              : null,
        );
      case 'share':
        return IconButton(
          icon: Icon(
            Icons.share_outlined,
            color: Theme.of(context).colorScheme.secondary,
            size: iconSize + 4,
          ),
          onPressed: currentSong != null
              ? () async {
                  try {
                    await shareIntentService.shareSong(currentSong);
                    ToastService.show(
                      currentSong.isYt
                          ? 'Link copied to clipboard'
                          : 'File path copied to clipboard',
                      variant: AppToastVariant.success,
                    );
                  } catch (_) {
                    // Silent: share is best-effort.
                  }
                }
              : null,
        );
      case 'sleep_timer':
        return SignalBuilder(
          builder: (context) {
            final remaining = audioSignal.sleepTimerRemaining.value;
            final hasTimer = remaining != null;
            final formatted = hasTimer ? _formatDuration(remaining) : '';
            return IconButton(
              icon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.timer_outlined,
                    color: hasTimer
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(
                            context,
                          ).colorScheme.secondary.withValues(alpha: 0.4),
                    size: iconSize + 4,
                  ),
                  if (formatted.isNotEmpty) ...[
                    const SizedBox(width: 4),
                    Text(
                      formatted,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
              onPressed: () => showSleepTimerDialog(context),
            );
          },
        );
      case 'speed':
        return SignalBuilder(
          builder: (context) {
            final speed = settingsSignal.playbackSpeed.value;
            final pitch = settingsSignal.playbackPitch.value;
            final isModified = speed != 1.0 || pitch != 1.0;
            if (isModified) {
              // Show the value that actually changed; pitch-only
              // changes would otherwise display "1x".
              final displayed = speed != 1.0 ? speed : pitch;
              final numberText = displayed
                  .toStringAsFixed(2)
                  .replaceAll(RegExp(r'0+$'), '')
                  .replaceAll(RegExp(r'\.$'), '');
              return IconButton(
                icon: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: numberText,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const TextSpan(
                        text: 'x',
                        style: TextStyle(fontWeight: FontWeight.w400),
                      ),
                    ],
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.secondary,
                      fontSize: 16,
                      letterSpacing: -1.25,
                    ),
                  ),
                ),
                onPressed: () => showPlaybackSpeedDialog(context),
              );
            }
            return IconButton(
              icon: Icon(
                Icons.speed,
                color: Theme.of(
                  context,
                ).colorScheme.secondary.withValues(alpha: 0.4),
                size: iconSize + 4,
              ),
              onPressed: () => showPlaybackSpeedDialog(context),
            );
          },
        );
      case 'remove_from_playlist':
        return IconButton(
          icon: Icon(
            Icons.playlist_remove,
            color: Theme.of(context).colorScheme.secondary,
            size: iconSize + 4,
          ),
          onPressed: () {
            // How do we know which playlist we are in?
            // currentPlaylist signal holds it if we played from a playlist
            final playlist = audioSignal.currentPlaylist.value;
            if (playlist != null && currentSong != null) {
              audioSignal.removeSongFromPlaylist(playlist.id, currentSong.path);
            }
          },
        );
      default:
        return const SizedBox.shrink();
    }
  }
}

class _PlayerBackground extends StatelessWidget {
  final Song song;
  final double opacity;
  final File? albumArt;

  const _PlayerBackground({
    required this.song,
    required this.opacity,
    this.albumArt,
  });

  @override
  Widget build(BuildContext context) {
    if (opacity <= 0) return const SizedBox.shrink();

    return Positioned.fill(
      child: Opacity(
        opacity: opacity,
        child: RepaintBoundary(
          child: SignalBuilder(
            builder: (context) {
              final isBlurEnabled = settingsSignal.enableGlobalBlur.value;
              final dominant = audioSignal.dominantColor.value;
              final muted = audioSignal.mutedColor.value;

              return Stack(
                children: [
                  // 1. Image Background (Blurred)
                  if (isBlurEnabled)
                    Positioned.fill(
                      child: RepaintBoundary(
                        child: ImageFiltered(
                          imageFilter: ImageFilter.blur(sigmaX: 25, sigmaY: 25),
                          child: _buildBackgroundImage(context),
                        ),
                      ),
                    ),

                  // 2. Gradient Overlay / Main Background
                  Positioned.fill(
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: _getBackgroundColors(
                            context,
                            isBlurEnabled,
                            dominant,
                            muted,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildBackgroundImage(BuildContext context) {
    if (song.isYt) {
      final url = youtubeDatasource.getCachedSongArtworkUrl(song);
      if (url.isEmpty) {
        return Container(color: Theme.of(context).colorScheme.surface);
      }
      return Image.network(
        url,
        fit: BoxFit.cover,
        cacheWidth: 256,
        cacheHeight: 256,
        errorBuilder: (c, e, s) =>
            Container(color: Theme.of(context).colorScheme.surface),
      );
    } else if (albumArt != null) {
      return Image.file(
        albumArt!,
        fit: BoxFit.cover,
        cacheWidth: 256,
        cacheHeight: 256,
      );
    }
    return Container(color: Theme.of(context).colorScheme.surface);
  }

  List<Color> _getBackgroundColors(
    BuildContext context,
    bool isBlurEnabled,
    Color? dominant,
    Color? muted,
  ) {
    if (!isBlurEnabled && dominant != null && muted != null) {
      return [dominant.withValues(alpha: 0.8), muted.withValues(alpha: 0.95)];
    }
    return [
      Theme.of(context).colorScheme.surface.withValues(alpha: 0.5),
      Theme.of(context).colorScheme.surface.withValues(alpha: 0.9),
    ];
  }
}

/// Indeterminate gradient sweep that overlays the expanded seekbar track
/// while the audio handler is buffering. The sweep loops left-to-right and
/// fades with the SeekbarOpacity from the parent.
class _BufferingSeekbarSweep extends StatelessWidget {
  const _BufferingSeekbarSweep({
    required this.animation,
    required this.trackHeight,
    required this.color,
  });

  final Animation<double> animation;
  final double trackHeight;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: animation,
        builder: (context, _) {
          // Slide a soft highlight across the entire track width.
          final t = animation.value;
          return Align(
            alignment: Alignment.center,
            child: SizedBox(
              height: trackHeight,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(trackHeight / 2),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final w = constraints.maxWidth;
                    // Gradient band is ~40% of width; position -0.4 .. 1.0.
                    final dx = -0.4 + 1.4 * t;
                    return Stack(
                      children: [
                        Positioned(
                          left: dx * w,
                          top: 0,
                          bottom: 0,
                          width: w * 0.4,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  color.withValues(alpha: 0.0),
                                  color.withValues(alpha: 0.55),
                                  color.withValues(alpha: 0.0),
                                ],
                                stops: const [0.0, 0.5, 1.0],
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Renders the mini player-bar's circular progress with an optional
/// indeterminate highlight arc that travels around the ring while buffering.
class _BufferingRingPainter extends CustomPainter {
  _BufferingRingPainter({
    required this.progress,
    required this.buffering,
    required this.bufferValue,
    required this.color,
    required this.backgroundColor,
  }) : super(repaint: buffering ? bufferValue : null);

  final double progress; // 0..1
  final bool buffering;
  final Animation<double> bufferValue; // 0..1
  final Color color;
  final Color backgroundColor;

  static const double _strokeWidth = 3;
  static const double _highlightSpan = 0.35; // fraction of full circle

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = (size.shortestSide - _strokeWidth) / 2;

    final bg = Paint()
      ..color = backgroundColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = _strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, radius, bg);

    if (radius <= 0) return;

    final rect = Rect.fromCircle(center: center, radius: radius);

    final valuePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = _strokeWidth
      ..strokeCap = StrokeCap.round;
    final sweep = (progress.clamp(0.0, 1.0)) * 6.2831853;
    if (sweep > 0) {
      canvas.drawArc(rect, -1.5707963, sweep, false, valuePaint);
    }

    if (buffering) {
      final start =
          (bufferValue.value * 2.0 - 0.35).clamp(0.0, 1.0) * 6.2831853;
      final span = _highlightSpan * 6.2831853;
      final highlight = Paint()
        ..color = color.withValues(alpha: 1.0)
        ..style = PaintingStyle.stroke
        ..strokeWidth = _strokeWidth
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(rect, -1.5707963 + start, span, false, highlight);
    }
  }

  @override
  bool shouldRepaint(covariant _BufferingRingPainter old) =>
      old.progress != progress ||
      old.buffering != buffering ||
      old.color != color ||
      old.backgroundColor != backgroundColor;
}

/// The codec/bitrate badge text for [song].
///
/// [codec] and [kbps] come from the engine's stats when they are readable.
/// [average] marks a bitrate derived from the track's size over its length
/// rather than one the stream stated, so it is shown as approximate.
/// The fallback never prints a raw streaming id as a "codec": a local file
/// falls back to its extension, a stream to its provider name.
String codecBadgeLabel(
  Song song, {
  String? codec,
  int? kbps,
  bool average = false,
}) {
  final String fallbackCodec;
  if (song.isStreaming) {
    fallbackCodec = song.isYt ? 'YouTube' : 'Stream';
  } else {
    final ext = p.extension(song.path).replaceFirst('.', '').toUpperCase();
    fallbackCodec = ext.isEmpty ? 'Audio' : ext;
  }
  final shown = kbps == null ? '--' : average ? '~$kbps' : '$kbps';
  return '${codec ?? fallbackCodec} | ${shown}Kbps';
}
