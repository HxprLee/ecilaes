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
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';
import 'package:just_audio/just_audio.dart';

import '../models/song.dart';
import '../models/song_extensions.dart';
import '../signals/audio_signal.dart';
import 'streaming/provider_registry.dart';
import '../signals/settings_signal.dart';
import '../signals/queue_signal.dart';
import 'youtube_datasource.dart';
import 'album_art_cache.dart';
import 'audio_cache_service.dart';
import 'fouca/fouca_engine.dart';
import 'playback_backend.dart';
import 'playback_history_service.dart';
import 'youtube_service.dart';
import '../widgets/components/app_toast.dart';

/// A monotonically increasing token used to cancel in-flight load operations
/// when a newer selection supersedes them. Each call to [MyAudioHandler.playSong]
/// bumps the generation; any awaiting code compares its captured generation
/// against the latest one to decide whether to abort.
class _LoadToken {
  _LoadToken._(this.generation);
  factory _LoadToken(int generation) => _LoadToken._(generation);

  final int generation;
}

/// Exception thrown when an in-flight load operation is cancelled by a newer
/// selection or by [MyAudioHandler.dispose]. It is intentionally not logged —
/// cancellation is a normal control-flow event, not an error.
class _LoadCancelled implements Exception {
  const _LoadCancelled();
}

/// Where a track's audio comes from.
///
/// Either a file on disk (a local track or a fully cached stream) or a
/// progressive stream that is still downloading.
class _ResolvedSource {
  /// The path of the file to play, if there is one.
  final String? localPath;

  /// The handle of the progressive stream, if there is one.
  final int? streamHandle;

  const _ResolvedSource.file(this.localPath) : streamHandle = null;

  const _ResolvedSource.stream(this.streamHandle) : localPath = null;

  /// Whether this is a progressive stream.
  bool get isStream => streamHandle != null;
}

class MyAudioHandler extends BaseAudioHandler {
  /// The `just_audio` player, kept for the default engine path.
  final AudioPlayer _player = AudioPlayer();

  /// The active playback engine.
  ///
  /// Defaults to `just_audio`; the settings screen can switch it to fouca.
  late PlaybackBackend _backend;

  int _currentIndex = 0;
  AudioServiceRepeatMode _repeatMode = AudioServiceRepeatMode.none;

  // Load generation — bumped on every new playSong/skipToNext. In-flight
  // loads capture this value and bail out if it changes before they finish.
  int _loadGeneration = 0;
  _LoadToken? _activeToken;

  // Consecutive error counter to prevent infinite error-skip loops
  int _consecutiveErrors = 0;

  bool _isDisposed = false;
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  /// Whether the playback engine is being swapped right now.
  ///
  /// While the swap runs, the outgoing engine reports `idle`. audio_service
  /// treats an `idle` transition as "the session ended" and stops the
  /// platform service, which tears down the MPRIS D-Bus connection on Linux.
  /// The swap is invisible to the user, so the idle state is swallowed.
  bool _switchingEngine = false;

  /// Subscriptions to the active backend's streams.
  ///
  /// Kept apart from [_subscriptions] because they are replaced whenever the
  /// playback engine changes.
  final List<StreamSubscription<dynamic>> _backendSubscriptions = [];

  final AlbumArtCache _artCache = AlbumArtCache();

  // History tracking (long-term analytics, not queue history).
  Timer? _historyTimer;
  bool _hasRecordedCurrent = false;
  String? _lastTrackId;

  // Radio queue auto-fill guard
  bool _isFillingRadio = false;
  Timer? _radioFillDebounce;
  int _radioFillAttempts = 0;
  String? _lastRadioSeedVideoId;

  // Audio normalization
  bool _normalizationEnabled = false;
  double _normalizationTargetLufs = -14.0;
  final Map<String, double> _gainMap = {};

  /// The current playback speed, mirrored for the media session.
  double _playbackSpeed = 1.0;

  // Playback speed & pitch — applied to _player via setPlaybackSpeed/setPlaybackPitch
  // and read back through player.speed / player.pitch streams.

  MyAudioHandler() {
    _backend = JustAudioBackend(_player);
    _init();
  }

  /// Switches the playback engine.
  ///
  /// The current item is reloaded into the new engine so playback continues.
  Future<void> setPlaybackEngine(PlaybackEngine engine) async {
    if (_isDisposed) return;

    final wasPlaying = _backend.isPlaying;
    final position = _backend.position;
    final currentPath = mediaItem.value?.id;

    // Tearing the old engine down makes the backend report `idle`, and
    // audio_service reacts to an `idle` transition by stopping the platform
    // service — which on Linux closes the MPRIS D-Bus connection for good.
    // The switch is transparent to the user, so the idle state is swallowed
    // here and the media session keeps the state it already had.
    _switchingEngine = true;

    try {
      // Silence the outgoing engine before tearing it down, so the two
      // engines never overlap in time.
      try {
        await _backend.stop();
      } catch (_) {}
      await _backend.dispose();

      switch (engine) {
        case PlaybackEngine.justAudio:
          _backend = JustAudioBackend(_player);
        case PlaybackEngine.fouca:
          final fouca = await FoucaEngine.create();
          if (fouca == null) {
            // The native library is unavailable; fall back to just_audio.
            _backend = JustAudioBackend(_player);
            break;
          }
          _backend = FoucaBackend(fouca);
      }

      _attachBackendListeners();

      // Reload the current item into the new engine.
      if (currentPath != null && !currentPath.isStreaming) {
        try {
          await _backend.setFile(currentPath);
          await _backend.seek(position);
          if (wasPlaying) await _backend.play();
        } catch (e) {
          debugPrint('MyAudioHandler: engine switch reload failed: $e');
        }
      }
    } finally {
      _switchingEngine = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Public surface
  // ---------------------------------------------------------------------------

  AudioPlayer get player => _player;

  /// The active backend.
  ///
  /// The UI and signal layers read playback state through this rather than
  /// through [player], so they work with either engine.
  PlaybackBackend get backend => _backend;

  /// The playhead position stream, independent of the active engine.
  ///
  /// The backend object is replaced when the engine changes, so consumers
  /// must not subscribe to `backend.positionStream` directly — that would
  /// leave them listening to a disposed backend. This stream is re-bound on
  /// every engine switch and stays valid for the handler's lifetime.
  Stream<Duration> get positionStream => _positionController.stream;

  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();

  /// The playhead position, regardless of the active engine.
  Duration get position => _backend.position;

  /// The loaded item's duration, regardless of the active engine.
  Duration? get duration => _backend.duration;

  // ---------------------------------------------------------------------------
  // Initialization
  // ---------------------------------------------------------------------------

  Future<void> _init() async {
    _normalizationEnabled = settingsSignal.audioNormalization.value;
    _normalizationTargetLufs = settingsSignal.normalizationTargetLufs.value;

    _attachBackendListeners();

    _subscriptions.add(
      mediaItem.listen((item) {
        if (!_isDisposed && item != null) _updateWidget();
      }),
    );

    // Restore the persisted engine choice. `settingsSignal` is loaded before
    // the handler is built, so the value is already available here.
    final saved = PlaybackEngine.fromStorage(
      settingsSignal.playbackEngine.value,
    );
    if (saved != PlaybackEngine.justAudio) {
      await setPlaybackEngine(saved);
    }
  }

  /// Subscribes to the active backend's streams.
  ///
  /// Called on init and again after an engine switch.
  void _attachBackendListeners() {
    // Cancel the previous backend's subscriptions first. The old backend
    // is disposed on a switch, and a stale listener would keep pushing
    // stale positions into the media session.
    for (final sub in _backendSubscriptions) {
      sub.cancel();
    }
    _backendSubscriptions.clear();

    _backendSubscriptions.add(
      _backend.stateStream.listen(_onBackendStateChanged),
    );
    _backendSubscriptions.add(
      _backend.positionStream.listen((position) {
        if (_isDisposed) return;
        playbackState.add(
          playbackState.value.copyWith(updatePosition: position),
        );
        // Re-broadcast on the engine-agnostic stream.
        _positionController.add(position);
      }),
    );
    _backendSubscriptions.add(
      _backend.durationStream.listen(_onDurationChanged),
    );
    _backendSubscriptions.add(
      _backend.completedStream.listen((_) => _onPlaybackCompleted()),
    );
  }

  /// Maps a backend state onto the media session state.
  static AudioProcessingState _mapBackendState(EnginePlaybackState state) {
    return switch (state) {
      EnginePlaybackState.idle => AudioProcessingState.idle,
      EnginePlaybackState.loading => AudioProcessingState.loading,
      EnginePlaybackState.ready => AudioProcessingState.ready,
      EnginePlaybackState.playing => AudioProcessingState.ready,
      EnginePlaybackState.paused => AudioProcessingState.ready,
      EnginePlaybackState.completed => AudioProcessingState.completed,
      EnginePlaybackState.error => AudioProcessingState.error,
    };
  }

  void _onBackendStateChanged(EnginePlaybackState state) {
    if (_isDisposed) return;

    // An engine swap makes the outgoing backend report `idle`. Publishing
    // that would make audio_service stop the platform service, which closes
    // the MPRIS D-Bus connection. The swap reloads the item into the new
    // backend right after, so the idle state is dropped.
    if (_switchingEngine && state == EnginePlaybackState.idle) return;

    final playing = state == EnginePlaybackState.playing;

    playbackState.add(
      playbackState.value.copyWith(
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.stop,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        androidCompactActionIndices: const [0, 1, 3],
        processingState: _mapBackendState(state),
        playing: playing,
        updatePosition: _backend.position,
        speed: _playbackSpeed,
        queueIndex: _currentIndex,
        shuffleMode: AudioServiceShuffleMode.none,
        repeatMode: _repeatMode,
      ),
    );
    _updateWidget();
    _handleHistoryTracking(playing);
  }

  /// Handles the end of the current item.
  void _onPlaybackCompleted() {
    if (_isDisposed) return;

    // Advance the radio seed so the continuation chain stays fresh.
    final current = mediaItem.value;
    if (current != null &&
        current.id.isYt &&
        audioSignal.isRadioMode.value) {
      audioSignal.advanceRadioSeed(current.id.substring(3));
    }

    if (_repeatMode == AudioServiceRepeatMode.one) {
      _backend.seek(Duration.zero);
      _backend.play();
    } else if (_repeatMode == AudioServiceRepeatMode.none && _isAtEnd) {
      stop();
    } else {
      skipToNext();
    }
  }

  void _onDurationChanged(Duration? duration) {
    if (_isDisposed || duration == null) return;
    final index = _currentIndex;
    if (index < 0 || index >= queue.value.length) return;

    final item = queue.value[index];
    if (item.duration == duration) return;

    final newItem = item.copyWith(duration: duration);
    final newQueue = List<MediaItem>.from(queue.value)..[index] = newItem;
    queue.add(newQueue);

    if (mediaItem.value?.id == item.id) {
      mediaItem.add(newItem);
    }
  }

  // ---------------------------------------------------------------------------
  // Queue management
  // ---------------------------------------------------------------------------

  Future<void> setPlaylist(List<Song> songs) async {
    await _artCache.init();

    _gainMap
      ..clear()
      ..addEntries(
        songs
            .where((s) => s.gainDb != 0.0)
            .map((s) => MapEntry(s.path, s.gainDb)),
      );

    final mediaItems = songs.map(_toMediaItem).toList(growable: false);

    queue.add(mediaItems);
    _currentIndex = 0;
  }

  /// Reorder the handler's queue to [songs] while preserving the
  /// currently playing song. The handler's [_currentIndex] is updated to
  /// follow the same song in the new order (matched by `path`); if the
  /// song isn't present, [_currentIndex] is set to 0 and the caller is
  /// expected to drive playback. Does NOT restart the underlying
  /// player.
  Future<void> reorderQueue(List<Song> songs) async {
    final mediaItems = songs.map(_toMediaItem).toList(growable: false);

    final currentPath =
        (_currentIndex >= 0 && _currentIndex < queue.value.length)
        ? queue.value[_currentIndex].id
        : null;

    queue.add(mediaItems);

    if (currentPath != null) {
      final newIndex = mediaItems.indexWhere((item) => item.id == currentPath);
      _currentIndex = newIndex == -1 ? 0 : newIndex;
    } else {
      _currentIndex = 0;
    }
  }

  MediaItem _toMediaItem(Song song) {
    Uri? artUri;
    final cached = _artCache.getArtPathSync(song.path);
    if (cached != null) {
      artUri = Uri.file(cached);
    } else if (song.isYt) {
      artUri = Uri.parse(
        youtubeDatasource.getArtworkUrl(song.path.substring(3)),
      );
    }

    return MediaItem(
      id: song.path,
      album: song.album ?? 'Unknown Album',
      title: song.title,
      artist: song.artist,
      duration: song.duration,
      artUri: artUri,
      extras: {'path': song.path, 'hasAlbumArt': song.hasAlbumArt},
    );
  }

  /// Add a batch of songs as a single radio fill operation.
  /// Does NOT cancel pending radio fills — use this instead of multiple addQueueItem calls.
  Future<void> addRadioBatch(List<MediaItem> items) async {
    if (items.isEmpty) return;
    final newQueue = [...queue.value, ...items];
    queue.add(newQueue);
    _syncQueueSignal();
  }

  @override
  Future<void> addQueueItem(MediaItem mediaItem) async {
    // User manually added to queue — cancel any pending radio fill.
    _radioFillDebounce?.cancel();
    _radioFillAttempts = 0;
    final newQueue = [...queue.value, mediaItem];
    queue.add(newQueue);
    _syncQueueSignal();
  }

  @override
  Future<void> removeQueueItem(MediaItem mediaItem) async {
    final id = mediaItem.id;
    final current = List<MediaItem>.from(queue.value);

    final indices = [
      for (var i = 0; i < current.length; i++)
        if (current[i].id == id) i,
    ];
    if (indices.isEmpty) return;

    for (final index in indices.reversed) {
      current.removeAt(index);

      if (index < _currentIndex) {
        _currentIndex--;
      } else if (index == _currentIndex && _currentIndex >= current.length) {
        _currentIndex = current.isEmpty ? 0 : current.length - 1;
      }
    }

    queue.add(current);
    _syncQueueSignal();
  }

  @override
  Future<void> insertQueueItem(int index, MediaItem mediaItem) async {
    // User manually inserted to queue — cancel any pending radio fill.
    _radioFillDebounce?.cancel();
    _radioFillAttempts = 0;
    final current = List<MediaItem>.from(queue.value);
    final clamped = index.clamp(0, current.length);
    current.insert(clamped, mediaItem);

    if (clamped <= _currentIndex) _currentIndex++;
    queue.add(current);
    _syncQueueSignal();
  }

  @override
  Future<void> removeQueueItemAt(int index) async {
    final current = List<MediaItem>.from(queue.value);

    if (index < 0 || index >= current.length) return;

    current.removeAt(index);

    if (index < _currentIndex) {
      _currentIndex--;
    } else if (index == _currentIndex && _currentIndex >= current.length) {
      _currentIndex = current.isEmpty ? 0 : current.length - 1;
    }

    queue.add(current);
    _syncQueueSignal();
  }

  Future<void> moveQueueItem(int oldIndex, int newIndex) async {
    final current = List<MediaItem>.from(queue.value);

    if (oldIndex < 0 || oldIndex >= current.length) return;
    if (newIndex < 0 || newIndex > current.length) return;

    final item = current.removeAt(oldIndex);
    final adjustedNewIndex = newIndex > oldIndex ? newIndex - 1 : newIndex;
    current.insert(adjustedNewIndex, item);

    if (_currentIndex == oldIndex) {
      _currentIndex = adjustedNewIndex;
    } else if (oldIndex < _currentIndex && adjustedNewIndex >= _currentIndex) {
      _currentIndex--;
    } else if (oldIndex > _currentIndex && adjustedNewIndex <= _currentIndex) {
      _currentIndex++;
    }

    queue.add(current);
    _syncQueueSignal();
  }

  // ---------------------------------------------------------------------------
  // Shuffle / repeat
  // ---------------------------------------------------------------------------
  //
  // Shuffle is managed entirely by [QueueSignal] which hands the handler a
  // queue already in play order. The handler only forwards the
  // `AudioServiceShuffleMode.none` value to the platform so that lock-screen
  // and notification surfaces see a coherent (no-shuffle) state.

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    _repeatMode = repeatMode;
    playbackState.add(playbackState.value.copyWith(repeatMode: repeatMode));
  }

  int _getNextIndex() {
    final count = queue.value.length;
    if (count == 0) return 0;
    if (_repeatMode == AudioServiceRepeatMode.one) return _currentIndex;

    final next = _currentIndex + 1;
    if (next < count) return next;
    return _repeatMode == AudioServiceRepeatMode.all ? 0 : _currentIndex;
  }

  int _getPreviousIndex() {
    final len = queue.value.length;
    return len == 0 ? 0 : (_currentIndex - 1 + len) % len;
  }

  bool get _isAtEnd {
    final count = queue.value.length;
    if (count == 0) return true;
    return _currentIndex == count - 1;
  }

  // ---------------------------------------------------------------------------
  // Transport controls
  // ---------------------------------------------------------------------------

  @override
  Future<void> stop() async {
    await _backend.stop();
    await super.stop();
    _updateWidget();
  }

  @override
  Future<void> play() async {
    if (_backend.state == EnginePlaybackState.idle) {
      await _playCurrent();
    } else {
      await _backend.play();
    }
  }

  @override
  Future<void> pause() => _backend.pause();

  @override
  Future<void> seek(Duration position) => _backend.seek(position);

  @override
  Future<void> skipToNext() async {
    if (queue.value.isEmpty) return;
    if (_repeatMode == AudioServiceRepeatMode.none && _isAtEnd) {
      stop();
      return;
    }
    _currentIndex = _getNextIndex();
    await _playCurrent();
  }

  @override
  Future<void> skipToPrevious() async {
    if (queue.value.isEmpty) return;
    if (_backend.position.inSeconds > 3) {
      await _backend.seek(Duration.zero);
      return;
    }
    _currentIndex = _getPreviousIndex();
    await _playCurrent();
  }

  @override
  Future<void> playMediaItem(MediaItem mediaItem) async {
    final index = queue.value.indexWhere((item) => item.id == mediaItem.id);
    if (index == -1) return;
    _currentIndex = index;
    await _playCurrent();
  }

  /// Play a specific song. If [song.path] is already in the queue, jumps to
  /// that position; otherwise no-op (the caller is expected to call
  /// [setPlaylist] first to establish the queue context).
  Future<void> playSong(Song song) async {
    final index = queue.value.indexWhere((item) => item.id == song.path);
    if (index == -1) return;
    _currentIndex = index;
    await _playCurrent();
  }

  /// Update the tracked queue index without triggering playback.
  /// Used after a queue reorder to keep the now-playing song at the right
  /// index. Does NOT call `_syncQueueSignal` — the UI signal was already
  /// updated by the reorder.
  void updateQueueIndex(int newIndex) {
    _currentIndex = newIndex;
    _updateWidget();
  }

  // ---------------------------------------------------------------------------
  // Normalization
  // ---------------------------------------------------------------------------

  void setNormalizationEnabled(bool enabled) {
    _normalizationEnabled = enabled;
    final current = mediaItem.value;
    if (current != null) _applyNormalization(current.id);
  }

  void setNormalizationTargetLufs(double lufs) {
    _normalizationTargetLufs = lufs;
    if (_normalizationEnabled) {
      final current = mediaItem.value;
      if (current != null) _applyNormalization(current.id);
    }
  }

  Future<void> setPlaybackSpeed(double speed) async {
    _playbackSpeed = speed;
    try {
      await _backend.setPlaybackParams(
        speed: speed,
        pitch: settingsSignal.playbackPitch.value,
        syncPitch: settingsSignal.syncPitchWithSpeed.value,
      );
    } catch (_) {
      // setSpeed is supported on every backend we ship with, but stay safe.
    }
  }

  Future<void> setPlaybackPitch(double pitch) async {
    try {
      await _backend.setPlaybackParams(
        speed: _playbackSpeed,
        pitch: pitch,
        syncPitch: settingsSignal.syncPitchWithSpeed.value,
      );
    } catch (_) {
      // setPitch is unsupported on some platforms; no-op.
    }
  }

  /// Sets the crossfade length for the transition into the next track.
  ///
  /// Zero means gapless.
  Future<void> setCrossfade(Duration duration) async {
    try {
      await _backend.setCrossfade(duration);
    } catch (_) {
      // The MPV engine has no crossfade; no-op.
    }
  }

  /// Pushes the DSP parameters (EQ, reverb, gain) into the engine.
  Future<void> setDsp(DspSettings settings) async {
    try {
      await _backend.setDsp(settings);
    } catch (_) {
      // The MPV engine has no EQ; no-op.
    }
  }

  /// The DSP parameters built from the current settings.
  ///
  /// The normalisation gain is folded in as the `gainDb` slot, so the
  /// engine can apply it without a second call.
  DspSettings _currentDsp() {
    final trackId = mediaItem.value?.id;
    var gainDb = 0.0;
    if (_normalizationEnabled && trackId != null) {
      var trackGain = _gainMap[trackId] ?? 0.0;
      if (trackGain.isNaN || trackGain.isInfinite) trackGain = 0;
      gainDb = trackGain + (_normalizationTargetLufs + 14.0);
    }

    return DspSettings(
      volume: 1.0,
      gainDb: gainDb,
      eqEnabled: settingsSignal.eqEnabled.value,
      eqGainsDb: settingsSignal.eqGainsDb.value.toList(),
      eqPreampDb: settingsSignal.eqPreampDb.value,
      reverbEnabled: settingsSignal.reverbEnabled.value,
      reverbMix: settingsSignal.reverbMix.value,
      reverbRoomSize: settingsSignal.reverbRoomSize.value,
      reverbDamping: settingsSignal.reverbDamping.value,
      speed: _playbackSpeed,
      pitchCents: (settingsSignal.playbackPitch.value - 1.0) * 1200.0,
      syncPitch: settingsSignal.syncPitchWithSpeed.value,
    );
  }

  /// Pushes the current DSP settings into the engine.
  Future<void> pushDspSettings() async {
    await setDsp(_currentDsp());
  }

  void setGainMap(Map<String, double> gainMap) {
    _gainMap
      ..clear()
      ..addAll(gainMap);
  }

  void updateGain(String path, double gainDb) {
    _gainMap[path] = gainDb;
  }

  void _applyNormalization(String trackId) {
    // The fouca engine applies the gain in its DSP chain, so the volume
    // stays at unity there.
    if (_backend.supportsDsp) {
      pushDspSettings();
      return;
    }

    if (!_normalizationEnabled) {
      _backend.setVolume(1.0);
      return;
    }
    var gainDb = _gainMap[trackId] ?? 0.0;
    if (gainDb.isNaN || gainDb.isInfinite) gainDb = 0;
    final adjusted = gainDb + (_normalizationTargetLufs + 14.0);
    final volume = pow(10.0, adjusted / 20.0).clamp(0.1, 2.0).toDouble();
    _backend.setVolume(volume);
  }

  // ---------------------------------------------------------------------------
  // Queue signal bridge
  // ---------------------------------------------------------------------------

  /// Notify [QueueSignal] that the underlying [queue] / [currentIndex] /
  /// shuffle order have changed. The signal mirrors the handler's
  /// canonical state (path list + current index) and persists to disk.
  void _syncQueueSignal() {
    if (_currentIndex < 0 || queue.value.isEmpty) {
      queueSignal.syncFromHandler(playbackOrder: const [], currentIndex: -1);
      return;
    }

    // The handler always plays in queue.value order — shuffle (if any) is
    // already baked into the order by the caller (AudioSignal).
    queueSignal.syncFromHandler(
      playbackOrder: queue.value.map((i) => i.id).toList(growable: false),
      currentIndex: _currentIndex,
    );

    _scheduleRadioFill();
  }

  /// Push [path] onto the played-history signal (newest first), deduped
  /// and capped to [QueueSignal.historyLimit]. Called from
  /// [_playCurrent] so the Played section only grows on actual song
  /// changes, not on every queue sync.
  void _recordHistory(String path) {
    final existing = queueSignal.history.value;
    if (existing.isNotEmpty && existing.first == path) return;
    final next = <String>[path, ...existing.where((p) => p != path)];
    if (next.length > QueueSignal.historyLimit) {
      next.removeRange(QueueSignal.historyLimit, next.length);
    }
    queueSignal.history.value = next;
  }

  void _scheduleRadioFill() {
    if (!audioSignal.isRadioMode.value) return;
    if (mediaItem.value == null) return;
    final remaining = queue.value.length - _currentIndex - 1;
    if (remaining > 3) return;
    // Debounce so a burst of queue updates doesn't trigger multiple fills.
    _radioFillDebounce?.cancel();
    _radioFillDebounce = Timer(
      const Duration(milliseconds: 250),
      _fillRadioQueue,
    );
  }

  Future<void> _fillRadioQueue() async {
    if (_isFillingRadio || _isDisposed) return;
    final current = mediaItem.value;
    if (current == null || !current.id.isYt) return;

    _isFillingRadio = true;
    try {
      // Drain the prefetch batch first — no API call needed.
      if (audioSignal.radioPrefetchBatch.value.isNotEmpty) {
        _lastRadioSeedVideoId = current.id.substring(3);
        _radioFillAttempts = 0;
        final batch = audioSignal.radioPrefetchBatch.value.toList();
        audioSignal.radioPrefetchBatch.clear();
        audioSignal.cacheRadioSongs(batch);
        audioCacheService.prefetchRadioSongs(batch, limit: 5);
        await _addRadioBatchItems(batch);
        return;
      }

      // Prefetch batch is empty — need to fetch from API.
      final videoId = current.id.substring(3);

      // Cancel if the queue has drifted away from radio (user skipped/seeked).
      if (_lastRadioSeedVideoId != null && _lastRadioSeedVideoId != videoId) {
        return;
      }

      final songs = await youtubeDatasource.getRadioSongs(videoId);
      if (_isDisposed) return;

      if (songs.isEmpty) {
        _radioFillAttempts++;
        debugPrint('Radio fill failed, attempt $_radioFillAttempts');
        return;
      }
      _radioFillAttempts = 0;
      _lastRadioSeedVideoId = videoId;

      audioSignal.cacheRadioSongs(songs);
      audioSignal.radioPrefetchBatch.addAll(songs);
      audioCacheService.prefetchRadioSongs(songs, limit: 5);
      await _addRadioBatchItems(songs);
    } finally {
      _isFillingRadio = false;
    }
  }

  Future<void> _addRadioBatchItems(List<Song> songs) async {
    final items = songs.map((song) {
      final songVideoId = song.isYt
          ? song.path.substring(3)
          : '';
      final artUri = Uri.parse(youtubeDatasource.getArtworkUrl(songVideoId));
      return MediaItem(
        id: song.path,
        album: song.album ?? 'YouTube Music',
        title: song.title,
        artist: song.artist,
        duration: song.duration,
        artUri: artUri,
        extras: {'path': song.path, 'hasAlbumArt': song.hasAlbumArt},
      );
    }).toList();
    await addRadioBatch(items);
  }

  // ---------------------------------------------------------------------------
  // Playback orchestration
  // ---------------------------------------------------------------------------

  /// Orchestrates a single "play the current item" cycle. Safe to call
  /// concurrently — each call is serialized via [_activeToken] and any
  /// superseded call bails out at the next await boundary.
  Future<void> _playCurrent() async {
    if (_isDisposed || queue.value.isEmpty) return;

    // Pause the underlying player immediately so the previous track doesn't
    // keep playing while we resolve a new source.
    if (_backend.isPlaying) await _backend.pause();

    final token = _LoadToken(++_loadGeneration);
    _activeToken = token;

    final baseItem = queue.value[_currentIndex];
    _syncQueueSignal();

    try {
      var item = await _resolveArt(baseItem, token);
      _throwIfCancelled(token);

      // Record history only after the load is confirmed non-stale.
      _recordHistory(baseItem.id);

      // Publish metadata early so the UI updates with the new selection.
      // Cancellation past this point is fine: a newer load will overwrite
      // mediaItem with its own item.
      mediaItem.add(item);
      _applyNormalization(item.id);

      final source = await _resolveSource(item, token);
      _throwIfCancelled(token);

      // A progressive stream is played straight from the download buffer,
      // so the first samples come out long before the track is fully
      // fetched.
      if (source.isStream) {
        await _backend.loadStream(source.streamHandle!);
        _throwIfCancelled(token);

        await _backend.play();
        _consecutiveErrors = 0;
        return;
      }

      // The backend loads local files by path. Streaming sources are
      // resolved to a cached file first, so both engines see a plain path.
      final localPath = source.localPath;
      if (localPath == null) {
        throw StateError('no playable source for this track');
      }

      await _backend.setFile(localPath);
      _throwIfCancelled(token);

      await _backend.play();
      _consecutiveErrors = 0;

      // The engine crossfades into the next track, so it has to be told
      // about it while the current one is still playing.
      await _queueNextTrack();
    } on _LoadCancelled {
      // Normal control flow; no logging.
    } on PlayerInterruptedException {
      // Already handled by the player; no-op.
    } catch (e) {
      if (e.toString().contains('Loading interrupted')) return;
      // Only surface errors for the still-active load.
      if (_activeToken == token) {
        _consecutiveErrors++;
        // Surface the failure to the user. `_resolveSource` already set
        // a specific message on the signal when the failure was an
        // "could not resolve YouTube stream" — fall back to the raw
        // exception text for everything else so the user isn't left
        // guessing why a track silently skipped.
        if (audioSignal.lastPlaybackError.value == null) {
          audioSignal.lastPlaybackError.value = e.toString();
        }
        // Only toast on the first error of a sequence so a bad
        // streak doesn't spam the user.
        if (_consecutiveErrors == 1) {
          ToastService.show(
            audioSignal.lastPlaybackError.value ?? 'Playback failed',
            variant: AppToastVariant.error,
          );
        }
        playbackState.add(
          playbackState.value.copyWith(
            processingState: AudioProcessingState.error,
          ),
        );
        // Don't strand the user on a broken track — advance the queue
        // so the next song has a chance to play (up to 3 consecutive failures).
        if (_consecutiveErrors < 3 && queue.value.length > 1) {
          await Future.delayed(const Duration(milliseconds: 500));
          if (_activeToken == token && !_isDisposed) {
            unawaited(skipToNext());
          }
        } else if (_consecutiveErrors >= 3) {
          debugPrint(
            'MyAudioHandler: Playback failed 3 consecutive times, stopping auto-advance',
          );
          _consecutiveErrors = 0;
          await pause();
        }
      }
    } finally {
      // Pre-cache the next track only if this load is still the active one.
      if (_activeToken == token &&
          !_isDisposed &&
          settingsSignal.enablePreCaching.value) {
        _preCacheNext();
      }
    }
  }

  /// Throws [_LoadCancelled] if [token] has been superseded by a newer load
  /// or the handler has been disposed.
  void _throwIfCancelled(_LoadToken token) {
    if (_isDisposed || token != _activeToken) throw const _LoadCancelled();
  }

  /// Resolves the art URI for [item], mutating and returning a copy with the
  /// art URI set. Yields (does not cancel) if [token] becomes stale — the
  /// next code path will throw.
  Future<MediaItem> _resolveArt(MediaItem item, _LoadToken token) async {
    if (!item.id.isStreaming &&
        item.artUri == null &&
        item.extras?['hasAlbumArt'] == true) {
      final uri = await _artCache.getArtUri(item.id);
      if (token != _activeToken || _isDisposed) return item;
      if (uri == null) return item;
      final updated = item.copyWith(artUri: uri);
      final newQueue = List<MediaItem>.from(queue.value)
        ..[_currentIndex] = updated;
      queue.add(newQueue);
      return updated;
    }

    if (item.id.isYt) {
      final videoId = item.id.substring(3);
      final cached = _artCache.getArtPathSync(item.id);
      if (cached != null) return item.copyWith(artUri: Uri.file(cached));

      final thumb = Uri.parse(youtubeDatasource.getArtworkUrl(videoId));
      _artCache.getArt(item.id); // background download
      return item.copyWith(artUri: thumb);
    }

    return item;
  }

  /// Resolves the audio source for [item] (file, cache, or fresh download).
  /// Throws [_LoadCancelled] on supersession.
  Future<_ResolvedSource> _resolveSource(
    MediaItem item,
    _LoadToken token,
  ) async {
    if (item.id.isStreaming) {
      final id = item.id;
      final source = id.isYt
          ? SongSource.youtubeMusic
          : id.isSc
              ? SongSource.soundcloud
              : SongSource.youtubeMusic;
      final providerId = id.substring(id.indexOf(':') + 1);

      // Cache hit → play cached file directly.
      final cached = audioCacheService.getCachedPath(source, providerId);
      if (cached != null) {
        debugPrint('MyAudioHandler: cache hit for $providerId');
        _throwIfCancelled(token);
        return _ResolvedSource.file(cached);
      }

      _throwIfCancelled(token);

      // Decide download base path.
      final String downloadBase;
      final bool useCache;
      if (settingsSignal.enableStreamCaching.value) {
        await audioCacheService.init();
        downloadBase = await audioCacheService.filePathFor(source, providerId);
        useCache = true;
      } else {
        final tmp = Directory.systemTemp;
        downloadBase = '${tmp.path}/ecilaes_stream_$providerId';
        useCache = false;
      }
      _throwIfCancelled(token);

      // The fouca engine can play a track straight from the download
      // buffer, so the first samples come out long before the whole track
      // was fetched. The MPV engine keeps the file-first path.
      if (_backend.supportsProgressiveStreaming) {
        final progressive = await _openProgressive(
          source,
          providerId,
          useCache ? downloadBase : '',
        );
        _throwIfCancelled(token);
        if (progressive != null) {
          debugPrint(
            'MyAudioHandler: streaming $providerId progressively '
            '(handle ${progressive.handle})',
          );
          return _ResolvedSource.stream(progressive.handle);
        }
        // The native resolver could not handle it, so the file-first path
        // takes over.
        debugPrint(
          'MyAudioHandler: progressive streaming unavailable for $providerId, '
          'falling back to a full download',
        );
      }

      File? file;
      if (item.id.isYt) {
        // YouTube Music: yt-dlp (handles PoToken/VISIONOS client).
        debugPrint('MyAudioHandler: cache miss for $providerId, downloading via yt-dlp');
        if (useCache) {
          file = await audioCacheService.cacheStream(source, providerId);
        } else {
          file = await youtubeService.downloadAudioToFile(providerId, downloadBase);
        }
        _throwIfCancelled(token);
        if (file == null) {
          audioSignal.lastPlaybackError.value =
              'yt-dlp failed to download $providerId';
          throw Exception('yt-dlp download failed for $providerId');
        }
        audioSignal.lastPlaybackError.value = null;
      } else if (item.id.isSc) {
        // SoundCloud: use the registered stream service.
        debugPrint('MyAudioHandler: downloading $providerId via SC stream service');
        if (useCache) {
          file = await audioCacheService.cacheStream(source, providerId);
        } else {
          final streamService = providerRegistry.streamService(source);
          file = await streamService.downloadAudioToFile(providerId, downloadBase);
        }
        _throwIfCancelled(token);
        if (file == null) {
          audioSignal.lastPlaybackError.value =
              'Failed to download $providerId';
          throw Exception('SC download failed for $providerId');
        }
        audioSignal.lastPlaybackError.value = null;
      } else {
        throw UnimplementedError(
          'Streaming provider for ${item.id} is not registered. '
          'Register it in main.dart with providerRegistry.register().',
        );
      }
      debugPrint(
        'MyAudioHandler: ✓ downloaded ${file.path} '
        '(${(await file.length() ~/ 1024)} KB)',
      );
      return _ResolvedSource.file(file.path);
    }
    return _ResolvedSource.file(item.id);
  }

  /// Tells the engine which track plays next, so it can crossfade into it.
  ///
  /// Only a local file can be queued, because the engine has to open it
  /// before the current track runs out. A streaming track is skipped: the
  /// engine falls back to the plain queue transition.
  Future<void> _queueNextTrack() async {
    if (_isDisposed || queue.value.isEmpty) return;
    if (settingsSignal.crossfadeSeconds.value <= 0) return;

    final nextIndex = _getNextIndex();
    if (nextIndex == _currentIndex) return;

    final next = queue.value[nextIndex];
    if (next.id.isStreaming) return;

    try {
      await _backend.queueNext(next.id);
    } catch (e) {
      debugPrint('MyAudioHandler: queueNext failed: $e');
    }
  }

  /// Opens a progressive stream for [providerId] through its provider.
  ///
  /// Returns null when the provider has no progressive path or the native
  /// resolver failed, so the caller can fall back to a full download.
  Future<ProgressiveStream?> _openProgressive(
    SongSource source,
    String providerId,
    String cachePath,
  ) async {
    try {
      final streamService = providerRegistry.streamService(source);
      return await streamService.openStream(
        providerId,
        preferHighQuality: settingsSignal.preferHighQualityStream.value,
        cachePath: cachePath,
      );
    } catch (e) {
      debugPrint('MyAudioHandler: progressive open failed for $providerId: $e');
      return null;
    }
  }

  void _preCacheNext() {
    if (_isDisposed || queue.value.isEmpty) return;

    final nextIndex = _getNextIndex();
    if (nextIndex == _currentIndex) return;

    final next = queue.value[nextIndex];
    if (!next.id.isYt) return;

    final videoId = next.id.substring(3);
    if (audioCacheService.getCachedPath(SongSource.youtubeMusic, videoId) != null) return;
    if (audioCacheService.isCaching(SongSource.youtubeMusic, videoId)) return;
    audioCacheService.cacheStream(SongSource.youtubeMusic, videoId);
  }

  // ---------------------------------------------------------------------------
  // History tracking
  // ---------------------------------------------------------------------------

  void _handleHistoryTracking(bool isPlaying) {
    final currentId = mediaItem.value?.id;

    if (currentId != _lastTrackId) {
      _historyTimer?.cancel();
      _historyTimer = null;
      _hasRecordedCurrent = false;
      _lastTrackId = currentId;
    }

    if (isPlaying &&
        !_hasRecordedCurrent &&
        currentId != null &&
        !currentId.isStreaming) {
      _historyTimer ??= Timer(const Duration(seconds: 40), () async {
        if (mediaItem.value?.id == currentId && !_hasRecordedCurrent) {
          _hasRecordedCurrent = true;
          await PlaybackHistoryService.recordPlay(currentId);
          if (!_isDisposed) await audioSignal.refreshHistory();
        }
      });
    } else if (!isPlaying) {
      if (!_hasRecordedCurrent && _historyTimer != null) {
        _historyTimer?.cancel();
        _historyTimer = null;
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Android home-screen widget
  // ---------------------------------------------------------------------------

  Future<void> _updateWidget() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;

    try {
      final item = mediaItem.value;
      final isPlaying = playbackState.value.playing;
      final isIdle =
          playbackState.value.processingState == AudioProcessingState.idle;

      if (item == null || isIdle) {
        await HomeWidget.saveWidgetData<String>('title', 'Not Playing');
        await HomeWidget.saveWidgetData<String>('artist', '-');
        await HomeWidget.saveWidgetData<bool>('isPlaying', false);
        await HomeWidget.saveWidgetData<String?>('artPath', null);
      } else {
        await HomeWidget.saveWidgetData<String>('title', item.title);
        await HomeWidget.saveWidgetData<String>('artist', item.artist ?? '-');
        await HomeWidget.saveWidgetData<bool>('isPlaying', isPlaying);

        String? artPath;
        final artUri = item.artUri;
        if (artUri != null && artUri.isScheme('file')) {
          artPath = artUri.toFilePath();
        }
        await HomeWidget.saveWidgetData<String?>('artPath', artPath);
      }

      await HomeWidget.updateWidget(
        name: 'MusicWidgetProvider',
        androidName: 'MusicWidgetProvider',
      );
    } catch (e) {
      debugPrint('Widget update failed: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Disposal
  // ---------------------------------------------------------------------------

  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;

    // Bump generation so any in-flight load throws _LoadCancelled on its
    // next check.
    _loadGeneration++;
    _activeToken = null;

    _radioFillDebounce?.cancel();
    _historyTimer?.cancel();

    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();

    for (final sub in _backendSubscriptions) {
      await sub.cancel();
    }
    _backendSubscriptions.clear();

    await _positionController.close();

    // Dispose the active backend. It only silences the shared player; the
    // player itself is owned by the handler and disposed below.
    try {
      await _backend.dispose();
    } catch (_) {}

    try {
      await _player.dispose();
    } catch (_) {}
  }
}
