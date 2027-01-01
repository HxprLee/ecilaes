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
//! This is the only surface the rest of the app talks to. The handler owns
//! one engine for its whole life, so there is no engine-switching path
//! left to keep working.

import 'dart:async';

import 'package:flutter/foundation.dart';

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
import 'frb_generated/stream.dart' show LoudnessMode;
import 'frb_generated/frb_generated.dart' show FoucaCore;
import 'frb_generated/lib.dart' show F32Array10;
import 'frb_generated/metadata.dart' show TagInfo;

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
  ///
  /// With [syncPitch] on this is an extra offset on top of the speed's
  /// own pitch shift (so a plain speed change sends 0); with sync off
  /// it is the absolute target pitch. Use `playbackPitchCents` from
  /// `playback_pitch.dart` to convert a UI ratio.
  final double pitchCents;

  /// Whether the speed change also shifts the pitch.
  final bool syncPitch;

  /// Whether the high-frequency restoration (DSEE HX) stage runs.
  final bool dseeEnabled;

  /// Whether per-track loudness normalization is on.
  ///
  /// The engine measures (or looks up) each track's integrated loudness
  /// and brings it to [targetLufs]. Off, it only applies the provider's
  /// own level correction.
  final bool normalizationEnabled;

  /// The loudness normalization aims for, in LUFS.
  final double targetLufs;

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
    this.dseeEnabled = false,
    this.normalizationEnabled = false,
    this.targetLufs = -14.0,
  });
}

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
  final int? sampleRate;
  final int? channels;
  final double? replayGainTrackDb;
  final double? replayGainAlbumDb;
  final bool hasCover;

  const FoucaTrackInfo({
    this.title,
    this.artist,
    this.album,
    this.duration,
    this.bitrateKbps,
    this.sampleRate,
    this.channels,
    this.replayGainTrackDb,
    this.replayGainAlbumDb,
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
      sampleRate: info.sampleRate,
      channels: info.channels,
      replayGainTrackDb: info.replayGainTrackDb,
      replayGainAlbumDb: info.replayGainAlbumDb,
      hasCover: info.hasCover,
    );
  }
}

/// How the engine is playing right now.
///
/// The decoded side comes from the loaded track, the output side from the
/// device, and the DSP side from what the engine is actually applying.
/// Everything is a plain final field, so it can be rendered directly.
class FoucaEngineStats {
  /// The container the decoder read ("MP4", "FLAC", ...).
  final String? container;

  /// The codec the decoder used ("AAC", "MP3", ...).
  final String? codec;

  /// The rate the decoder produces, before resampling.
  final int sourceSampleRate;

  /// The channel count the decoder produces.
  final int sourceChannels;

  /// The encoded bitrate, when it is known.
  final int? bitrateKbps;

  /// The track's size in bytes, when it is known.
  ///
  /// A lossless stream states no bitrate, so the average is derived from
  /// this and the duration instead.
  final int? fileSizeBytes;

  /// Whether the codec is lossless.
  ///
  /// A lossless source bypasses the DSEE HX restoration stage, so the DSP
  /// settings below always report it as off for one.
  final bool lossless;

  /// The rate the device was opened at.
  final int outputSampleRate;

  /// The channel count the device was opened with.
  final int outputChannels;

  /// The name of the output device.
  final String? deviceName;

  /// The sample format the device was opened with ("F32", "I16", "U16").
  final String? sampleFormat;

  /// How much audio the engine queues ahead of the device, in ms.
  final int ringMs;

  /// The gain correction applied to this track, in dB.
  final double trackGainDb;

  /// The DSP parameters currently in effect.
  final DspSettings dsp;

  const FoucaEngineStats({
    this.container,
    this.codec,
    this.sourceSampleRate = 0,
    this.sourceChannels = 0,
    this.bitrateKbps,
    this.fileSizeBytes,
    this.lossless = false,
    this.outputSampleRate = 0,
    this.outputChannels = 0,
    this.deviceName,
    this.sampleFormat,
    this.ringMs = 0,
    this.trackGainDb = 0.0,
    this.dsp = const DspSettings(),
  });

  /// Whether a track is loaded, as opposed to the engine just being open.
  bool get hasTrack => sourceSampleRate > 0;

  /// The bitrate to show for this track, and whether it is an average.
  ///
  /// A stream that states its bitrate keeps it. A lossless stream states
  /// none (FLAC is VBR and says nothing of its bitrate), so the average is
  /// its size over its length, the same number every player derives. The
  /// flag rides along so the UI can mark the second kind as approximate
  /// instead of presenting an estimate as exact.
  ({int kbps, bool average})? bitrateFor(Duration? duration) {
    if (bitrateKbps != null) return (kbps: bitrateKbps!, average: false);
    final size = fileSizeBytes;
    final ms = duration?.inMilliseconds ?? 0;
    if (size == null || size <= 0 || ms <= 0) return null;
    return (kbps: (size * 8 / ms).round(), average: true);
  }

  /// Maps a generated `EngineStats` onto the facade type.
  factory FoucaEngineStats.fromGenerated(api.EngineStats stats) {
    return FoucaEngineStats(
      container: stats.container,
      codec: stats.codec,
      sourceSampleRate: stats.sourceSampleRate,
      sourceChannels: stats.sourceChannels,
      bitrateKbps: stats.bitrateKbps,
      fileSizeBytes: stats.fileSizeBytes?.toInt(),
      lossless: stats.lossless,
      outputSampleRate: stats.outputSampleRate,
      outputChannels: stats.outputChannels,
      deviceName: stats.deviceName,
      sampleFormat: stats.sampleFormat,
      ringMs: stats.ringMs,
      trackGainDb: stats.trackGainDb,
      dsp: DspSettings(
        volume: stats.dsp.volume,
        gainDb: stats.dsp.gainDb,
        eqEnabled: stats.dsp.eqEnabled,
        eqGainsDb: stats.dsp.eqGainsDb.toList(),
        eqPreampDb: stats.dsp.eqPreampDb,
        reverbEnabled: stats.dsp.reverbEnabled,
        reverbMix: stats.dsp.reverbMix,
        reverbRoomSize: stats.dsp.reverbRoomSize,
        reverbDamping: stats.dsp.reverbDamping,
        speed: stats.dsp.speed,
        pitchCents: stats.dsp.pitchCents,
        syncPitch: stats.dsp.syncPitch,
        dseeEnabled: stats.dsp.dseeEnabled,
        normalizationEnabled: stats.dsp.normalizationEnabled,
        targetLufs: stats.dsp.targetLufs,
      ),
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
  final StreamController<String> _errorController =
      StreamController<String>.broadcast();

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

  /// Fires when the engine reports an error.
  ///
  /// The reason is the native one, so a refused track says what YouTube
  /// said instead of "playback failed".
  Stream<String> get errorStream => _errorController.stream;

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
  /// Throws with the native reason when the resolution failed, so the
  /// caller can tell the user *why* the track will not play.
  static Future<int> openStream({
    required String videoId,
    String cachePath = '',
  }) async {
    if (!await _ensureBridgeInitialized()) {
      throw StateError(
        'the fouca native library is missing — run scripts/build_fouca.sh',
      );
    }

    final handle = await api.openProgressiveStream(
      videoId: videoId,
      cachePath: cachePath,
    );
    return handle.toInt();
  }

  /// Downloads a track straight to a file.
  ///
  /// The native side writes to a `.part` file and renames it when the
  /// download finishes, so the file's presence means it is complete.
  ///
  /// Throws with the native reason when the resolution or the download
  /// failed.
  static Future<void> downloadToFile({
    required String videoId,
    required String outputPath,
  }) async {
    if (!await _ensureBridgeInitialized()) {
      throw StateError(
        'the fouca native library is missing — run scripts/build_fouca.sh',
      );
    }

    await api.downloadToFile(
      videoId: videoId,
      outputPath: outputPath,
    );
  }

  /// Opens a progressive stream from a list of media fragments.
  ///
  /// This is the DASH path: a manifest named many small URLs instead of one,
  /// so there is no single total and no InnerTube resolution. The handle is
  /// what [loadStream] plays.
  ///
  /// [loudness] is the level correction and how to read it (a boost already
  /// applied, or a plain gain). [proxyPrefix] is the instance origin a
  /// refused segment is retried through.
  static Future<int> openStreamUrls({
    required List<String> urls,
    required List<(String, String)> headers,
    String cachePath = '',
    (double, LoudnessMode)? loudness,
    String? proxyPrefix,
  }) async {
    if (!await _ensureBridgeInitialized()) {
      throw StateError(
        'the fouca native library is missing — run scripts/build_fouca.sh',
      );
    }

    final handle = await api.openProgressiveUrls(
      urls: urls,
      headers: headers,
      cachePath: cachePath,
      loudness: loudness,
      proxyPrefix: proxyPrefix,
    );
    return handle.toInt();
  }

  /// Downloads a list of media fragments straight to a file.
  ///
  /// Same contract as [downloadToFile]: a `.part` file is renamed on
  /// success, so the file's presence means it is complete. Throws with the
  /// native reason when a segment failed.
  static Future<void> downloadToFileUrls({
    required List<String> urls,
    required List<(String, String)> headers,
    required String outputPath,
    (double, LoudnessMode)? loudness,
    String? proxyPrefix,
  }) async {
    if (!await _ensureBridgeInitialized()) {
      throw StateError(
        'the fouca native library is missing — run scripts/build_fouca.sh',
      );
    }

    await api.downloadUrlsToFile(
      urls: urls,
      headers: headers,
      outputPath: outputPath,
      loudness: loudness,
      proxyPrefix: proxyPrefix,
    );
  }

  /// Cancels a progressive stream and removes its Rust handle.
  /// Safe no-op when bridge not initialized (headless tests).
  static Future<void> cancelStream(int handle) async {
    if (!_bridgeInitialized) return;
    await api.cancelStream(handle: BigInt.from(handle));
  }

  /// Cancels all in-flight background file downloads.
  /// Safe no-op when bridge not initialized.
  static Future<void> cancelAllDownloads() async {
    if (!_bridgeInitialized) return;
    await api.cancelAllDownloads();
  }

  /// Loads a file and starts decoding it.
  ///
  /// [knownLufs] is a cached full-track integrated LUFS; when present the
  /// normalizer applies the exact gain from sample 0 without metering.
  Future<void> setFile(String path, {double? knownLufs}) async {
    if (_disposed) return;
    await _bridge.loadFile(path: path, knownLufs: knownLufs);
  }

  /// Upgrades the loudness of a loaded or queued file after a background
  /// full-track scan. The normalizer slews to the new gain smoothly.
  Future<void> setTrackLoudness(String path, double lufs) async {
    if (_disposed) return;
    await _bridge.setTrackLoudness(path: path, lufs: lufs);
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
    bool dseeEnabled = false,
    bool normalizationEnabled = false,
    double targetLufs = -14.0,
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
        dseeEnabled: dseeEnabled,
        normalizationEnabled: normalizationEnabled,
        targetLufs: targetLufs,
      ),
    );
  }

  /// Pushes the DSP parameters from the plain settings object.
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
    dseeEnabled: settings.dseeEnabled,
    normalizationEnabled: settings.normalizationEnabled,
    targetLufs: settings.targetLufs,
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
  Future<void> queueNext(String path, {double? knownLufs}) async {
    if (_disposed) return;
    await _bridge.queueNext(path: path, knownLufs: knownLufs);
  }

  /// Measures a file's full-track integrated LUFS without running the DSP.
  ///
  /// Returns null when the native library is unavailable or the file is
  /// silent/unreadable.
  static Future<double?> measureFileLufs(String path) async {
    if (!await _ensureBridgeInitialized()) return null;
    try {
      return await api.measureFileLufs(path: path);
    } catch (e) {
      debugPrint('Fouca: measureFileLufs failed for $path: $e');
      return null;
    }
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

  /// How the engine is playing right now.
  ///
  /// A snapshot, not a stream: the values only change when a track loads,
  /// the output is rebuilt, or the DSP is pushed, so a caller reads it when
  /// it needs to show them.
  Future<FoucaEngineStats> stats() async {
    if (_disposed) return const FoucaEngineStats();
    return FoucaEngineStats.fromGenerated(await _bridge.stats());
  }

  /// The container type of [path] ("MP4", "FLAC", ...).
  ///
  /// Null when the file cannot be probed.
  static Future<String?> detectFileType(String path) async {
    if (!await _ensureBridgeInitialized()) return null;

    try {
      return await api.detectFileType(path: path);
    } catch (e) {
      debugPrint('Fouca: detectFileType failed for $path: $e');
      return null;
    }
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
          _errorController.add(field0);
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
    await _errorController.close();

    try {
      await _bridge.dispose();
    } catch (_) {}
  }
}
