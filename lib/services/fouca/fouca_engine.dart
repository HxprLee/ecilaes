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

//! The Dart facade over the fouca Rust engine.
//!
//! This is the only surface the rest of the app talks to. It mirrors the
//! small subset of `just_audio`'s `AudioPlayer` API that `MyAudioHandler`
//! uses, so switching engines is a one-line change at the call site.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../playback_backend.dart';
import 'frb_generated/api.dart' as api;
import 'frb_generated/api.dart'
    show
        EngineStatus,
        FoucaBridge,
        FoucaEvent,
        FoucaEvent_Duration,
        FoucaEvent_Ended,
        FoucaEvent_Error,
        FoucaEvent_Metadata,
        FoucaEvent_Position,
        FoucaEvent_StatusChanged;
import 'frb_generated/frb_generated.dart' show FoucaCore;
import 'frb_generated/lib.dart' show F32Array10;
import 'frb_generated/metadata.dart' show TagInfo;

/// The lifecycle state of the fouca engine.
enum FoucaEngineState {
  idle,
  loading,
  ready,
  playing,
  paused,
  completed,
  error;

  /// Maps the generated enum onto the facade enum.
  static FoucaEngineState fromGenerated(EngineStatus status) {
    switch (status) {
      case EngineStatus.idle:
        return FoucaEngineState.idle;
      case EngineStatus.loading:
        return FoucaEngineState.loading;
      case EngineStatus.ready:
        return FoucaEngineState.ready;
      case EngineStatus.playing:
        return FoucaEngineState.playing;
      case EngineStatus.paused:
        return FoucaEngineState.paused;
      case EngineStatus.completed:
        return FoucaEngineState.completed;
      case EngineStatus.error:
        return FoucaEngineState.error;
    }
  }
}

/// The metadata fouca resolved for the loaded track.
class FoucaTrackInfo {
  final String? title;
  final String? artist;
  final String? album;
  final Duration? duration;
  final int? bitrateKbps;
  final bool hasCover;

  const FoucaTrackInfo({
    this.title,
    this.artist,
    this.album,
    this.duration,
    this.bitrateKbps,
    this.hasCover = false,
  });

  /// Maps a generated `TagInfo` onto the facade type.
  factory FoucaTrackInfo.fromGenerated(TagInfo info) {
    return FoucaTrackInfo(
      title: info.title,
      artist: info.artist,
      album: info.album,
      duration: info.durationMs == null
          ? null
          : Duration(milliseconds: info.durationMs!.toInt()),
      bitrateKbps: info.bitrateKbps?.toInt(),
      hasCover: info.hasCover,
    );
  }
}

/// Tracks whether the native library loaded successfully.
///
/// Once a load fails, the app stops retrying and falls back to the Dart
/// metadata reader.
bool foucaNativeAvailable = true;

/// Whether [FoucaCore.init] has already run.
///
/// FRB throws when its entrypoint is initialized twice, so the guard makes
/// the facade safe to call from several places.
bool _bridgeInitialized = false;

/// Initializes the FRB bridge exactly once.
///
/// Returns false when the native library could not be loaded.
Future<bool> _ensureBridgeInitialized() async {
  if (_bridgeInitialized) return true;
  if (!foucaNativeAvailable) return false;

  try {
    await FoucaCore.init();
    _bridgeInitialized = true;
    return true;
  } catch (e) {
    // FRB throws "Should not initialize flutter_rust_bridge twice" when the
    // entrypoint is already live. Treat that as success.
    if (e.toString().contains('twice')) {
      _bridgeInitialized = true;
      return true;
    }
    debugPrint('Fouca: bridge init failed: $e');
    foucaNativeAvailable = false;
    return false;
  }
}

/// Creates the engine. Returns null when the native library is missing.
class FoucaEngine {
  FoucaEngine._(this._bridge) {
    _bridge.drainEvents().then(_handleEvents);
  }

  /// How often the native event queue is polled.
  ///
  /// The bridge exposes a pull-based `drainEvents`, so the facade polls it.
  /// The delay is what keeps the poll from starving the Dart event loop:
  /// without it the recursive drain never yields, timers stop firing and
  /// the UI wedges.
  static const Duration _pollInterval = Duration(milliseconds: 20);

  final FoucaBridge _bridge;

  final StreamController<FoucaEngineState> _stateController =
      StreamController<FoucaEngineState>.broadcast();
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<Duration?> _durationController =
      StreamController<Duration?>.broadcast();
  final StreamController<FoucaTrackInfo?> _metadataController =
      StreamController<FoucaTrackInfo?>.broadcast();
  final StreamController<void> _completedController =
      StreamController<void>.broadcast();

  bool _disposed = false;

  /// The engine state stream.
  Stream<FoucaEngineState> get stateStream => _stateController.stream;

  /// The playhead position stream.
  Stream<Duration> get positionStream => _positionController.stream;

  /// The loaded item's duration stream.
  Stream<Duration?> get durationStream => _durationController.stream;

  /// The loaded item's metadata stream.
  Stream<FoucaTrackInfo?> get metadataStream => _metadataController.stream;

  /// Fires when the current item reaches its end.
  Stream<void> get completedStream => _completedController.stream;

  /// The current state.
  FoucaEngineState _state = FoucaEngineState.idle;
  FoucaEngineState get state => _state;

  /// Creates the engine. Returns null when the native library is missing.
  static Future<FoucaEngine?> create() async {
    if (!await _ensureBridgeInitialized()) return null;

    try {
      final bridge = await FoucaBridge.newInstance();
      return FoucaEngine._(bridge);
    } catch (e) {
      debugPrint('Fouca: engine unavailable: $e');
      foucaNativeAvailable = false;
      return null;
    }
  }

  /// Opens a progressive stream and returns its handle.
  ///
  /// The native resolver asks YouTube where the audio lives and downloads
  /// it a megabyte at a time. The handle is what [loadStream] plays.
  ///
  /// `cachePath` is where the finished file is written, so the disk cache
  /// keeps working. Pass an empty string to skip the cache.
  ///
  /// Returns null when the native library is missing or the resolution
  /// failed.
  static Future<int?> openStream({
    required String videoId,
    required bool preferHighQuality,
    String cachePath = '',
  }) async {
    if (!await _ensureBridgeInitialized()) return null;

    try {
      final handle = await api.openProgressiveStream(
        videoId: videoId,
        preferHighQuality: preferHighQuality,
        cachePath: cachePath,
      );
      return handle.toInt();
    } catch (e) {
      debugPrint('Fouca: openStream failed for $videoId: $e');
      return null;
    }
  }

  /// Loads a file and starts decoding it.
  Future<void> setFile(String path) async {
    if (_disposed) return;
    await _bridge.loadFile(path: path);
  }

  /// Starts or resumes playback.
  Future<void> play() async {
    if (_disposed) return;
    await _bridge.play();
  }

  /// Pauses playback.
  Future<void> pause() async {
    if (_disposed) return;
    await _bridge.pause();
  }

  /// Stops playback and unloads the item.
  Future<void> stop() async {
    if (_disposed) return;
    await _bridge.stop();
  }

  /// Seeks to [position].
  Future<void> seek(Duration position) async {
    if (_disposed) return;
    await _bridge.seek(positionMs: BigInt.from(position.inMilliseconds));
  }

  /// Sets the master volume (linear).
  Future<void> setVolume(double volume) async {
    if (_disposed) return;
    await _bridge.setVolume(volume: volume);
  }

  /// Sets the playback speed multiplier.
  Future<void> setSpeed(double speed) async {
    if (_disposed) return;
    await _bridge.setSpeed(speed: speed);
  }

  /// Sets the independent pitch offset in cents.
  Future<void> setPitch(double pitchCents) async {
    if (_disposed) return;
    await _bridge.setPitch(pitchCents: pitchCents);
  }

  /// Pushes the speed, the pitch offset and the sync flag together.
  ///
  /// The three values have to arrive as one set: the engine decides how
  /// the speed and the pitch interact, so it needs both at once.
  Future<void> setPlaybackParams({
    required double speed,
    required double pitchCents,
    required bool syncPitch,
  }) async {
    if (_disposed) return;

    await _bridge.setPlaybackParams(
      speed: speed,
      pitchCents: pitchCents,
      syncPitch: syncPitch,
    );
  }

  /// Pushes the DSP parameters.
  Future<void> setDsp({
    required double volume,
    double gainDb = 0.0,
    bool eqEnabled = false,
    List<double> eqGainsDb = const [],
    double eqPreampDb = 0.0,
    bool reverbEnabled = false,
    double reverbMix = 0.3,
    double reverbRoomSize = 0.5,
    double reverbDamping = 0.5,
    double speed = 1.0,
    double pitchCents = 0.0,
    bool syncPitch = true,
  }) async {
    if (_disposed) return;

    final gains = Float32List(10);
    for (var i = 0; i < 10; i++) {
      gains[i] = i < eqGainsDb.length ? eqGainsDb[i] : 0.0;
    }

    await _bridge.setDsp(
      settings: api.DspSettings(
        volume: volume,
        gainDb: gainDb,
        eqEnabled: eqEnabled,
        eqGainsDb: F32Array10(gains),
        eqPreampDb: eqPreampDb,
        reverbEnabled: reverbEnabled,
        reverbMix: reverbMix,
        reverbRoomSize: reverbRoomSize,
        reverbDamping: reverbDamping,
        speed: speed,
        pitchCents: pitchCents,
        syncPitch: syncPitch,
      ),
    );
  }

  /// Pushes the DSP parameters from the backend's plain settings object.
  Future<void> setDspSettings(DspSettings settings) => setDsp(
    volume: settings.volume,
    gainDb: settings.gainDb,
    eqEnabled: settings.eqEnabled,
    eqGainsDb: settings.eqGainsDb,
    eqPreampDb: settings.eqPreampDb,
    reverbEnabled: settings.reverbEnabled,
    reverbMix: settings.reverbMix,
    reverbRoomSize: settings.reverbRoomSize,
    reverbDamping: settings.reverbDamping,
    speed: settings.speed,
    pitchCents: settings.pitchCents,
    syncPitch: settings.syncPitch,
  );

  /// Sets the crossfade length for the transition into the next track.
  ///
  /// Zero means gapless: the next track starts at the exact frame the
  /// current one ended on.
  Future<void> setCrossfade(Duration duration) async {
    if (_disposed) return;
    await _bridge.setCrossfade(seconds: duration.inMilliseconds / 1000.0);
  }

  /// Plays a progressive stream by its handle.
  ///
  /// The handle comes from [openStream]; the decoder reads from the buffer
  /// as the bytes arrive.
  Future<void> loadStream(int handle) async {
    if (_disposed) return;
    await _bridge.loadStream(handle: BigInt.from(handle));
  }

  /// Pre-loads the track that plays after the current one.
  ///
  /// The engine crossfades into it, so it has to be ready before the
  /// current track runs out.
  Future<void> queueNext(String path) async {
    if (_disposed) return;
    await _bridge.queueNext(path: path);
  }


  /// The current playhead position.
  Future<Duration> position() async {
    if (_disposed) return Duration.zero;
    final ms = await _bridge.positionMs();
    return Duration(milliseconds: ms.toInt());
  }

  /// The loaded item's duration.
  Future<Duration?> duration() async {
    if (_disposed) return null;
    final ms = await _bridge.durationMs();
    if (ms == BigInt.zero) return null;
    return Duration(milliseconds: ms.toInt());
  }

  /// Reads tags for a file without loading it.
  static Future<FoucaTrackInfo?> readTags(String path) async {
    if (!await _ensureBridgeInitialized()) return null;

    try {
      final info = await api.readTags(path: path);
      if (info == null) return null;
      return FoucaTrackInfo.fromGenerated(info);
    } catch (e) {
      debugPrint('Fouca: readTags failed for $path: $e');
      return null;
    }
  }

  /// Reads the embedded cover art for a file.
  static Future<Uint8List?> readCover(String path) async {
    if (!await _ensureBridgeInitialized()) return null;

    try {
      return await api.readCover(path: path);
    } catch (e) {
      debugPrint('Fouca: readCover failed for $path: $e');
      return null;
    }
  }

  /// Handles a batch of events from the native side.
  Future<void> _handleEvents(List<FoucaEvent> events) async {
    if (_disposed) return;

    for (final event in events) {
      switch (event) {
        case FoucaEvent_StatusChanged(:final field0):
          _state = FoucaEngineState.fromGenerated(field0);
          _stateController.add(_state);
        case FoucaEvent_Position(:final field0):
          _positionController.add(Duration(milliseconds: field0.toInt()));
        case FoucaEvent_Duration(:final field0):
          _durationController.add(Duration(milliseconds: field0.toInt()));
        case FoucaEvent_Ended():
          _completedController.add(null);
        case FoucaEvent_Error(:final field0):
          debugPrint('Fouca: $field0');
          _stateController.add(FoucaEngineState.error);
        case FoucaEvent_Metadata(:final field0):
          _metadataController.add(FoucaTrackInfo.fromGenerated(field0));
      }
    }

    // Keep draining until the engine is disposed.
    if (!_disposed) {
      // `drainEvents` is a poll, not a push, so the loop must yield to the
      // event loop between rounds. Without the delay the microtask queue
      // never drains, which starves timers and wedges the UI.
      await Future<void>.delayed(_pollInterval);
      if (_disposed) return;

      try {
        await _bridge.drainEvents().then(_handleEvents);
      } catch (_) {
        // The bridge went away; nothing to drain.
      }
    }
  }

  /// Releases the native engine.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;

    await _stateController.close();
    await _positionController.close();
    await _durationController.close();
    await _metadataController.close();
    await _completedController.close();

    try {
      await _bridge.dispose();
    } catch (_) {}
  }
}
