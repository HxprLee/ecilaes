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
import 'package:flutter/services.dart';
import '../../signals/shell_layout_signal.dart';
import '../../services/navigation/back_handler.dart';
import '../../widgets/sidebar.dart';
import '../../widgets/morphing_player.dart';
import '../../widgets/components/window_title_bar.dart';

class HomeShellDesktop extends StatefulWidget {
  final Widget child;
  const HomeShellDesktop({super.key, required this.child});

  @override
  State<HomeShellDesktop> createState() => _HomeShellDesktopState();
}

class _HomeShellDesktopState extends State<HomeShellDesktop> {
  final GlobalKey _playerKey = GlobalKey();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _isSidebarCollapsed = false;
  double? _lastWidth;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final width = MediaQuery.of(context).size.width;

    bool? newCollapsed;
    if (_lastWidth == null) {
      newCollapsed = width < 1200;
    } else {
      if (_lastWidth! >= 1200 && width < 1200) {
        newCollapsed = true;
      } else if (_lastWidth! < 1200 && width >= 1200) {
        newCollapsed = false;
      }
    }
    _lastWidth = width;
    if (newCollapsed != null && newCollapsed != _isSidebarCollapsed) {
      setState(() {
        _isSidebarCollapsed = newCollapsed!;
      });
    }
  }

  void _toggleSidebar() {
    setState(() {
      _isSidebarCollapsed = !_isSidebarCollapsed;
    });
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;
    final isSmallScreen = screenWidth < 1000;
    const headerHeight = 80.0;

    const collapsedWidth = 70.0 + 16.0;
    const expandedWidth = 250.0 + 16.0;

    double contentLeftOffset;
    if (isSmallScreen) {
      contentLeftOffset = collapsedWidth;
    } else {
      contentLeftOffset = _isSidebarCollapsed ? collapsedWidth : expandedWidth;
    }

    // Publish the sidebar's effective width so widgets mounted above the
    // Navigator (e.g. the toast host) can dodge it. Done in a post-frame
    // callback to avoid mutating signals during build.
    //
    // The width only changes at the collapsed/expanded breakpoints, but this
    // callback runs on every frame the shell rebuilds. Guarding the write
    // keeps a resize from waking every `SignalBuilder` that reads
    // `sidebarWidth` for no reason.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (shellLayoutSignal.sidebarWidth.value == contentLeftOffset) return;
      shellLayoutSignal.setSidebarWidth(contentLeftOffset);
    });

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.light,
        systemNavigationBarDividerColor: Colors.transparent,
      ),
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          if (didPop) return;
          appBackHandler.invoke(context);
        },
        child: Scaffold(
          key: _scaffoldKey,
          extendBody: true,
          body: Stack(
            children: [
              AnimatedPositioned(
                duration: const Duration(milliseconds: 300),
                curve: Curves.easeInOutCubic,
                left: contentLeftOffset,
                top: 0,
                right: 0,
                bottom: 0,
                child: ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context),
                  child: widget.child,
                ),
              ),
              AnimatedPositioned(
                duration: const Duration(milliseconds: 300),
                curve: Curves.easeInOutCubic,
                top: 0,
                left: 0,
                right: 0,
                height: headerHeight,
                child: WindowTitleBar(leftOffset: contentLeftOffset),
              ),
              // Sidebar always above player; z-order handled by paint order
              Positioned(
                key: const ValueKey('sidebar'),
                left: 0,
                top: 0,
                bottom: 0,
                child: Sidebar(
                  isCollapsed: _isSidebarCollapsed,
                  onToggle: _toggleSidebar,
                ),
              ),
              // Player is a stable widget keyed by `_playerKey`. Lifted out
              // of the previous SignalBuilder so it isn't rebuilt on every sidebar
              // layout change or signal write from this shell.
              MorphingPlayer(
                key: _playerKey,
                leftOffset: contentLeftOffset,
                bottomOffset: 0.0,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
