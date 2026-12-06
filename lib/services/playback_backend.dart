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

//! The playback engine abstraction.
//!
//! Two engines sit behind one interface:
//!
//! - `just_audio` (MPV) — the default, unchanged behaviour.
//! - `fouca` — the Rust engine, experimental.
//!
//! `MyAudioHandler` talks to this interface, so switching engines never
//! touches the queue, media session, or UI layers.

import 'dart:async';

import 'package:just_audio/just_audio.dart';

import 'fouca/fouca_engine.dart';

/// Which playback engine is in use.
enum PlaybackEngine {
  /// The bundled `just_audio` + MPV backend.
  justAudio,

  /// The Rust fouca engine.
  fouca;

  /// The value persisted in `SharedPreferences`.
  String get storageValue => name;

  /// Parses a persisted value, falling back to `justAudio`.
  static PlaybackEngine fromStorage(String? value) {
    return PlaybackEngine.values.firstWhere(
      (e) => e.name == value,
      orElse: () => PlaybackEngine.justAudio,
    );
  }
}

/// The playback states the handler cares about.
enum EnginePlaybackState { idle, loading, ready, playing, paused, completed, error }

/// Maps a `just_audio` player state onto an [EnginePlaybackState].
///
/// `processingState` alone does not say whether the audio is running, so the
/// ready case is split on `playing`. Without this split the media session
/// never reports "playing" and the play/pause button stays stuck on the play
/// glyph.
EnginePlaybackState mapJustAudioState(
  ProcessingState processingState,
  bool playing,
) {
  return switch (processingState) {
    ProcessingState.idle => EnginePlaybackState.idle,
    ProcessingState.loading => EnginePlaybackState.loading,
    ProcessingState.buffering => EnginePlaybackState.loading,
    ProcessingState.completed => EnginePlaybackState.completed,
    _ => playing ? EnginePlaybackState.playing : EnginePlaybackState.paused,
  };
}

/// The DSP settings the engine exposes.
///
/// The shape mirrors the engine's `DspParams`, so the values can be pushed
/// across the FFI boundary without a translation step.
class DspSettings {
  /// The linear volume multiplier (1.0 = unity).
  final double volume;

  /// The track's gain in dB (ReplayGain style).
  final double gainDb;

  /// Whether the EQ is active.
  final bool eqEnabled;

  /// The 10 band gains in dB, ISO octave bands from 31 Hz to 16 kHz.
  final List<double> eqGainsDb;

  /// The preamp gain in dB, applied before the EQ.
  final double eqPreampDb;

  /// Whether the reverb is active.
  final bool reverbEnabled;

  /// The reverb mix (0.0 = dry, 1.0 = fully wet).
  final double reverbMix;

  /// The reverb room size (0.0 - 1.0).
  final double reverbRoomSize;

  /// The reverb damping (0.0 - 1.0).
  final double reverbDamping;

  /// The playback speed multiplier.
  final double speed;

  /// The independent pitch offset in cents.
  final double pitchCents;

  /// Whether the speed change also shifts the pitch.
  final bool syncPitch;

  const DspSettings({
    this.volume = 1.0,
    this.gainDb = 0.0,
    this.eqEnabled = false,
    this.eqGainsDb = const [],
    this.eqPreampDb = 0.0,
    this.reverbEnabled = false,
    this.reverbMix = 0.3,
    this.reverbRoomSize = 0.5,
    this.reverbDamping = 0.5,
    this.speed = 1.0,
    this.pitchCents = 0.0,
    this.syncPitch = true,
  });
}

/// A uniform view over both playback engines.
abstract class PlaybackBackend {
  /// The current playhead position.
  Duration get position;

  /// The loaded item's duration.
  Duration? get duration;

  /// Whether audio is currently playing.
  bool get isPlaying;

  /// The current playback state.
  EnginePlaybackState get state;

  /// Fires whenever the state changes.
  Stream<EnginePlaybackState> get stateStream;

  /// Fires when the playhead moves.
  Stream<Duration> get positionStream;

  /// Fires when the loaded item's duration is known.
  Stream<Duration?> get durationStream;

  /// Fires when the current item reaches its end.
  Stream<void> get completedStream;

  /// Loads a file and prepares it for playback.
  Future<void> setFile(String path);

  /// Starts or resumes playback.
  Future<void> play();

  /// Pauses playback.
  Future<void> pause();

  /// Stops playback.
  Future<void> stop();

  /// Seeks to [position].
  Future<void> seek(Duration position);

  /// Sets the master volume (linear).
  Future<void> setVolume(double volume);

  /// Sets the playback speed multiplier.
  Future<void> setSpeed(double speed);

  /// Sets the independent pitch offset in cents.
  Future<void> setPitch(double pitchCents);

  /// Pushes the playback parameters as a group.
  ///
  /// The independent pitch and the speed have to reach the engine
  /// together: the engine decides whether the speed also shifts the
  /// pitch, so it needs both values at once.
  ///
  /// [speed] is a multiplier, [pitch] is a multiplier as well (1.0 is the
  /// original pitch), and [syncPitch] mirrors the "sync pitch with speed"
  /// setting.
  Future<void> setPlaybackParams({
    required double speed,
    required double pitch,
    required bool syncPitch,
  }) async {
    // Most engines only expose the two knobs separately. The pitch is a
    // multiplier here, while [setPitch] takes cents.
    await setSpeed(speed);
    await setPitch((pitch - 1.0) * 1200.0);
  }

  /// Whether the engine exposes the DSP chain (EQ, reverb, gain).
  ///
  /// The MPV build in use does not, so the normalisation gain has to be
  /// applied as the player volume instead.
  bool get supportsDsp => false;

  /// Whether the engine can play a track straight from a download buffer.
  ///
  /// Only the fouca engine can, so the MPV engine keeps the file-first
  /// path for streaming tracks.
  bool get supportsProgressiveStreaming => false;

  /// Plays a progressive stream by its handle.
  ///
  /// The handle comes from the native resolver; the engine reads from the
  /// download buffer as the bytes arrive.
  Future<void> loadStream(int handle) async {
    throw UnsupportedError('this engine cannot play a progressive stream');
  }

  /// Pre-loads the track that plays after the current one.
  ///
  /// The engine crossfades into it, so it has to be ready before the
  /// current track runs out. The MPV build in use handles the queue
  /// itself, so this is a no-op there.
  Future<void> queueNext(String path) async {}

  /// Sets the crossfade length for the transition into the next track.
  ///
  /// Zero means gapless: the next track starts at the exact frame the
  /// current one ended on.
  ///
  /// The MPV build in use has no crossfade API, so this is a no-op there.
  Future<void> setCrossfade(Duration duration) async {}

  /// Pushes the DSP parameters (EQ, reverb, gain).
  ///
  /// The MPV build in use exposes none of these, so this is a no-op there
  /// apart from the volume, which the engine already handles separately.
  Future<void> setDsp(DspSettings settings) async {}

  /// Releases the engine's resources.
  Future<void> dispose();
}

/// The `just_audio` backend. Wraps the existing MPV-backed player.
class JustAudioBackend implements PlaybackBackend {
  JustAudioBackend(this._player) {
    _subscriptions.add(
      _player.playerStateStream.listen((state) {
        _state = mapJustAudioState(state.processingState, state.playing);
        _stateController.add(_state);
      }),
    );
    _subscriptions.add(
      _player.durationStream.listen((d) => _durationController.add(d)),
    );
    _subscriptions.add(
      _player.positionStream.listen((p) => _positionController.add(p)),
    );
  }

  final AudioPlayer _player;
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  final StreamController<EnginePlaybackState> _stateController =
      StreamController<EnginePlaybackState>.broadcast();
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<Duration?> _durationController =
      StreamController<Duration?>.broadcast();
  final StreamController<void> _completedController =
      StreamController<void>.broadcast();

  EnginePlaybackState _state = EnginePlaybackState.idle;

  @override
  Duration get position => _player.position;

  @override
  Duration? get duration => _player.duration;

  @override
  bool get isPlaying => _player.playing;

  @override
  EnginePlaybackState get state => _state;

  @override
  Stream<EnginePlaybackState> get stateStream => _stateController.stream;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration?> get durationStream => _durationController.stream;

  @override
  Stream<void> get completedStream => _completedController.stream;

  @override
  Future<void> setFile(String path) async {
    await _player.setAudioSource(AudioSource.file(path));
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setVolume(double volume) async => _player.setVolume(volume);

  @override
  Future<void> setSpeed(double speed) async {
    try {
      await _player.setSpeed(speed);
    } catch (_) {
      // Some backends do not support speed changes.
    }
  }

  @override
  Future<void> setPitch(double pitchCents) async {
    try {
      await _player.setPitch(pitchCents / 100.0);
    } catch (_) {
      // Pitch is not supported everywhere.
    }
  }

  @override
  Future<void> setPlaybackParams({
    required double speed,
    required double pitch,
    required bool syncPitch,
  }) async {
    // just_audio has no sync switch: `setSpeed` shifts the pitch as well,
    // so the independent pitch is applied on top of that.
    await setSpeed(speed);
    await setPitch((pitch - 1.0) * 1200.0);
  }

  // The MPV build in use exposes neither a crossfade nor an EQ, so the
  // engine capabilities are no-ops here. The base class documents that.

  @override
  Future<void> setCrossfade(Duration duration) async {}

  @override
  Future<void> setDsp(DspSettings settings) async {}

  @override
  bool get supportsDsp => false;

  @override
  bool get supportsProgressiveStreaming => false;

  @override
  Future<void> loadStream(int handle) async {
    throw UnsupportedError('the MPV engine cannot play a progressive stream');
  }

  @override
  Future<void> queueNext(String path) async {}

  @override
  Future<void> dispose() async {
    // The AudioPlayer outlives this backend: the handler owns it and reuses
    // it when switching back to just_audio. Silence it here, or MPV keeps
    // playing next to the incoming engine.
    try {
      await _player.stop();
    } catch (_) {}
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();
    await _stateController.close();
    await _positionController.close();
    await _durationController.close();
    await _completedController.close();
  }
}

/// The fouca backend. Wraps the Rust engine.
class FoucaBackend implements PlaybackBackend {
  FoucaBackend(this._engine) {
    _subscriptions.add(
      _engine.stateStream.listen((state) {
        _state = switch (state) {
          FoucaEngineState.idle => EnginePlaybackState.idle,
          FoucaEngineState.loading => EnginePlaybackState.loading,
          FoucaEngineState.ready => EnginePlaybackState.ready,
          FoucaEngineState.playing => EnginePlaybackState.playing,
          FoucaEngineState.paused => EnginePlaybackState.paused,
          FoucaEngineState.completed => EnginePlaybackState.completed,
          FoucaEngineState.error => EnginePlaybackState.error,
        };
        _stateController.add(_state);
      }),
    );
    _subscriptions.add(
      _engine.positionStream.listen((p) {
        _position = p;
        _positionController.add(p);
      }),
    );
    _subscriptions.add(
      _engine.durationStream.listen((d) {
        _duration = d;
        _durationController.add(d);
      }),
    );
    _subscriptions.add(_engine.completedStream.listen(_completedController.add));
  }

  final FoucaEngine _engine;
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  final StreamController<EnginePlaybackState> _stateController =
      StreamController<EnginePlaybackState>.broadcast();
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<Duration?> _durationController =
      StreamController<Duration?>.broadcast();
  final StreamController<void> _completedController =
      StreamController<void>.broadcast();

  EnginePlaybackState _state = EnginePlaybackState.idle;

  @override
  Duration get position => _position;

  @override
  Duration? get duration => _duration;

  @override
  bool get isPlaying => _state == EnginePlaybackState.playing;

  @override
  EnginePlaybackState get state => _state;

  @override
  Stream<EnginePlaybackState> get stateStream => _stateController.stream;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration?> get durationStream => _durationController.stream;

  @override
  Stream<void> get completedStream => _completedController.stream;

  Duration _position = Duration.zero;
  Duration? _duration;

  @override
  Future<void> setFile(String path) async {
    await _engine.setFile(path);
  }

  @override
  Future<void> play() => _engine.play();

  @override
  Future<void> pause() => _engine.pause();

  @override
  Future<void> stop() => _engine.stop();

  @override
  Future<void> seek(Duration position) => _engine.seek(position);

  @override
  Future<void> setVolume(double volume) => _engine.setVolume(volume);

  @override
  Future<void> setSpeed(double speed) => _engine.setSpeed(speed);

  @override
  Future<void> setPitch(double pitchCents) => _engine.setPitch(pitchCents);

  @override
  Future<void> setPlaybackParams({
    required double speed,
    required double pitch,
    required bool syncPitch,
  }) async {
    // The pitch is a multiplier on the Dart side and cents in the engine.
    await _engine.setPlaybackParams(
      speed: speed,
      pitchCents: (pitch - 1.0) * 1200.0,
      syncPitch: syncPitch,
    );
  }

  @override
  Future<void> setCrossfade(Duration duration) =>
      _engine.setCrossfade(duration);

  @override
  bool get supportsDsp => true;

  @override
  bool get supportsProgressiveStreaming => true;

  @override
  Future<void> loadStream(int handle) => _engine.loadStream(handle);

  @override
  Future<void> queueNext(String path) => _engine.queueNext(path);

  @override
  Future<void> setDsp(DspSettings settings) => _engine.setDspSettings(settings);

  @override
  Future<void> dispose() async {
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();
    await _stateController.close();
    await _positionController.close();
    await _durationController.close();
    await _completedController.close();
    await _engine.dispose();
  }
}
