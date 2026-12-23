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
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signals/signals_flutter.dart';
import '../models/song.dart';
import '../services/provider_priority_service.dart';
import '../services/streaming/providers/monochrome/default_instances.dart';
import '../theme/app_theme_style.dart';

class SettingsSignal {
  static final SettingsSignal _instance = SettingsSignal._internal();
  factory SettingsSignal() => _instance;
  SettingsSignal._internal();

  /// Cached `SharedPreferences` instance. `SharedPreferences.getInstance()`
  /// caches internally, but retrieving it still requires an `await` and
  /// ties each setter to a microtask. Caching once here lets writes
  /// proceed synchronously and avoids the per-setter `prefs = await`
  /// overhead.
  SharedPreferences? _cachedPrefs;
  Future<SharedPreferences> _getPrefs() async {
    return _cachedPrefs ??= await SharedPreferences.getInstance();
  }

  void Function()? onDiscordRpcChanged;

  final textScaleFactor = signal<double>(1.0);
  final useCustomWindowControls = signal<bool>(true);
  final useSingleInstance = signal<bool>(true);
  final useCustomFont = signal<bool>(true);
  final backgroundPlayback = signal<bool>(false);
  final swipeDownToStop = signal<bool>(false);
  final musicDirectory = signal<String?>(null);
  final themeMode = signal<ThemeMode>(ThemeMode.dark);
  final enableWindowTransparency = signal<bool>(true);
  final enableGlobalBlur = signal<bool>(true);
  final themeStyle = signal<AppThemeStyle>(AppThemeStyle.signature);
  final pinnedSidebarItems = signal<List<String>>([
    'albums',
    'songs',
    'playlists',
    'folders',
    'artists',
    'downloaded',
  ]);
  final pinnedPlaylistIds = signal<List<String>>(['favorites']);
  final actionsSheetQuickActions = listSignal<String>([
    'add_to_playlist',
    'play_next',
    'add_to_queue',
    'start_radio',
  ]);
  final actionsSheetListActions = listSignal<String>([
    'go_to_album',
    'go_to_artist',
    'sleep_timer',
    'speed',
    'info',
    'playback_info',
    'edit_metadata',
    'share',
  ]);
  final actionsSheetShowLabels = signal<bool>(false);
  final playerBarActions = listSignal<String>([
    'shuffle',
    'repeat',
    'speed',
    'lyrics',
    'queue',
    'more',
  ]);

  static const int maxButtonsPerRow = 5;

  final lyricsAlignment = signal<TextAlign>(TextAlign.center);
  final lyricsActiveFontSize = signal<double>(28.0);
  final lyricsInactiveFontSize = signal<double>(22.0);
  final plainLyricsFontSize = signal<double>(18.0);
  final showRomanizedLyrics = signal<bool>(false);
  final lyricsProviders = listSignal<String>([
    'lrclib',
    'better_lyrics',
    'kugou',
  ]);
  final enabledLyricsProviders = listSignal<String>([
    'lrclib',
    'better_lyrics',
    'kugou',
  ]);
  final excludedPaths = listSignal<String>([]);

  // Playback settings
  final audioNormalization = signal<bool>(false);

  // Stream caching
  final enableStreamCaching = signal<bool>(true);
  final enablePreCaching = signal<bool>(true);
  final normalizationTargetLufs = signal<double>(-14.0);
  final playbackSpeed = signal<double>(1.0);
  final playbackPitch = signal<double>(1.0);
  final syncPitchWithSpeed = signal<bool>(true);

  // The crossfade is 0 = gapless by default, which is what the engine does
  // when nothing is configured.
  final crossfadeSeconds = signal<double>(0.0);
  final eqEnabled = signal<bool>(false);
  /// The 10 band gains in dB, ISO octave bands from 31 Hz to 16 kHz.
  final eqGainsDb = listSignal<double>(List.filled(10, 0.0));
  final eqPreampDb = signal<double>(0.0);
  final reverbEnabled = signal<bool>(false);
  final reverbMix = signal<double>(0.3);
  final reverbRoomSize = signal<double>(0.5);
  final reverbDamping = signal<double>(0.5);

  // High-frequency restoration (DSEE HX). Off by default: it changes the
  // sound, so it is opt-in.
  final dseeHxEnabled = signal<bool>(false);

  // Last.fm integration
  final lastFmSessionKey = signal<String?>(null);
  final lastFmUsername = signal<String?>(null);

  // YouTube Music Authentication
  final ytAuthCookie = signal<String?>(null);
  final useRustYtCatalog = signal<bool>(false);
  final ytUsername = signal<String?>(null);

  // Streaming provider settings
  /// Which streaming providers are enabled. YouTube Music is the only one
  /// today; the set stays provider-agnostic so a new provider can be
  /// plugged in without changing the setting's shape.
  final enabledStreamingProviders = signal<Set<SongSource>>({
    SongSource.youtubeMusic,
  });

  /// The default provider used when adding from the generic "add song" flow.
  final defaultStreamingProvider = signal<SongSource?>(SongSource.youtubeMusic);

  /// The HiFi instances Monochrome may talk to, in the user's order.
  ///
  /// Starts from the bundled list only when the key is absent; an empty list
  /// the user saved stays empty (Monochrome then simply cannot serve).
  final hifiInstances = listSignal<String>(defaultHifiInstances);

  /// The single authority for which providers serve audio, in priority
  /// order. `enabledStreamingProviders` only gates catalog tabs.
  final providerPriorityStream = listSignal<SongSource>([
    SongSource.youtubeMusic,
    SongSource.monochrome,
  ]);
  final providerPriorityDownload = listSignal<SongSource>([
    SongSource.youtubeMusic,
    SongSource.monochrome,
  ]);

  // Discord Rich Presence
  final enableDiscordRpc = signal<bool>(true);
  // Discord Rich Presence buttons
  final enableDiscordListenButton = signal<bool>(true);
  final enableDiscordProjectLink = signal<bool>(true);

  Future<void> loadSettings() async {
    final prefs = await _getPrefs();
    textScaleFactor.value = prefs.getDouble('textScaleFactor') ?? 1.0;
    useCustomWindowControls.value =
        prefs.getBool('useCustomWindowControls') ?? true;
    useSingleInstance.value = prefs.getBool('useSingleInstance') ?? true;
    useCustomFont.value = prefs.getBool('useCustomFont') ?? true;
    backgroundPlayback.value = prefs.getBool('backgroundPlayback') ?? false;
    swipeDownToStop.value = prefs.getBool('swipeDownToStop') ?? false;
    musicDirectory.value = prefs.getString('musicDirectory');
    enableWindowTransparency.value =
        prefs.getBool('enableWindowTransparency') ?? true;
    enableGlobalBlur.value = prefs.getBool('enableGlobalBlur') ?? true;

    final themeIndex = prefs.getInt('themeMode');
    if (themeIndex != null &&
        themeIndex >= 0 &&
        themeIndex < ThemeMode.values.length) {
      themeMode.value = ThemeMode.values[themeIndex];
    }

    final styleIndex = prefs.getInt('themeStyle');
    if (styleIndex != null &&
        styleIndex >= 0 &&
        styleIndex < AppThemeStyle.values.length) {
      themeStyle.value = AppThemeStyle.values[styleIndex];
    }

    final pinned = prefs.getStringList('pinnedSidebarItems');
    if (pinned != null) {
      pinnedSidebarItems.value = pinned;
    }

    final pinnedPlaylists = prefs.getStringList('pinnedPlaylistIds');
    if (pinnedPlaylists != null) {
      pinnedPlaylistIds.value = pinnedPlaylists;
    }

    final quick = prefs.getStringList('actionsSheetQuickActions');
    if (quick != null) {
      actionsSheetQuickActions.value = quick;
    }

    final list = prefs.getStringList('actionsSheetListActions');
    if (list != null) {
      actionsSheetListActions.value = list;
    }

    actionsSheetShowLabels.value =
        prefs.getBool('actionsSheetShowLabels') ?? false;

    final playerActions = prefs.getStringList('playerBarActions');
    if (playerActions != null) {
      playerBarActions.value = playerActions;
    }

    final alignIndex = prefs.getInt('lyricsAlignment');
    if (alignIndex != null &&
        alignIndex >= 0 &&
        alignIndex < TextAlign.values.length) {
      lyricsAlignment.value = TextAlign.values[alignIndex];
    }
    lyricsActiveFontSize.value =
        prefs.getDouble('lyricsActiveFontSize') ?? 28.0;
    lyricsInactiveFontSize.value =
        prefs.getDouble('lyricsInactiveFontSize') ?? 22.0;
    plainLyricsFontSize.value = prefs.getDouble('plainLyricsFontSize') ?? 18.0;

    showRomanizedLyrics.value = prefs.getBool('showRomanizedLyrics') ?? false;

    final providers = prefs.getStringList('lyricsProviders');
    if (providers != null) {
      lyricsProviders.value = providers;
    }

    final enabled = prefs.getStringList('enabledLyricsProviders');
    if (enabled != null) {
      enabledLyricsProviders.value = enabled;
    }

    final excluded = prefs.getStringList('excludedPaths');
    if (excluded != null) {
      // Migrate old paths (no prefix) to new format with 'f:'/'d:' prefix.
      bool needsMigration = excluded.any(
        (e) => !e.startsWith('f:') && !e.startsWith('d:'),
      );
      if (needsMigration) {
        final migrated = <String>[];
        for (final path in excluded) {
          bool isFile = false;
          try {
            isFile = await FileSystemEntity.isFile(path);
          } catch (_) {}
          migrated.add(isFile ? 'f:$path' : 'd:$path');
        }
        excludedPaths.value = migrated;
        await prefs.setStringList('excludedPaths', migrated);
      } else {
        excludedPaths.value = excluded;
      }
    }

    audioNormalization.value = prefs.getBool('audioNormalization') ?? false;
    normalizationTargetLufs.value =
        prefs.getDouble('normalizationTargetLufs') ?? -14.0;
    playbackSpeed.value = prefs.getDouble('playbackSpeed') ?? 1.0;
    playbackPitch.value = prefs.getDouble('playbackPitch') ?? 1.0;
    syncPitchWithSpeed.value = prefs.getBool('syncPitchWithSpeed') ?? true;
    // With sync on the pitch slider mirrors the speed, so keep the
    // loaded values consistent even if an older prefs file disagrees.
    if (syncPitchWithSpeed.value) {
      playbackPitch.value = playbackSpeed.value;
    }

    lastFmSessionKey.value = prefs.getString('lastFmSessionKey');
    lastFmUsername.value = prefs.getString('lastFmUsername');
    ytAuthCookie.value = prefs.getString('ytAuthCookie');
    useRustYtCatalog.value = prefs.getBool('useRustYtCatalog') ?? false;
    ytUsername.value = prefs.getString('ytUsername');

    // Load streaming provider settings
    final enabledProvidersList = prefs.getStringList('enabledStreamingProviders');
    if (enabledProvidersList != null) {
      enabledStreamingProviders.value = enabledProvidersList
          .map((s) => SongSource.values.firstWhere(
                (e) => e.name == s,
                orElse: () => SongSource.youtubeMusic,
              ))
          .toSet();
    }
    final defaultProvider = prefs.getString('defaultStreamingProvider');
    if (defaultProvider != null) {
      defaultStreamingProvider.value = SongSource.values.firstWhere(
        (e) => e.name == defaultProvider,
        orElse: () => SongSource.youtubeMusic,
      );
    }

    final hifi = prefs.getStringList('hifiInstances');
    if (hifi != null) {
      hifiInstances.value = hifi;
    }
    // One-shot refresh of the stale bundled list. A user-edited list is
    // never touched.
    const legacy = legacyHifiInstances;
    if (prefs.getBool('hifiDefaultsMigrated') != true) {
      if (hifiInstances.value.length == legacy.length &&
          hifiInstances.value.every(legacy.contains)) {
        hifiInstances.value = List<String>.from(defaultHifiInstances);
        await prefs.setStringList('hifiInstances', hifiInstances.value);
      }
      await prefs.setBool('hifiDefaultsMigrated', true);
    }

    // One-shot migration. The old enabled/default settings become the
    // priority order the audio resolver uses from now on; the flag keeps a
    // user's reordered list from being reseeded on the next launch.
    if (prefs.getBool('providerPriorityMigrated') != true) {
      final seeded = <SongSource>[];
      final defaultProvider = defaultStreamingProvider.value;
      if (defaultProvider != null) seeded.add(defaultProvider);
      for (final source in enabledStreamingProviders.value) {
        if (!seeded.contains(source)) seeded.add(source);
      }
      if (hifiInstances.value.isNotEmpty) seeded.add(SongSource.monochrome);
      providerPriorityStream.value = seeded;
      providerPriorityDownload.value = List.of(seeded);
      await prefs.setBool('providerPriorityMigrated', true);
      await prefs.setStringList(
        'providerPriorityStream',
        seeded.map((s) => s.name).toList(),
      );
      await prefs.setStringList(
        'providerPriorityDownload',
        seeded.map((s) => s.name).toList(),
      );
    } else {
      const priorityKeys = ['providerPriorityStream', 'providerPriorityDownload'];
      for (final key in priorityKeys) {
        final saved = prefs.getStringList(key);
        if (saved == null) continue;
        final target = key == 'providerPriorityStream'
            ? providerPriorityStream
            : providerPriorityDownload;
        target.value = saved
            .map((s) => SongSource.values.firstWhere(
                  (e) => e.name == s,
                  orElse: () => SongSource.youtubeMusic,
                ))
            .toList();
      }
    }

    enableStreamCaching.value = prefs.getBool('enableStreamCaching') ?? true;
    enablePreCaching.value = prefs.getBool('enablePreCaching') ?? true;

    crossfadeSeconds.value = prefs.getDouble('crossfadeSeconds') ?? 0.0;
    eqEnabled.value = prefs.getBool('eqEnabled') ?? false;
    eqPreampDb.value = prefs.getDouble('eqPreampDb') ?? 0.0;
    reverbEnabled.value = prefs.getBool('reverbEnabled') ?? false;
    reverbMix.value = prefs.getDouble('reverbMix') ?? 0.3;
    reverbRoomSize.value = prefs.getDouble('reverbRoomSize') ?? 0.5;
    reverbDamping.value = prefs.getDouble('reverbDamping') ?? 0.5;
    dseeHxEnabled.value = prefs.getBool('dseeHxEnabled') ?? false;

    final eqGains = prefs.getStringList('eqGainsDb');
    if (eqGains != null) {
      eqGainsDb.value = List<double>.generate(
        10,
        (i) => i < eqGains.length ? (double.tryParse(eqGains[i]) ?? 0.0) : 0.0,
      );
    }
    enableDiscordListenButton.value =
        prefs.getBool('enableDiscordListenButton') ?? true;
    enableDiscordProjectLink.value =
        prefs.getBool('enableDiscordProjectLink') ?? true;
    enableDiscordRpc.value = prefs.getBool('enableDiscordRpc') ?? true;
  }

  Future<void> updateMusicDirectory(String? value) async {
    musicDirectory.value = value;
    final prefs = await _getPrefs();
    if (value == null) {
      await prefs.remove('musicDirectory');
    } else {
      await prefs.setString('musicDirectory', value);
    }
  }

  Future<void> updateTextScale(double value) async {
    if (!value.isFinite) return;
    textScaleFactor.value = value;
    final prefs = await _getPrefs();
    await prefs.setDouble('textScaleFactor', value);
  }

  Future<void> updateCustomWindowControls(bool value) async {
    useCustomWindowControls.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('useCustomWindowControls', value);
  }

  Future<void> updateSingleInstance(bool value) async {
    useSingleInstance.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('useSingleInstance', value);
  }

  Future<void> updateCustomFont(bool value) async {
    useCustomFont.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('useCustomFont', value);
  }

  Future<void> updateBackgroundPlayback(bool value) async {
    backgroundPlayback.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('backgroundPlayback', value);
  }

  Future<void> updateSwipeDownToStop(bool value) async {
    swipeDownToStop.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('swipeDownToStop', value);
  }

  Future<void> updateThemeMode(ThemeMode mode) async {
    themeMode.value = mode;
    final prefs = await _getPrefs();
    await prefs.setInt('themeMode', mode.index);
  }

  Future<void> updateWindowTransparency(bool value) async {
    enableWindowTransparency.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('enableWindowTransparency', value);
  }

  Future<void> updateGlobalBlur(bool value) async {
    enableGlobalBlur.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('enableGlobalBlur', value);
  }

  Future<void> updateThemeStyle(AppThemeStyle style) async {
    themeStyle.value = style;
    final prefs = await _getPrefs();
    await prefs.setInt('themeStyle', style.index);
  }

  Future<void> togglePinnedItem(String itemId) async {
    final current = List<String>.from(pinnedSidebarItems.value);
    if (current.contains(itemId)) {
      current.remove(itemId);
    } else {
      current.add(itemId);
    }
    pinnedSidebarItems.value = current;
    final prefs = await _getPrefs();
    await prefs.setStringList('pinnedSidebarItems', current);
  }

  Future<void> reorderPinnedItems(int oldIndex, int newIndex) async {
    final current = List<String>.from(pinnedSidebarItems.value);
    if (oldIndex < newIndex) {
      newIndex -= 1;
    }
    final item = current.removeAt(oldIndex);
    current.insert(newIndex, item);
    pinnedSidebarItems.value = current;
    final prefs = await _getPrefs();
    await prefs.setStringList('pinnedSidebarItems', current);
  }

  Future<void> togglePinnedPlaylist(String playlistId) async {
    final current = List<String>.from(pinnedPlaylistIds.value);
    if (current.contains(playlistId)) {
      current.remove(playlistId);
    } else {
      current.add(playlistId);
    }
    pinnedPlaylistIds.value = current;
    final prefs = await _getPrefs();
    await prefs.setStringList('pinnedPlaylistIds', current);
  }

  Future<void> reorderPinnedPlaylists(int oldIndex, int newIndex) async {
    final current = List<String>.from(pinnedPlaylistIds.value);
    if (oldIndex < newIndex) {
      newIndex -= 1;
    }
    final item = current.removeAt(oldIndex);
    current.insert(newIndex, item);
    pinnedPlaylistIds.value = current;
    final prefs = await _getPrefs();
    await prefs.setStringList('pinnedPlaylistIds', current);
  }

  Future<void> setPinnedPlaylists(List<String> ids) async {
    pinnedPlaylistIds.value = ids;
    final prefs = await _getPrefs();
    await prefs.setStringList('pinnedPlaylistIds', ids);
  }

  Future<void> unpinPlaylist(String playlistId) async {
    final current = List<String>.from(pinnedPlaylistIds.value);
    if (current.contains(playlistId)) {
      current.remove(playlistId);
      pinnedPlaylistIds.value = current;
      final prefs = await _getPrefs();
      await prefs.setStringList('pinnedPlaylistIds', current);
    }
  }

  Future<void> updateActionsSheetQuickActions(List<String> actions) async {
    actionsSheetQuickActions.value = actions;
    final prefs = await _getPrefs();
    await prefs.setStringList('actionsSheetQuickActions', actions);
  }

  Future<void> updateActionsSheetListActions(List<String> actions) async {
    actionsSheetListActions.value = actions;
    final prefs = await _getPrefs();
    await prefs.setStringList('actionsSheetListActions', actions);
  }

  Future<void> updateActionsSheetShowLabels(bool value) async {
    actionsSheetShowLabels.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('actionsSheetShowLabels', value);
  }

  Future<void> updatePlayerBarActions(List<String> actions) async {
    playerBarActions.value = actions;
    final prefs = await _getPrefs();
    await prefs.setStringList('playerBarActions', actions);
  }

  Future<void> updateLyricsAlignment(TextAlign align) async {
    lyricsAlignment.value = align;
    final prefs = await _getPrefs();
    await prefs.setInt('lyricsAlignment', align.index);
  }

  Future<void> updateLyricsActiveFontSize(double size) async {
    if (!size.isFinite) return;
    lyricsActiveFontSize.value = size;
    final prefs = await _getPrefs();
    await prefs.setDouble('lyricsActiveFontSize', size);
  }

  Future<void> updateLyricsInactiveFontSize(double size) async {
    if (!size.isFinite) return;
    lyricsInactiveFontSize.value = size;
    final prefs = await _getPrefs();
    await prefs.setDouble('lyricsInactiveFontSize', size);
  }

  Future<void> updatePlainLyricsFontSize(double size) async {
    if (!size.isFinite) return;
    plainLyricsFontSize.value = size;
    final prefs = await _getPrefs();
    await prefs.setDouble('plainLyricsFontSize', size);
  }

  Future<void> updateShowRomanizedLyrics(bool value) async {
    showRomanizedLyrics.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('showRomanizedLyrics', value);
  }

  Future<void> updateLyricsProviders(List<String> providers) async {
    lyricsProviders.value = providers;
    final prefs = await _getPrefs();
    await prefs.setStringList('lyricsProviders', providers);
  }

  Future<void> updateEnabledLyricsProviders(List<String> enabled) async {
    enabledLyricsProviders.value = enabled;
    final prefs = await _getPrefs();
    await prefs.setStringList('enabledLyricsProviders', enabled);
  }

  Future<void> toggleLyricsProvider(String providerId) async {
    final current = List<String>.from(enabledLyricsProviders.value);
    if (current.contains(providerId)) {
      current.remove(providerId);
    } else {
      current.add(providerId);
    }
    await updateEnabledLyricsProviders(current);
  }

  Future<void> updateExcludedPaths(List<String> paths) async {
    excludedPaths.value = paths;
    final prefs = await _getPrefs();
    await prefs.setStringList('excludedPaths', paths);
  }

  Future<void> addExcludedPath(String path) async {
    final current = List<String>.from(excludedPaths.value);
    // Detect actual file vs directory type at runtime using the filesystem.
    bool isFile = false;
    try {
      isFile = await FileSystemEntity.isFile(path);
    } catch (_) {}
    final stored = isFile ? 'f:$path' : 'd:$path';
    if (!current.contains(stored)) {
      current.add(stored);
      await updateExcludedPaths(current);
    }
  }

  Future<void> removeExcludedPath(String stored) async {
    final current = List<String>.from(excludedPaths.value);
    if (current.contains(stored)) {
      current.remove(stored);
      await updateExcludedPaths(current);
    }
  }

  Future<void> updateAudioNormalization(bool value) async {
    audioNormalization.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('audioNormalization', value);
  }

  Future<void> updateNormalizationTargetLufs(double value) async {
    if (!value.isFinite) return;
    normalizationTargetLufs.value = value;
    final prefs = await _getPrefs();
    await prefs.setDouble('normalizationTargetLufs', value);
  }

  Future<void> updatePlaybackSpeed(double value) async {
    if (!value.isFinite) return;
    playbackSpeed.value = value;
    final prefs = await _getPrefs();
    if (syncPitchWithSpeed.value) {
      playbackPitch.value = value;
      await prefs.setDouble('playbackPitch', value);
    }
    await prefs.setDouble('playbackSpeed', value);
  }

  Future<void> updatePlaybackPitch(double value) async {
    if (!value.isFinite) return;
    playbackPitch.value = value;
    final prefs = await _getPrefs();
    await prefs.setDouble('playbackPitch', value);
  }

  Future<void> updateSyncPitchWithSpeed(bool value) async {
    syncPitchWithSpeed.value = value;
    final prefs = await _getPrefs();
    if (value) {
      playbackPitch.value = playbackSpeed.value;
      await prefs.setDouble('playbackPitch', playbackPitch.value);
    }
    await prefs.setBool('syncPitchWithSpeed', value);
  }

  Future<void> updateLastFmSession(String? username, String? sessionKey) async {
    lastFmUsername.value = username;
    lastFmSessionKey.value = sessionKey;
    final prefs = await _getPrefs();
    if (username != null) {
      await prefs.setString('lastFmUsername', username);
    } else {
      await prefs.remove('lastFmUsername');
    }
    if (sessionKey != null) {
      await prefs.setString('lastFmSessionKey', sessionKey);
    } else {
      await prefs.remove('lastFmSessionKey');
    }
  }

  Future<void> updateUseRustYtCatalog(bool enabled) async {
    useRustYtCatalog.value = enabled;
    final prefs = await _getPrefs();
    await prefs.setBool('useRustYtCatalog', enabled);
  }

  Future<void> updateYtAuthCookie(String? cookie, {String? username}) async {
    ytAuthCookie.value = cookie;
    if (username != null) {
      ytUsername.value = username;
    } else {
      ytUsername.value = null;
    }
    final prefs = await _getPrefs();
    if (cookie != null) {
      await prefs.setString('ytAuthCookie', cookie);
    } else {
      await prefs.remove('ytAuthCookie');
    }
    if (username != null) {
      await prefs.setString('ytUsername', username);
    } else {
      await prefs.remove('ytUsername');
    }
  }

  Future<void> updateEnabledStreamingProviders(Set<SongSource> providers) async {
    enabledStreamingProviders.value = providers;
    final prefs = await _getPrefs();
    await prefs.setStringList(
      'enabledStreamingProviders',
      providers.map((s) => s.name).toList(),
    );
  }

  Future<void> updateDefaultStreamingProvider(SongSource? provider) async {
    defaultStreamingProvider.value = provider;
    final prefs = await _getPrefs();
    if (provider != null) {
      await prefs.setString('defaultStreamingProvider', provider.name);
    } else {
      await prefs.remove('defaultStreamingProvider');
    }
  }

  Future<void> updateHifiInstances(List<String> instances) async {
    hifiInstances.value = instances;
    final prefs = await _getPrefs();
    await prefs.setStringList('hifiInstances', instances);
  }

  Future<void> updateProviderPriority(
    AudioIntent intent,
    List<SongSource> order,
  ) async {
    final signal = intent == AudioIntent.stream
        ? providerPriorityStream
        : providerPriorityDownload;
    signal.value = order;
    final prefs = await _getPrefs();
    await prefs.setStringList(
      intent == AudioIntent.stream
          ? 'providerPriorityStream'
          : 'providerPriorityDownload',
      order.map((s) => s.name).toList(),
    );
  }

  Future<void> updateStreamCaching(bool value) async {
    enableStreamCaching.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('enableStreamCaching', value);
  }

  Future<void> updatePreCaching(bool value) async {
    enablePreCaching.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('enablePreCaching', value);
  }

  /// Sets the crossfade length, in seconds. Zero means gapless.
  Future<void> updateCrossfadeSeconds(double value) async {
    crossfadeSeconds.value = value.clamp(0.0, 12.0);
    final prefs = await _getPrefs();
    await prefs.setDouble('crossfadeSeconds', crossfadeSeconds.value);
  }

  Future<void> updateEqEnabled(bool value) async {
    eqEnabled.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('eqEnabled', value);
  }

  /// Sets one of the 10 EQ band gains, in dB.
  Future<void> updateEqGain(int band, double value) async {
    if (band < 0 || band >= eqGainsDb.value.length) return;
    // The whole list is replaced, so the signal notifies the listeners.
    final next = eqGainsDb.value.toList();
    next[band] = value.clamp(-12.0, 12.0);
    eqGainsDb.value = next;
    final prefs = await _getPrefs();
    await prefs.setStringList(
      'eqGainsDb',
      next.map((g) => g.toString()).toList(),
    );
  }

  Future<void> updateEqPreampDb(double value) async {
    eqPreampDb.value = value.clamp(-12.0, 12.0);
    final prefs = await _getPrefs();
    await prefs.setDouble('eqPreampDb', eqPreampDb.value);
  }

  Future<void> updateReverbEnabled(bool value) async {
    reverbEnabled.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('reverbEnabled', value);
  }

  Future<void> updateDseeHxEnabled(bool value) async {
    dseeHxEnabled.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('dseeHxEnabled', value);
  }

  Future<void> updateReverbMix(double value) async {
    reverbMix.value = value.clamp(0.0, 1.0);
    final prefs = await _getPrefs();
    await prefs.setDouble('reverbMix', reverbMix.value);
  }

  Future<void> updateReverbRoomSize(double value) async {
    reverbRoomSize.value = value.clamp(0.0, 1.0);
    final prefs = await _getPrefs();
    await prefs.setDouble('reverbRoomSize', reverbRoomSize.value);
  }

  Future<void> updateReverbDamping(double value) async {
    reverbDamping.value = value.clamp(0.0, 1.0);
    final prefs = await _getPrefs();
    await prefs.setDouble('reverbDamping', reverbDamping.value);
  }

  Future<void> updateDiscordListenButton(bool value) async {
    enableDiscordListenButton.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('enableDiscordListenButton', value);
    onDiscordRpcChanged?.call();
  }

  Future<void> updateDiscordProjectLink(bool value) async {
    enableDiscordProjectLink.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('enableDiscordProjectLink', value);
    onDiscordRpcChanged?.call();
  }

  Future<void> updateDiscordRpc(bool value) async {
    enableDiscordRpc.value = value;
    final prefs = await _getPrefs();
    await prefs.setBool('enableDiscordRpc', value);
    onDiscordRpcChanged?.call();
  }
}

final settingsSignal = SettingsSignal();
