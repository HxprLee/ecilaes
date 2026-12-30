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

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';

import '../models/song.dart';
import '../models/song_extensions.dart';
import '../signals/audio_signal.dart';
import 'tidal_match_service.dart';
import 'provider_priority_service.dart';
import 'streaming/provider_registry.dart';
import 'streaming/providers/monochrome/hifi_client.dart';
import 'streaming/providers/monochrome/monochrome_stream_service.dart';
import '../signals/settings_signal.dart';
import '../signals/queue_signal.dart';
import 'youtube_datasource.dart';
import 'album_art_cache.dart';
import 'audio_cache_service.dart';
import 'fouca/fouca_engine.dart';
import 'playback_pitch.dart';
import 'playback_history_service.dart';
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
  /// The one and only playback engine.
  ///
  /// It is created asynchronously, because the native bridge has to be
  /// initialized first. Every transport method awaits [_engineReady] before
  /// it touches the engine.
  FoucaEngine? _engine;

  /// Completes once the engine exists — or with the reason it could not
  /// be created.
  late final Future<FoucaEngine> _engineReady;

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

  final AlbumArtCache _artCache = AlbumArtCache();

  // History tracking (long-term analytics, not queue history).
  Timer? _historyTimer;
  bool _hasRecordedCurrent = false;
  String? _lastTrackId;

  // Radio queue auto-fill guard
  bool _isFillingRadio = false;
  Timer? _radioFillDebounce;
  int _radioFillAttempts = 0;

  // Audio normalization
  bool _normalizationEnabled = false;
  double _normalizationTargetLufs = -14.0;
  final Map<String, double> _gainMap = {};

  // Playback speed & pitch — applied to _player via setPlaybackSpeed/setPlaybackPitch
  // and read back through player.speed / player.pitch streams.

  MyAudioHandler() {
    _engineReady = _createEngine();
    _init();
  }

  /// Creates the engine and wires its streams.
  ///
  /// There is no fallback engine any more: when the native library is
  /// missing the handler says so loudly instead of silently degrading.
  Future<FoucaEngine> _createEngine() async {
    final engine = await FoucaEngine.create();
    if (engine == null) {
      throw StateError(
        'the fouca native library is missing — run scripts/build_fouca.sh',
      );
    }
    _engine = engine;
    _attachEngineListeners(engine);
    return engine;
  }

  /// Awaits the engine, or throws the reason it is unavailable.
  Future<FoucaEngine> _requireEngine() async {
    try {
      return await _engineReady;
    } catch (e) {
      throw StateError('$e');
    }
  }

  // ---------------------------------------------------------------------------
  // Public surface
  // ---------------------------------------------------------------------------

  /// The active engine.
  ///
  /// Null until the native library has been loaded.
  FoucaEngine? get engine => _engine;

  /// The playhead position stream.
  ///
  /// The engine is stable for the handler's lifetime, so consumers can
  /// subscribe to it directly.
  Stream<Duration> get positionStream => _positionController.stream;

  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();

  /// The playhead position.
  Duration _position = Duration.zero;
  Duration get position => _position;

  /// The loaded item's duration.
  Duration? _duration;
  Duration? get duration => _duration;

  // ---------------------------------------------------------------------------
  // Initialization
  // ---------------------------------------------------------------------------

  Future<void> _init() async {
    _normalizationEnabled = settingsSignal.audioNormalization.value;
    _normalizationTargetLufs = settingsSignal.normalizationTargetLufs.value;

    _subscriptions.add(
      mediaItem.listen((item) {
        if (!_isDisposed && item != null) _updateWidget();
      }),
    );
  }

  /// Subscribes to the engine's streams.
  void _attachEngineListeners(FoucaEngine engine) {
    _subscriptions.add(
      engine.stateStream.listen(_onEngineStateChanged),
    );
    _subscriptions.add(
      engine.positionStream.listen((position) {
        if (_isDisposed) return;
        _position = position;
        playbackState.add(
          playbackState.value.copyWith(updatePosition: position),
        );
        _positionController.add(position);
      }),
    );
    _subscriptions.add(
      engine.durationStream.listen(_onDurationChanged),
    );
    _subscriptions.add(
      engine.completedStream.listen((_) => _onPlaybackCompleted()),
    );
    _subscriptions.add(
      engine.errorStream.listen(_onEngineError),
    );
  }

  /// Maps an engine state onto the media session state.
  static AudioProcessingState _mapEngineState(FoucaEngineState state) {
    return switch (state) {
      FoucaEngineState.idle => AudioProcessingState.idle,
      FoucaEngineState.loading => AudioProcessingState.loading,
      FoucaEngineState.ready => AudioProcessingState.ready,
      FoucaEngineState.playing => AudioProcessingState.ready,
      FoucaEngineState.paused => AudioProcessingState.ready,
      FoucaEngineState.completed => AudioProcessingState.completed,
      FoucaEngineState.error => AudioProcessingState.error,
    };
  }

  void _onEngineStateChanged(FoucaEngineState state) {
    if (_isDisposed) return;

    final playing = state == FoucaEngineState.playing;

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
        processingState: _mapEngineState(state),
        playing: playing,
        updatePosition: _position,
        speed: settingsSignal.playbackSpeed.value,
        queueIndex: _currentIndex,
        shuffleMode: AudioServiceShuffleMode.none,
        repeatMode: _repeatMode,
      ),
    );
    _updateWidget();
    _handleHistoryTracking(playing);
  }

  /// Surfaces an engine error to the user.
  ///
  /// The reason comes from the native side, so a refused track says what
  /// YouTube said instead of "playback failed".
  void _onEngineError(String reason) {
    if (_isDisposed) return;

    audioSignal.lastPlaybackError.value = reason;
    ToastService.show(reason, variant: AppToastVariant.error);
    playbackState.add(
      playbackState.value.copyWith(
        processingState: AudioProcessingState.error,
      ),
    );
  }

  /// Handles the end of the current item.
  void _onPlaybackCompleted() {
    if (_isDisposed) return;

    // Keep the radio continuation chain fresh as the playhead advances.
    final current = mediaItem.value;
    if (current != null && current.id.isYt && audioSignal.isRadioMode.value) {
      audioSignal.advanceRadioSeed(current.id.streamingId);
    }

    // Repeat-one reopens the same index (see _getNextIndex), repeat-all
    // advances and wraps. Both go through _playCurrent, which reloads the
    // source: after the track ended the engine has no current track left, so
    // a seek/play pair would have nothing to act on and the song would stop.
    if (_repeatMode == AudioServiceRepeatMode.none && _isAtEnd) {
      audioSignal.notifyPlaybackCompleted();
      stop();
    } else {
      skipToNext();
    }
  }

  void _onDurationChanged(Duration? duration) {
    if (_isDisposed || duration == null) return;
    _duration = duration;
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
      final url = youtubeDatasource.getCachedSongArtworkUrl(song);
      if (url.isNotEmpty) artUri = Uri.parse(url);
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
    if (items.isEmpty || _isDisposed || !audioSignal.isRadioMode.value) return;
    final newQueue = [...queue.value, ...items];
    queue.add(newQueue);
    _syncQueueSignal();
  }

  /// Truncate the handler's canonical queue to the played prefix (including
  /// the current item) and mirror it into [QueueSignal]. Cancels any pending
  /// radio fill so truncation cannot immediately be undone by a refill.
  Future<void> clearUpNext() async {
    _radioFillDebounce?.cancel();
    _radioFillDebounce = null;
    _radioFillAttempts = 0;
    final keep = _currentIndex >= 0
        ? (_currentIndex + 1).clamp(0, queue.value.length)
        : 0;
    if (keep == queue.value.length) {
      _syncQueueSignal();
      return;
    }
    queue.add(queue.value.sublist(0, keep));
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
    final engine = await _requireEngine();
    await engine.stop();
    await super.stop();
    _updateWidget();
  }

  @override
  Future<void> play() async {
    final engine = await _requireEngine();
    if (engine.state == FoucaEngineState.idle) {
      await _playCurrent();
    } else {
      await engine.play();
    }
  }

  @override
  Future<void> pause() async {
    final engine = await _requireEngine();
    await engine.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    final engine = await _requireEngine();
    await engine.seek(position);
  }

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
    if (_position.inSeconds > 3) {
      final engine = await _requireEngine();
      await engine.seek(Duration.zero);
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
    try {
      final engine = await _requireEngine();
      final sync = settingsSignal.syncPitchWithSpeed.value;
      await engine.setPlaybackParams(
        speed: speed,
        pitchCents: clampedPlaybackPitchCents(
          settingsSignal.playbackPitch.value,
          syncWithSpeed: sync,
          speed: speed,
        ),
        syncPitch: sync,
      );
      // Keep the media session's speed current so lock-screen /
      // notification position extrapolation uses the live tempo.
      playbackState.add(playbackState.value.copyWith(speed: speed));
    } catch (_) {
      // The engine may not be up yet; the settings effect re-applies it.
    }
  }

  Future<void> setPlaybackPitch(double pitch) async {
    try {
      final engine = await _requireEngine();
      await engine.setPlaybackParams(
        // The live speed, not the mirror: the mirror is only updated by
        // `setPlaybackSpeed`, so it goes stale after a restart or an
        // external change — and a stale speed makes the engine compute
        // the wrong pitch offset.
        speed: settingsSignal.playbackSpeed.value,
        pitchCents: clampedPlaybackPitchCents(
          pitch,
          syncWithSpeed: settingsSignal.syncPitchWithSpeed.value,
          speed: settingsSignal.playbackSpeed.value,
        ),
        syncPitch: settingsSignal.syncPitchWithSpeed.value,
      );
    } catch (_) {
      // The engine may not be up yet; the settings effect re-applies it.
    }
  }

  /// Sets the crossfade length for the transition into the next track.
  ///
  /// Zero means gapless.
  Future<void> setCrossfade(Duration duration) async {
    try {
      final engine = await _requireEngine();
      await engine.setCrossfade(duration);
    } catch (_) {
      // The engine may not be up yet; the settings effect re-applies it.
    }
  }

  /// Pushes the DSP parameters (EQ, reverb, gain) into the engine.
  Future<void> setDsp(DspSettings settings) async {
    try {
      final engine = await _requireEngine();
      await engine.setDspSettings(settings);
    } catch (_) {
      // The engine may not be up yet; the settings effect re-applies it.
    }
  }

  /// The DSP parameters built from the current settings.
  ///
  /// The normalisation gain is folded in as the `gainDb` slot, so the
  /// engine can apply it without a second call.
  ///
  /// A streamed track is skipped: the native engine already corrects
  /// YouTube's loudness, and adding the target term on top of that would
  /// be a second gain path. It is also the wrong gain — a stream carries
  /// no ReplayGain tags, so `trackGain` is zero and the target term
  /// would push a loud track straight past full scale.
  DspSettings _currentDsp() {
    final trackId = mediaItem.value?.id;
    var gainDb = 0.0;
    if (_normalizationEnabled && trackId != null && !trackId.isStreaming) {
      var trackGain = _gainMap[trackId] ?? 0.0;
      if (trackGain.isNaN || trackGain.isInfinite) trackGain = 0;
      // The target term is the offset from the reference loudness the
      // track gain is measured against (-14 LUFS).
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
      speed: settingsSignal.playbackSpeed.value,
      pitchCents: clampedPlaybackPitchCents(
        settingsSignal.playbackPitch.value,
        syncWithSpeed: settingsSignal.syncPitchWithSpeed.value,
        speed: settingsSignal.playbackSpeed.value,
      ),
      syncPitch: settingsSignal.syncPitchWithSpeed.value,
      dseeEnabled: settingsSignal.dseeHxEnabled.value,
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
    // The engine applies the gain in its DSP chain, so the volume stays at
    // unity.
    pushDspSettings();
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
    _preCacheUpcoming();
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

  void cancelRadioFill() {
    _radioFillDebounce?.cancel();
    _radioFillDebounce = null;
    _isFillingRadio = false;
    _radioFillAttempts = 0;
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
    if (_isFillingRadio || _isDisposed || !audioSignal.isRadioMode.value) return;
    final current = mediaItem.value;
    if (current == null || !current.id.isYt) return;
    final videoId = current.id.streamingId;
    final generation = audioSignal.radioGeneration;

    _isFillingRadio = true;
    try {
      // Drain the staging buffer first — no API call needed.
      if (audioSignal.radioPrefetchBatch.value.isNotEmpty) {
        _radioFillAttempts = 0;
        final batch = audioSignal.radioPrefetchBatch.value.toList();
        audioSignal.radioPrefetchBatch.clear();
        await audioSignal.ingestRadioBatchForHandler(
          batch,
          seedVideoId: videoId,
          generation: generation,
        );
        return;
      }

      // A single dead seed should not hammer the API on every sync.
      if (_radioFillAttempts >= 3) return;

      final songs = await youtubeDatasource.getRadioSongs(videoId);
      if (_isDisposed || generation != audioSignal.radioGeneration) return;
      if (audioSignal.radioPrefetchBatch.value.isNotEmpty) return;

      if (songs.isEmpty) {
        _radioFillAttempts++;
        debugPrint('Radio fill failed, attempt $_radioFillAttempts');
        return;
      }
      _radioFillAttempts = 0;

      await audioSignal.ingestRadioBatchForHandler(
        songs,
        seedVideoId: videoId,
        generation: generation,
      );
    } finally {
      _isFillingRadio = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Playback orchestration
  // ---------------------------------------------------------------------------

  /// Orchestrates a single "play the current item" cycle. Safe to call
  /// concurrently — each call is serialized via [_activeToken] and any
  /// superseded call bails out at the next await boundary.
  Future<void> _playCurrent() async {
    if (_isDisposed || queue.value.isEmpty) return;

    final engine = await _requireEngine();

    // Pause the engine immediately so the previous track doesn't keep
    // playing while we resolve a new source.
    if (engine.state == FoucaEngineState.playing) await engine.pause();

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
        await engine.loadStream(source.streamHandle!);
        _throwIfCancelled(token);

        await engine.play();
        _consecutiveErrors = 0;
        audioSignal.lastPlaybackError.value = null;
        return;
      }

      // The engine loads local files by path. Streaming sources are
      // resolved to a cached file first, so it sees a plain path.
      final localPath = source.localPath;
      if (localPath == null) {
        throw StateError('no playable source for this track');
      }

      await engine.setFile(localPath);
      _throwIfCancelled(token);

      await engine.play();
      _consecutiveErrors = 0;
      audioSignal.lastPlaybackError.value = null;

      // The engine crossfades into the next track, so it has to be told
      // about it while the current one is still playing.
      await _queueNextTrack();
    } on _LoadCancelled {
      // Normal control flow; no logging.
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
      // Pre-cache the next tracks only if this load is still the active one.
      if (_activeToken == token &&
          !_isDisposed &&
          _currentIndex < queue.value.length &&
          settingsSignal.enablePreCaching.value) {
        _preCacheUpcoming();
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
      final uri = await _artCache.getArtUri(item.id, song: audioSignal.resolveSong(item.id));
      if (token != _activeToken || _isDisposed) return item;
      if (uri == null) return item;
      final updated = item.copyWith(artUri: uri);
      final newQueue = List<MediaItem>.from(queue.value)
        ..[_currentIndex] = updated;
      queue.add(newQueue);
      return updated;
    }

    if (item.id.isYt) {
      final cached = _artCache.getArtPathSync(item.id);
      if (cached != null) return item.copyWith(artUri: Uri.file(cached));

      final song = audioSignal.resolveSong(item.id);
      // Sync cache-only lookup: the YTM artwork search must never sit on the
      // playback critical path ahead of _resolveSource.
      final url = youtubeDatasource.getCachedSongArtworkUrl(song);
      unawaited(_artCache.getArt(item.id, song: song)); // background download
      return url.isEmpty ? item : item.copyWith(artUri: Uri.parse(url));
    }

    return item;
  }

  /// Resolves the audio source for [item] (file, cache, or fresh download).
  /// Throws [_LoadCancelled] on supersession.
  Future<_ResolvedSource> _resolveSource(
    MediaItem item,
    _LoadToken token,
  ) async {
    if (!item.id.isStreaming) {
      audioSignal.servingAudioAsset.value = null;
      audioSignal.servingQualityLabel.value = null;
      return _ResolvedSource.file(item.id);
    }

    // 1. A downloaded copy is an ordinary local file and wins.
    final twin = await tidalMatchService.localTwinFor(item.id);
    _throwIfCancelled(token);
    if (twin != null) {
      audioSignal.servingAudioAsset.value = null;
      audioSignal.servingQualityLabel.value = null;
      return _ResolvedSource.file(twin);
    }

    // 2. Ask the priority resolver for concrete assets. An unmatched
    //    provider is simply absent, so the next one gets its chance.
    final assets = await providerPriorityService.resolveStreaming(
      item.id,
      item.title,
      item.artist ?? '',
      item.duration?.inMilliseconds ?? 0,
    );
    _throwIfCancelled(token);

    final failures = <String>[];
    for (final asset in assets) {
      _throwIfCancelled(token);
      try {
        final source = await _resolveFrom(asset, item, token);
        audioSignal.servingAudioAsset.value = asset;
        audioSignal.servingQualityLabel.value =
            asset.source == SongSource.monochrome
                ? switch (monochromeStreamService.lastResolvedQuality) {
                    TidalQuality.hiResLossless => 'Hi-Res Lossless',
                    TidalQuality.lossless => 'Lossless',
                    TidalQuality.high => 'High',
                    TidalQuality.low => 'Low',
                    null => null,
                  }
                : null;
        return source;
      } on _LoadCancelled {
        rethrow; // a superseded load must not fall through to another provider
      } catch (e) {
        failures.add('${asset.source.name}: $e');
      }
    }
    if (failures.isEmpty) {
      throw Exception('no audio provider could serve ${item.id}');
    }
    throw Exception(failures.join('; '));
  }

  /// Resolves one audio asset: cache hit → progressive → full download.
  ///
  /// The cache is keyed by the *serving* asset, not the YouTube id, because
  /// one Tidal recording can serve several songs and a re-match must not
  /// orphan the old entry.
  Future<_ResolvedSource> _resolveFrom(
    AudioAssetRef asset,
    MediaItem item,
    _LoadToken token,
  ) async {
    final source = asset.source;
    final providerId = asset.providerId;

    final cached = audioCacheService.getCachedPath(source, providerId);
    if (cached != null) {
      debugPrint('MyAudioHandler: cache hit for ${asset.path}');
      return _ResolvedSource.file(cached);
    }

    final String downloadBase;
    final bool useCache;
    if (settingsSignal.enableStreamCaching.value) {
      await audioCacheService.init();
      downloadBase = await audioCacheService.filePathFor(source, providerId);
      useCache = true;
    } else {
      final tmp = Directory.systemTemp;
      downloadBase = '${tmp.path}/ecilaes_stream_${source.name}_$providerId';
      useCache = false;
    }
    _throwIfCancelled(token);

    final progressive = await _openProgressive(
      source,
      providerId,
      useCache ? downloadBase : '',
    );
    _throwIfCancelled(token);
    if (progressive != null) {
      debugPrint(
        'MyAudioHandler: streaming ${asset.path} progressively '
        '(handle ${progressive.handle})',
      );
      return _ResolvedSource.stream(progressive.handle);
    }

    // The provider has no progressive path, so the file-first path takes
    // over. `canServeAudio` is the capability check: Monochrome deliberately
    // has no catalog datasource.
    if (!providerRegistry.canServeAudio(source)) {
      throw UnimplementedError(
        'Streaming provider $source is not registered for audio. '
        'Register it in providers.dart with registerAudio().',
      );
    }

    final file = await providerRegistry
        .streamService(source)
        .downloadAudioToFile(providerId, downloadBase);
    _throwIfCancelled(token);
    if (file == null) {
      throw Exception('download failed for ${asset.path}');
    }
    debugPrint(
      'MyAudioHandler: ✓ downloaded ${file.path} '
      '(${(await file.length() ~/ 1024)} KB)',
    );
    return _ResolvedSource.file(file.path);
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
      await (await _requireEngine()).queueNext(next.id);
    } catch (e) {
      debugPrint('MyAudioHandler: queueNext failed: $e');
    }
  }

  /// Opens a progressive stream for [providerId] through its provider.
  ///
  /// Returns null when the provider has no progressive path, so the caller
  /// can fall back to a full download. A resolution failure is *not*
  /// swallowed: the reason reaches the user, because a track that silently
  /// fails to play is the worst outcome.
  Future<ProgressiveStream?> _openProgressive(
    SongSource source,
    String providerId,
    String cachePath,
  ) async {
    final streamService = providerRegistry.streamService(source);
    try {
      return await streamService.openStream(
        providerId,
        cachePath: cachePath,
      );
    } on Exception catch (e) {
      // The native resolver reports *why* YouTube refused the track. That
      // reason is the most useful thing the user can be told, so it is
      // surfaced instead of a generic "playback failed".
      throw Exception('could not resolve stream: $e');
    }
  }

  /// Resolves the next tracks' first assets and caches them, without
  /// blocking the UI. A failed match simply leaves the later play to
  /// resolve again.
  void _preCacheUpcoming({int limit = 2}) {
    if (_isDisposed ||
        queue.value.isEmpty ||
        !settingsSignal.enablePreCaching.value) {
      return;
    }
    for (var offset = 1; offset <= limit; offset++) {
      final index = _currentIndex + offset;
      if (index >= queue.value.length) break;
      final next = queue.value[index];
      if (!next.id.isStreaming) continue;
      unawaited(_preCacheAsset(next));
    }
  }

  Future<void> _preCacheAsset(MediaItem next) async {
    try {
      final asset = await providerPriorityService.firstForDownload(
        next.id,
        next.title,
        next.artist ?? '',
        next.duration?.inMilliseconds ?? 0,
      );
      if (asset == null || _isDisposed) return;
      if (audioCacheService.getCachedPath(asset.source, asset.providerId) !=
          null) {
        return;
      }
      if (audioCacheService.isCaching(asset.source, asset.providerId)) return;
      await audioCacheService.cacheStream(asset.source, asset.providerId);
    } catch (e) {
      debugPrint('MyAudioHandler: pre-cache failed for ${next.id}: $e');
    }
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

    await _positionController.close();

    // Dispose the engine. It only silences the shared player; the
    // player itself is owned by the handler and disposed below.
    try {
      await _engine?.dispose();
    } catch (_) {}
  }
}
