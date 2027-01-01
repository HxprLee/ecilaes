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

//! End-to-end test for the fouca bridge.
//!
//! Requires the native library to be built:
//!
//! ```sh
//! cargo build --release --manifest-path rust/fouca/Cargo.toml
//! ```
//!
//! The test skips itself when the library is missing so the suite still
//! passes on a machine without a Rust toolchain.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ecilaes/services/fouca/fouca_engine.dart';
import 'package:flutter_test/flutter_test.dart';

/// Whether the native library is available.
bool get _hasNativeLibrary {
  final candidates = [
    'rust/fouca/target/release/libfouca.so',
    'rust/fouca/target/debug/libfouca.so',
  ];
  return candidates.any((path) => File(path).existsSync());
}

/// The path to a generated test asset, or null when missing.
String? _asset(String name) {
  final path = '/tmp/fouca_test/$name';
  return File(path).existsSync() ? path : null;
}

void main() {
  test('readTags returns the title and artist of a tagged mp3', () async {
    if (!_hasNativeLibrary) {
      markTestSkipped('native library not built');
      return;
    }

    final path = _asset('tagged.mp3');
    if (path == null) {
      markTestSkipped('tagged.mp3 not generated');
      return;
    }

    final info = await FoucaEngine.readTags(path);
    expect(info, isNotNull);
    expect(info!.title, 'Fouca Test Track');
    expect(info.artist, 'Test Artist');
    expect(info.album, 'Test Album');
    expect(info.duration, isNotNull);
    expect(info.duration!.inSeconds, inInclusiveRange(2, 4));
  });

  test('readTags still reports duration for a file without title tags', () async {
    if (!_hasNativeLibrary) {
      markTestSkipped('native library not built');
      return;
    }

    final path = _asset('test.mp3');
    if (path == null) {
      markTestSkipped('test.mp3 not generated');
      return;
    }

    // The plain sine file carries no title tags, but lofty still reports
    // the duration and bitrate.
    final info = await FoucaEngine.readTags(path);
    expect(info, isNotNull);
    expect(info!.title, isNull);
    expect(info.duration, isNotNull);
    expect(info.duration!.inSeconds, inInclusiveRange(2, 4));
    expect(info.bitrateKbps, isNotNull);
  });

  test('readTags returns null for a missing file', () async {
    if (!_hasNativeLibrary) {
      markTestSkipped('native library not built');
      return;
    }

    final info = await FoucaEngine.readTags('/nonexistent/file.mp3');
    expect(info, isNull);
  });

  test('the engine can be created and reports its state', () async {
    if (!_hasNativeLibrary) {
      markTestSkipped('native library not built');
      return;
    }

    final engine = await FoucaEngine.create();
    // The engine needs an audio output device, which CI machines lack.
    // A null result means the native side could not start, which is an
    // acceptable outcome here.
    if (engine == null) {
      expect(foucaNativeAvailable, isFalse);
      return;
    }

    expect(engine.state, FoucaEngineState.idle);
    await engine.dispose();
  });

  test('the engine loads a file and reports its duration', () async {
    if (!_hasNativeLibrary) {
      markTestSkipped('native library not built');
      return;
    }

    final path = _asset('test.mp3');
    if (path == null) {
      markTestSkipped('test.mp3 not generated');
      return;
    }

    final engine = await FoucaEngine.create();
    if (engine == null) {
      markTestSkipped('no audio output device available');
      return;
    }

    await engine.setFile(path);

    // Give the worker thread a moment to open and probe the file.
    await Future<void>.delayed(const Duration(milliseconds: 500));

    final duration = await engine.duration();
    expect(duration, isNotNull);
    expect(duration!.inSeconds, inInclusiveRange(2, 4));

    await engine.dispose();
  });

  test('the event loop keeps running while the engine polls', () async {
    if (!_hasNativeLibrary) {
      markTestSkipped('native library not built');
      return;
    }

    final engine = await FoucaEngine.create();
    if (engine == null) {
      markTestSkipped('no audio output device available');
      return;
    }

    // The bridge exposes a pull-based event queue, so the facade polls it.
    // An earlier version polled without yielding, which kept the microtask
    // queue permanently non-empty: timers stopped firing and the UI froze
    // (it eventually blew the stack with a deep Future chain).
    //
    // A plain Timer therefore has to keep firing while the engine is alive.
    var ticks = 0;
    final timer = Timer.periodic(const Duration(milliseconds: 10), (_) {
      ticks++;
    });

    await Future<void>.delayed(const Duration(milliseconds: 300));

    timer.cancel();
    await engine.dispose();

    expect(
      ticks,
      greaterThan(5),
      reason: 'the event loop was starved by the engine event poll',
    );
  });

  test('the crossfade setting reaches the engine', () async {
    if (!_hasNativeLibrary) {
      markTestSkipped('native library not built');
      return;
    }

    final engine = await FoucaEngine.create();
    if (engine == null) {
      markTestSkipped('no audio output device available');
      return;
    }

    // A zero crossfade is gapless; anything above that fades the two
    // tracks into each other. The engine clamps the value, so an
    // out-of-range duration must not throw.
    await engine.setCrossfade(const Duration(seconds: 6));
    await engine.setCrossfade(Duration.zero);

    await engine.dispose();
  });

  test('the DSP settings reach the engine', () async {
    if (!_hasNativeLibrary) {
      markTestSkipped('native library not built');
      return;
    }

    final engine = await FoucaEngine.create();
    if (engine == null) {
      markTestSkipped('no audio output device available');
      return;
    }

    // The EQ gains are padded to the ten bands the engine expects, so a
    // short list must not throw, and the normalization fields must reach
    // the bridge without error.
    await engine.setDspSettings(
      const DspSettings(
        eqEnabled: true,
        eqGainsDb: [3.0, -2.0],
        eqPreampDb: 1.5,
        reverbEnabled: true,
        reverbMix: 0.4,
        normalizationEnabled: true,
        targetLufs: -18.0,
      ),
    );

    await engine.dispose();
  });

  test('a refused track reports the reason instead of failing silently', () async {
    if (!_hasNativeLibrary) {
      markTestSkipped('native library not built');
      return;
    }

    // A video id that cannot exist. The resolver must report *why* it
    // could not resolve the track, so the user is not left guessing.
    Object? caught;
    try {
      await FoucaEngine.openStream(
        videoId: 'ecilaes-invalid-video-id',
      );
    } catch (e) {
      caught = e;
    }

    expect(caught, isNotNull, reason: 'the resolution failure must be reported');
    expect(
      caught.toString(),
      isNotEmpty,
      reason: 'the failure must carry a reason',
    );
  });

  test('measureFileLufs scans a WAV file and setTrackLoudness accepts it', () async {
    if (!_hasNativeLibrary) {
      markTestSkipped('native library not built');
      return;
    }

    final dir = await Directory.systemTemp.createTemp('fouca_lufs_bridge_');
    final wav = File('${dir.path}/tone.wav');
    try {
      const sampleRate = 48000;
      const secs = 2;
      const frames = sampleRate * secs;
      const dataLen = frames * 4;
      final amp = math.pow(10.0, -14.0 / 20.0).toDouble();
      final bd = ByteData(44 + dataLen);
      void writeAscii(int offset, String s) {
        for (var i = 0; i < s.length; i++) {
          bd.setUint8(offset + i, s.codeUnitAt(i));
        }
      }

      writeAscii(0, 'RIFF');
      bd.setUint32(4, 36 + dataLen, Endian.little);
      writeAscii(8, 'WAVEfmt ');
      bd.setUint32(16, 16, Endian.little);
      bd.setUint16(20, 1, Endian.little);
      bd.setUint16(22, 2, Endian.little);
      bd.setUint32(24, sampleRate, Endian.little);
      bd.setUint32(28, sampleRate * 4, Endian.little);
      bd.setUint16(32, 4, Endian.little);
      bd.setUint16(34, 16, Endian.little);
      writeAscii(36, 'data');
      bd.setUint32(40, dataLen, Endian.little);
      for (var i = 0; i < frames; i++) {
        final v = amp * math.sin(2.0 * math.pi * 1000.0 * i / sampleRate);
        final s = (v * 32767.0).round().clamp(-32768, 32767);
        bd.setInt16(44 + i * 4, s, Endian.little);
        bd.setInt16(44 + i * 4 + 2, s, Endian.little);
      }
      await wav.writeAsBytes(bd.buffer.asUint8List());

      final lufs = await FoucaEngine.measureFileLufs(wav.path);
      expect(lufs, isNotNull);
      expect(lufs!, closeTo(-14.0, 0.25));

      final engine = await FoucaEngine.create();
      if (engine != null) {
        await engine.setFile(wav.path, knownLufs: lufs);
        await engine.setTrackLoudness(wav.path, lufs);
        await engine.dispose();
      }
    } finally {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    }
  });
}
