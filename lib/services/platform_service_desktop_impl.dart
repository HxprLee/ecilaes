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
import 'package:material_ui/material_ui.dart';
import 'package:flutter_acrylic/flutter_acrylic.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:nativeapi/nativeapi.dart' as native;
import 'package:window_manager/window_manager.dart';
import 'package:signals/signals_flutter.dart';
import 'package:dart_discord_presence/dart_discord_presence.dart';
import '../signals/audio_signal.dart';
import '../signals/settings_signal.dart';
import 'platform_service.dart';
import 'discord_rpc_service_io.dart';

class _AppWindowListener extends WindowListener {
  @override
  Future<void> onWindowClose() async {
    audioSignal.stop();
    await audioSignal.disposePlayer();
    try {
      await DiscordRpcService().dispose();
    } catch (_) {
      // Don't block shutdown on a misbehaving RPC client.
    }
    try {
      await PlatformService().dispose();
    } catch (_) {
      // Don't block shutdown on a misbehaving platform service.
    }
    exit(0);
  }
}

class PlatformServiceDesktopImpl implements PlatformService {
  native.TrayIcon? _trayIcon;
  native.Menu? _trayMenu;
  native.MenuItem? _playPauseItem;
  void Function()? _trayEffectCleanup;
  // nativeapi listener ids are per-object: a MenuItem's id cannot be
  // detached through the TrayIcon. Keep each id next to its owner.
  final List<(native.ListenerId, Object)> _trayListeners = [];
  final _AppWindowListener _windowListener = _AppWindowListener();

  @override
  Future<void> init() async {
    if (kIsWeb) return;
    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      // Explicitly register JustAudioMediaKit on Desktop
      JustAudioPlatform.instance = JustAudioMediaKit();
      JustAudioMediaKit.ensureInitialized();

      // Initialize window effect based on transparency setting.
      //
      // Linux is excluded on purpose. flutter_acrylic's Linux backend
      // registers a `draw` handler on the *window* that repaints the whole
      // surface with CAIRO_OPERATOR_SOURCE on every GTK redraw, which clears
      // the window to transparent before Flutter paints - a visible flash on
      // every redraw, which is every frame of a window resize. It also
      // hides/shows the toplevel on every SetEffect call (a full unmap/remap
      // of an RGBA window).
      //
      // None of that is needed for the app to look translucent on Linux: on
      // Wayland, Flutter renders into its own subsurface with an ARGB EGL
      // config, so the Flutter-side translucency (the scaffold alpha and the
      // RGBA visual) survives without the acrylic tint. The tint is purely
      // cosmetic on Linux.
      if (!Platform.isLinux) {
        await Window.initialize();
        final isTransparent = settingsSignal.enableWindowTransparency.value;
        if (isTransparent) {
          await Window.setEffect(
            effect: WindowEffect.transparent,
            color: const Color(0x00000000),
          );
        } else {
          // `WindowEffect.disabled` (index 0) is hard-coded to opaque white
          // by the plugin and ignores the color argument; `solid` honours it.
          await Window.setEffect(
            effect: WindowEffect.solid,
            color: const Color.fromARGB(255, 18, 22, 26),
          );
        }
      }

      await windowManager.ensureInitialized();
      windowManager.addListener(_windowListener);

      // Discord RPC and the tray are both optional integrations that talk to
      // an external process over IPC. Neither is needed for the first frame,
      // and awaiting them delays the first paint by the round-trip time.
      // Both handle their own failures internally, so they are safe to fire
      // off in the background.
      unawaited(DiscordRpcService().init());
      unawaited(_setupTray());
    }
  }

  Future<void> _setupTray() async {
    try {
      // Create menu items. Every nativeapi 0.6.3 factory is nullable — a
      // failed native allocation must not take the app down.
      final prevItem = native.MenuItem.createWithLabelAndType(
        "Previous",
        native.MenuItemType.normal,
      );
      _playPauseItem = native.MenuItem.createWithLabelAndType(
        "Play",
        native.MenuItemType.normal,
      );
      final nextItem = native.MenuItem.createWithLabelAndType(
        "Next",
        native.MenuItemType.normal,
      );
      final showItem = native.MenuItem.createWithLabelAndType(
        "Show",
        native.MenuItemType.normal,
      );
      final quitItem = native.MenuItem.createWithLabelAndType(
        "Quit",
        native.MenuItemType.normal,
      );
      if (prevItem == null ||
          _playPauseItem == null ||
          nextItem == null ||
          showItem == null ||
          quitItem == null) {
        debugPrint("Failed to create tray menu items");
        return;
      }

      // Setup Menu
      _trayMenu = native.Menu.create();
      if (_trayMenu == null) {
        debugPrint("Failed to create tray menu");
        return;
      }
      _trayMenu!.addItem(prevItem);
      _trayMenu!.addItem(_playPauseItem);
      _trayMenu!.addItem(nextItem);
      _trayMenu!.addSeparator();
      _trayMenu!.addItem(showItem);
      _trayMenu!.addSeparator();
      _trayMenu!.addItem(quitItem);

      // Setup Tray Icon
      _trayIcon = native.TrayIcon.create();
      if (_trayIcon == null) {
        debugPrint("Failed to create tray icon");
        return;
      }

      // Load Icon
      native.Image? icon;
      try {
        icon = native.Image.fromFile(
          _resolveAssetPath('assets/icons/ic_launcher.png'),
        );
      } catch (e) {
        debugPrint("Error loading tray icon from asset: $e");
      }

      if (icon != null) {
        _trayIcon!.icon = icon;
      } else {
        debugPrint("Failed to load tray icon");
      }

      _trayIcon!.setTitle("ecilaes");
      _trayIcon!.setTooltip("ecilaes");
      _trayIcon!.setContextMenu(_trayMenu);
      _trayIcon!.setContextMenuTrigger(native.ContextMenuTrigger.rightClicked);

      // Event Listeners. nativeapi 0.6.3 delivers every event through a
      // single callback, so the concrete event type is matched inside.

      // Handle Tray Clicks
      _trayListeners.add((
        _trayIcon!.addListener((e) async {
          if (e is native.TrayIconClickedEvent) {
            await windowManager.show();
          }
        }),
        _trayIcon!,
      ));

      // Note: Right click handled by contextMenuTrigger

      // Menu Actions
      _trayListeners.add((
        prevItem.addListener((e) {
          if (e is native.MenuItemClickedEvent) {
            audioSignal.skipPrevious();
          }
        }),
        prevItem,
      ));
      _trayListeners.add((
        nextItem.addListener((e) {
          if (e is native.MenuItemClickedEvent) {
            audioSignal.skipNext();
          }
        }),
        nextItem,
      ));

      _trayListeners.add((
        _playPauseItem!.addListener((e) {
          if (e is native.MenuItemClickedEvent) {
            if (audioSignal.isPlaying.value) {
              audioSignal.pause();
            } else {
              audioSignal.play();
            }
          }
        }),
        _playPauseItem!,
      ));

      _trayListeners.add((
        showItem.addListener((e) async {
          if (e is native.MenuItemClickedEvent) {
            await windowManager.show();
          }
        }),
        showItem,
      ));

      _trayListeners.add((
        quitItem.addListener((e) {
          if (e is native.MenuItemClickedEvent) {
            windowManager.close();
          }
        }),
        quitItem,
      ));

      // Sync Play/Pause Label
      _trayEffectCleanup = effect(() {
        final isPlaying = audioSignal.isPlaying.value;
        _playPauseItem!.label = isPlaying ? "Pause" : "Play";
      });

      _trayIcon!.setVisible(true);
    } catch (e) {
      debugPrint("Error setting up system tray: $e");
    }
  }

  /// Resolves a bundled asset to an absolute path on disk.
  ///
  /// nativeapi 0.6.3 dropped `Image.fromAsset`, so the bundle lookup that
  /// used to live in the plugin is done here. Desktop bundles keep assets in
  /// `data/flutter_assets` next to the executable; macOS nests them one level
  /// deeper inside the app framework.
  String _resolveAssetPath(String assetName) {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    if (Platform.isMacOS) {
      return '$exeDir/../Frameworks/App.framework/Resources/flutter_assets/$assetName';
    }
    return '$exeDir/data/flutter_assets/$assetName';
  }

  @override
  Future<void> updatePresence(
    dynamic song, {
    String? artworkUrl,
    bool isPlaying = true,
    int? startTimeStamp,
    int? endTimeStamp,
    List<DiscordButton>? buttons,
  }) async {
    await DiscordRpcService().updatePresence(
      song,
      artworkUrl: artworkUrl,
      isPlaying: isPlaying,
      startTimeStamp: startTimeStamp,
      endTimeStamp: endTimeStamp,
      buttons: buttons,
    );
  }

  @override
  Future<void> clearPresence() async {
    await DiscordRpcService().clearPresence();
  }

  @override
  Future<void> dispose() async {
    await DiscordRpcService().dispose();
    _trayEffectCleanup?.call();
    for (final (listenerId, owner) in _trayListeners) {
      if (owner is native.TrayIcon) {
        owner.removeListener(listenerId);
      } else if (owner is native.MenuItem) {
        owner.removeListener(listenerId);
      }
    }
    _trayListeners.clear();
    windowManager.removeListener(_windowListener);
  }
}
