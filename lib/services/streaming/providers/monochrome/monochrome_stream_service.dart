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
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../../../models/song.dart';
import '../../../../signals/settings_signal.dart';
import '../../../../services/monochrome_session_resolver.dart';
import '../../../../services/monochrome_stream_service_session.dart';
import '../../../fouca/fouca_engine.dart';
import '../../../fouca/frb_generated/stream.dart' show LoudnessMode;
import '../../streaming_stream_service.dart';
import 'hifi_client.dart';
import 'tidal_manifest.dart';

/// What a 42-byte probe needs to see to be a FLAC stream.
final _flacMagic = [0x66, 0x4c, 0x61, 0x43]; // fLaC

/// A resolved direct URL and the playback metadata tied to that answer.
///
/// Conductor's signed URLs are short-lived, so this is process-local only:
/// the durable cache is the audio file under `songs/monochrome/`.
class CachedPlay {
  static const defaultTtl = Duration(minutes: 5);

  final TidalPlayResponse play;
  final TidalDirect manifest;
  final TidalQuality? quality;
  final (double, LoudnessMode)? loudness;
  final DateTime cachedAt;

  CachedPlay({
    required this.play,
    required this.manifest,
    required this.quality,
    required this.loudness,
    DateTime? cachedAt,
  }) : cachedAt = cachedAt ?? DateTime.now();

  bool isValidAt(DateTime now) {
    final exp = play.expiresAt;
    if (exp != null) {
      return now.add(const Duration(seconds: 30)).isBefore(exp);
    }
    return now.isBefore(cachedAt.add(defaultTtl));
  }
}

/// Monochrome's in-memory play-response cache.
///
/// Skipping repeat `/v2/play` + FLAC probe calls makes a queued track that
/// was already warmed start from the disk cache without session work.
class MonochromePlayCache {
  final Map<String, CachedPlay> _entries = {};

  /// Injected clock lets tests exercise expiry without waiting.
  final DateTime Function() now;

  /// Injectable for tests. Each entry is snapshot metadata, not a promise
  /// that the URL will still work next week.
  MonochromePlayCache({DateTime Function()? now}) : now = now ?? DateTime.now;

  CachedPlay? peek(String id) {
    final entry = _entries[id];
    if (entry == null) return null;
    if (!entry.isValidAt(now())) {
      _entries.remove(id);
      return null;
    }
    return entry;
  }

  void put(String id, CachedPlay entry) => _entries[id] = entry;

  void invalidate(String id) => _entries.remove(id);

  void clear() => _entries.clear();
}

/// [StreamingStreamService] for Monochrome, the Tidal-backed audio backend.
///
/// Conductor's v2 play answer is a signed, direct FLAC URL. The native engine
/// opens that URL progressively, pushing bytes to the decoder as they arrive.
class MonochromeStreamService implements StreamingStreamService {
  @override
  SongSource get source => SongSource.monochrome;

  @override
  String? lastStreamMimeType;

  @override
  int? lastStreamBitrateKbps;

  /// Process-local play answers, so pre-cached/repeated tracks skip the
  /// session + FLAC probe round trip. Disk caching is handled separately.
  final MonochromePlayCache playCache;

  Future<HifiClient> Function()? clientFactory;

  /// Test seam: replaces FoucaEngine.downloadToFileUrls.
  @visibleForTesting
  Future<void> Function({required List<String> urls, required List<(String, String)> headers, required String outputPath, (double, LoudnessMode)? loudness, String? proxyPrefix})? downloadToFileUrlsOverride;

  MonochromeStreamService({MonochromePlayCache? playCache, this.clientFactory})
      : playCache = playCache ?? MonochromePlayCache();

  Future<HifiClient> _client() async => clientFactory?.call() ??
      HifiClient(
        instances: settingsSignal.hifiInstances.value.toList(),
        store: await monochromeHifiStateStore(),
        sessionResolver: monochromeSessionResolver,
      );

  @override
  Future<ProgressiveStream?> openStream(
    String id, {
    String cachePath = '',
  }) async {
    final cached = playCache.peek(id);
    var manifest = await _resolve(id);
    try {
      return await _openResolved(id, manifest, cachePath: cachePath);
    } catch (_) {
      if (cached == null) rethrow;
      playCache.invalidate(id);
      manifest = await _resolve(id, forceFresh: true);
      return _openResolved(id, manifest, cachePath: cachePath);
    }
  }

  Future<ProgressiveStream?> _openResolved(
    String id,
    CachedPlay resolved, {
    required String cachePath,
  }) async {
    final manifest = resolved.manifest;
    final handle = await FoucaEngine.openStreamUrls(
      urls: [manifest.url.toString()],
      headers: _headers(manifest),
      cachePath: cachePath,
      loudness: resolved.loudness,
      proxyPrefix: manifest.proxyPrefix,
    );
    lastResolvedQuality = resolved.quality;
    lastResolvedLoudness = resolved.loudness;
    lastResolvedBitrateKbps = null;
    lastStreamMimeType = 'audio/flac';
    return ProgressiveStream(id: id, handle: handle);
  }

  TidalQuality? qualityFor(String id) => playCache.peek(id)?.quality;

  @override
  Future<File?> downloadAudioToFile(String id, String outputPath) async {
    final cached = playCache.peek(id);
    var manifest = await _resolve(id);
    try {
      return await _downloadResolved(id, manifest, outputPath: outputPath);
    } catch (_) {
      if (cached == null) rethrow;
      playCache.invalidate(id);
      manifest = await _resolve(id, forceFresh: true);
      return _downloadResolved(id, manifest, outputPath: outputPath);
    }
  }

  Future<File?> _downloadResolved(
    String id,
    CachedPlay resolved, {
    required String outputPath,
  }) async {
    final manifest = resolved.manifest;
    final downloader = downloadToFileUrlsOverride ?? FoucaEngine.downloadToFileUrls;
    await downloader(
      urls: [manifest.url.toString()],
      headers: _headers(manifest),
      outputPath: outputPath,
      loudness: resolved.loudness,
      proxyPrefix: manifest.proxyPrefix,
    );
    lastStreamMimeType = 'audio/flac';
    final file = File(outputPath);
    return file.existsSync() ? file : null;
  }

  /// The FRB surface takes records, not map entries.
  List<(String, String)> _headers(TidalManifest manifest) =>
      manifest.headers.entries.map((e) => (e.key, e.value)).toList();

  /// Resolves an opaque Conductor id, probes the audio link, retries with the
  /// same server's `failed={rid}` when the link is stale, and reports outcomes.
  ///
  /// A live cached answer skips the network work and restores the metadata
  /// the handler reads after [openStream] / [downloadAudioToFile].
  Future<CachedPlay> _resolve(String tidalId, {bool forceFresh = false}) async {
    if (!forceFresh) {
      final cached = playCache.peek(tidalId);
      if (cached != null) {
        return cached;
      }
    }
    final client = await _client();
    TidalPlayResponse? play;
    Uint8List? bytes;
    bool ok = false;
    bool lossless = false;
    final started = DateTime.now();
    final tried = <String>{};
    int? lastProbeStatus;
    try {
      for (var attempt = 0; attempt < 3; attempt++) {
        play = await client.play(
          tidalId,
          failedRid: tried.isEmpty ? null : tried.last,
        );
        if (play.rid != null) tried.add(play.rid!);
        final probe = await client.probeAudio(play);
        lastProbeStatus = probe.statusCode;
        bytes = probe.bodyBytes;
        final isFlac = bytes.length >= 4 &&
            _flacMagic.asMap().entries.every((e) => bytes![e.key] == e.value);
        lossless = isFlac ||
            play.lossless == true ||
            play.quality?.toUpperCase().contains('LOSSLESS') == true;
        final statusOk = probe.statusCode == 206 || probe.statusCode == 200;
        if (statusOk && isFlac) {
          ok = true;
          break;
        }
        if (statusOk && !isFlac) {
          throw HifiException(
            'Monochrome stream failed: the audio link was not FLAC',
            statusCode: lastProbeStatus,
          );
        }
        // Non-200/206 (e.g. 404, 403, 410, 5xx): retry /v2/play with failed={rid}.
      }
      if (!ok) {
        final suffix =
            lastProbeStatus == null ? '' : ' (HTTP $lastProbeStatus)';
        throw HifiException(
          'Monochrome stream failed: the audio link was not playable$suffix',
          statusCode: lastProbeStatus,
        );
      }
      var quality = TidalQuality.fromResponse(
        play!.quality,
        lossless: play.lossless ?? lossless,
      );
      final streamInfo = _flacStreamInfo(bytes);
      if (streamInfo != null && (streamInfo.bits > 16 || streamInfo.sampleRate > 48000)) {
        quality = TidalQuality.hiResLossless;
      }
      final loudness = play.replayGainDb == null
          ? null
          : (play.replayGainDb!, LoudnessMode.applyReplayGain);
      final manifest = TidalDirect(
        Uri.parse(play.absoluteUrl ?? play.url),
        headers: {
          'User-Agent': 'Ecilaes/0.6.0',
        },
      );
      final entry = CachedPlay(
        play: play,
        manifest: manifest,
        quality: quality,
        loudness: loudness,
        cachedAt: playCache.now(),
      );
      playCache.put(tidalId, entry);
      return entry;
    } finally {
      if (play != null) {
        unawaited(client.report(
          play,
          ok: ok,
          elapsedMs: DateTime.now().difference(started).inMilliseconds,
          lossless: lossless,
        ));
      }
    }
  }

  /// The loudness of the last resolved track (for the handler's info).
  (double, LoudnessMode)? lastResolvedLoudness;

  /// The quality rung the last resolve landed on (for the badge).
  TidalQuality? lastResolvedQuality;

  int? lastResolvedBitrateKbps;

  /// Reads the quality rung for a cached Monochrome FLAC file without
  /// touching the network.
  Future<TidalQuality?> qualityForCachedFile(
    String providerId,
    String filePath,
  ) async {
    final cached = playCache.peek(providerId);
    if (cached?.quality != null) return cached!.quality;
    try {
      final raf = await File(filePath).open();
      try {
        final bytes = await raf.read(64);
        if (bytes.length < 4 ||
            !_flacMagic.asMap().entries.every((e) => bytes[e.key] == e.value)) {
          return null;
        }
        final info = _flacStreamInfo(bytes);
        if (info != null && (info.bits > 16 || info.sampleRate > 48000)) {
          return TidalQuality.hiResLossless;
        }
        return TidalQuality.lossless;
      } finally {
        await raf.close();
      }
    } catch (_) {
      return null;
    }
  }

  /// Reads a FLAC STREAMINFO block's bit depth and sample rate.
  ///
  /// The body, after "fLaC" and the 4-byte block header, is: min/max
  /// blocksize (4), min/max framesize (6), then 20 bits of sample rate, 3
  /// bits of channels-1, 5 bits of bits-per-sample-1 and 36 bits of total
  /// samples. So the rate starts at byte 10 and the depth straddles bytes
  /// 12 and 13.
  ({int bits, int sampleRate})? _flacStreamInfo(Uint8List? bytes) {
    if (bytes == null || bytes.length < 4 + 4 + 18) return null;
    var i = 4;
    while (i + 4 <= bytes.length) {
      final last = bytes[i] & 0x80 != 0;
      final type = bytes[i] & 0x7f;
      final length = bytes[i + 1] << 16 | bytes[i + 2] << 8 | bytes[i + 3];
      if (type == 0 && i + 4 + 18 <= bytes.length) {
        final b = bytes.sublist(i + 4, i + 22);
        final sampleRate = (b[10] << 12) | (b[11] << 4) | (b[12] >> 4);
        final bits = (((b[12] & 0x01) << 4) | (b[13] >> 4)) + 1;
        if (sampleRate >= 8000 && sampleRate <= 768000 && bits >= 8 && bits <= 32) {
          return (bits: bits, sampleRate: sampleRate);
        }
        return null;
      }
      final declared = i + 4 + length;
      if (last || declared > bytes.length) break;
      i = declared;
    }
    return null;
  }
}

final monochromeStreamService = MonochromeStreamService();
