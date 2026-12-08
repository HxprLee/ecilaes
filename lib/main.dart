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

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:flutter_single_instance/flutter_single_instance.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:romanize/romanize.dart';
import 'router.dart';

import 'package:audio_service/audio_service.dart';
import 'services/audio_handler.dart';
import 'services/platform_service.dart';
import 'services/mpris_helper.dart';
import 'services/streaming/provider_registry.dart';
import 'services/streaming/youtube_stream_service.dart';
import 'models/song.dart';
import 'services/youtube_datasource.dart';
import 'package:ecilaes/theme/app_theme_builder.dart';
import 'utils/platform_utils.dart';

import 'signals/audio_signal.dart';
import 'signals/settings_signal.dart';
import 'widgets/components/app_toast.dart';
import 'widgets/debug/debug_nav_overlay.dart';

late AudioHandler _audioHandler;

Future<void> main() async {
  debugPrint('APP_START: Starting main()');
  // Ensure widgets are initialized
  WidgetsFlutterBinding.ensureInitialized();
  debugPrint('APP_START: Widgets initialized');

  // Explicitly register framework back handling for Android predictive back
  // gesture API. Required when using a cached engine (audio_service) — the
  // default registration in WidgetFlutterBinding may not propagate correctly.
  if (!kIsWeb && Platform.isAndroid) {
    SystemNavigator.setFrameworkHandlesBack(true);
  }

  // Initialize Navigation Listener
  initNavigationListener();

  // Initialize Signals (Load settings early for single instance check)
  await settingsSignal.loadSettings();

  // Preload romanization dictionaries
  TextRomanizer.ensureInitialized();

  // Single Instance Support
  if (isDesktop && settingsSignal.useSingleInstance.value) {
    final isFirstInstance = await FlutterSingleInstance().isFirstInstance();
    if (!isFirstInstance) {
      debugPrint(
        'APP_START: Another instance is running. Bringing to front and exiting.',
      );
      await FlutterSingleInstance().focus();
      exit(0);
    }
  }

  // Initialize platform-specific features (Desktop only)
  await PlatformService().init();

  // Register streaming providers with the central registry.
  providerRegistry.register(
    SongSource.youtubeMusic,
    youtubeDatasource,
    youtubeStreamService,
  );

  // Initialize the streaming provider.
  // NOT awaited: YoutubeDatasource.init() performs a network request, and
  // every public method already awaits init() itself. Awaiting it here
  // delays the first frame by the whole request.
  unawaited(youtubeDatasource.init());

  debugPrint('APP_START: Initializing AudioService');
  // Register MPRIS on Linux before AudioService init so the platform is wired up
  registerMprisService();
  _audioHandler = await AudioService.init(
    builder: () => MyAudioHandler(),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'com.example.ecilaes.channel.audio',
      androidNotificationChannelName: 'Music Playback',
    ),
  );
  debugPrint('APP_START: AudioService initialized');

  // Request Android Permissions
  await requestAndroidPermissions();

  // Initialize Audio Signal
  await audioSignal.init(_audioHandler);

  // Configure System UI for Edge-to-Edge
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      statusBarColor: Colors.transparent,
    ),
  );

  debugPrint('APP_START: Running app');
  runApp(const MusicApp());

  // Bitsdojo Window Initialization
  if (isDesktop) {
    doWhenWindowReady(() {
      const initialSize = Size(1280, 720);
      appWindow.minSize = const Size(400, 600);
      appWindow.size = initialSize;
      appWindow.alignment = Alignment.center;
      appWindow.title = "Ecilaes";
      appWindow.show();
    });
  }
}

Future<void> requestAndroidPermissions() async {
  if (Platform.isAndroid) {
    Map<Permission, PermissionStatus> statuses = await [
      Permission.audio,
      Permission.storage,
      Permission.notification,
    ].request();

    debugPrint('Android Permissions: $statuses');
  }
}

class MusicApp extends StatelessWidget {
  const MusicApp({super.key});

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(builder: (context) {
      final textScale = settingsSignal.textScaleFactor.value;
      final useCustomFont = settingsSignal.useCustomFont.value;

      return MaterialApp.router(
        title: 'Ecilaes',
        debugShowCheckedModeBanner: false,
        scrollBehavior: const _TouchScrollBehavior(),
        routerConfig: router,
        theme: AppThemeBuilder.buildLight(
          settingsSignal.themeStyle.value,
          fontFamily: useCustomFont ? 'Iosevka Nerd Font' : null,
          seedColor: audioSignal.dynamicThemeSeed.value,
          isDesktop: isDesktop,
          desktopTransparency: settingsSignal.enableWindowTransparency.value,
        ),
        darkTheme: AppThemeBuilder.buildDark(
          settingsSignal.themeStyle.value,
          fontFamily: useCustomFont ? 'Iosevka Nerd Font' : null,
          seedColor: audioSignal.dynamicThemeSeed.value,
          isDesktop: isDesktop,
          desktopTransparency: settingsSignal.enableWindowTransparency.value,
        ),
        themeMode: settingsSignal.themeMode.value,
        builder: (context, child) {
          return ScrollConfiguration(
            behavior: const _TouchScrollBehavior(),
            child: MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
                child: AppToastHost(
                  child: Stack(
                    children: [
                      child!,
                      if (kDebugMode) const DebugNavOverlay(),
                    ],
                  ),
              ),
            ),
          );
        },
      );
    });
  }
}

/// Custom scroll behavior that enables touch-based drag scrolling on desktop.
/// By default, Flutter desktop only allows mouse-based scrolling (scroll wheel).
class _TouchScrollBehavior extends MaterialScrollBehavior {
  const _TouchScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.unknown,
  };

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    return const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics());
  }
}
