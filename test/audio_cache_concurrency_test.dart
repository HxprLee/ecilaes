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

import 'package:ecilaes/models/song.dart';
import 'package:ecilaes/services/audio_cache_service.dart';
import 'package:ecilaes/services/provider_priority_service.dart';
import 'package:ecilaes/services/streaming/provider_registry.dart';
import 'package:ecilaes/services/streaming/providers/monochrome/hifi_client.dart';
import 'package:ecilaes/services/tidal_match_service.dart';
import 'package:ecilaes/signals/settings_signal.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeStreamService implements StreamingStreamService {
  _FakeStreamService(this.source, {this.onDownload});

  @override
  final SongSource source;
  @override
  String? lastStreamMimeType;
  @override
  int? lastStreamBitrateKbps;

  final Future<File?> Function(String id, String outputPath)? onDownload;
  final List<String> downloadedIds = [];

  @override
  Future<File?> downloadAudioToFile(String id, String outputPath) async {
    downloadedIds.add(id);
    if (onDownload != null) return onDownload!(id, outputPath);
    final file = File(outputPath);
    await file.create(recursive: true);
    await file.writeAsBytes(List.filled(5000, 1));
    lastStreamMimeType =
        source == SongSource.monochrome ? 'audio/flac' : 'audio/mp4';
    return file;
  }

  @override
  Future<ProgressiveStream?> openStream(
    String id, {
    String cachePath = '',
  }) async =>
      null;
}

class _MatchStub implements TidalMatchService {
  _MatchStub(this.matchId);
  final String matchId;
  bool markedUnavailable = false;

  @override
  TidalMatch? get(String id, {DateTime? now}) => TidalMatch(
        tidalId: matchId,
        verdict: TidalVerdict.confirmed,
        score: 0.95,
        title: 'Song',
        artist: 'Artist',
        durationMs: 200000,
        resolvedAt: DateTime.now(),
        expiresAt: null,
      );

  @override
  Future<String?> localTwinFor(String id) async => null;

  @override
  Future<TidalResolution?> resolve(
    String id, {
    required String title,
    required String artist,
    required int durationMs,
    Duration budget = const Duration(seconds: 2),
    bool manual = false,
    Set<String> excludeTidalIds = const {},
  }) async =>
      null;

  @override
  Future<void> markUnavailable(
    String id, {
    Duration ttl = const Duration(hours: 24),
  }) async {
    markedUnavailable = true;
  }

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('AudioCacheService limits concurrent background downloads', () async {
    final cache = AudioCacheService();
    var running = 0;
    var peak = 0;
    final gates = List.generate(5, (_) => Completer<void>());

    final futures = [
      for (var i = 0; i < gates.length; i++)
        cache.runWithDownloadSlot(() async {
          running++;
          if (running > peak) peak = running;
          await gates[i].future;
          running--;
          return i;
        }),
    ];

    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(running, AudioCacheService.maxConcurrentDownloads);
    expect(peak, AudioCacheService.maxConcurrentDownloads);

    for (final gate in gates) {
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }

    final results = await Future.wait(futures);
    expect(results, [0, 1, 2, 3, 4]);
    expect(running, 0);
    expect(peak, AudioCacheService.maxConcurrentDownloads);
  });

  test('getDownloadedIds strips the full .audio suffix', () async {
    final dir = await Directory.systemTemp.createTemp('ecilaes_cache_ids_');
    addTearDown(() => dir.delete(recursive: true));
    final monoDir = Directory('${dir.path}/monochrome')
      ..createSync(recursive: true);
    File('${monoDir.path}/x:abc123.audio').writeAsBytesSync(const [1, 2, 3]);

    final cache = AudioCacheService()..setCacheDirForTest(dir.path);
    addTearDown(() => cache.setCacheDirForTest(null));

    expect(await cache.getDownloadedIds(SongSource.monochrome), ['x:abc123']);
  });

  test('preCacheSong caches Monochrome first and falls back to YouTube on 404',
      () async {
    final dir = await Directory.systemTemp.createTemp('ecilaes_precache_');
    addTearDown(() => dir.delete(recursive: true));

    final cache = AudioCacheService()..setCacheDirForTest(dir.path);
    addTearDown(() => cache.setCacheDirForTest(null));

    final prevPriority = settingsSignal.providerPriorityStream.value.toList();
    final prevPreCache = settingsSignal.enablePreCaching.value;
    settingsSignal.enablePreCaching.value = true;
    settingsSignal.providerPriorityStream.value = [
      SongSource.monochrome,
      SongSource.youtubeMusic,
    ];
    addTearDown(() {
      settingsSignal.providerPriorityStream.value = prevPriority;
      settingsSignal.enablePreCaching.value = prevPreCache;
    });

    final prevMono = providerRegistry.canServeAudio(SongSource.monochrome)
        ? providerRegistry.streamService(SongSource.monochrome)
        : null;
    final prevYt = providerRegistry.canServeAudio(SongSource.youtubeMusic)
        ? providerRegistry.streamService(SongSource.youtubeMusic)
        : null;
    addTearDown(() {
      if (prevMono != null) {
        providerRegistry.registerAudio(SongSource.monochrome, prevMono);
      }
      if (prevYt != null) {
        providerRegistry.registerAudio(SongSource.youtubeMusic, prevYt);
      }
    });

    // 1. Monochrome succeeds -> caches Monochrome only.
    final monoOk = _FakeStreamService(SongSource.monochrome);
    final ytUnused = _FakeStreamService(SongSource.youtubeMusic);
    providerRegistry.registerAudio(SongSource.monochrome, monoOk);
    providerRegistry.registerAudio(SongSource.youtubeMusic, ytUnused);

    final matchesOk = _MatchStub('x:ok');
    final file = await cache.preCacheSong(
      id: 'yt:song1',
      title: 'Song',
      artist: 'Artist',
      durationMs: 200000,
      priorityService: ProviderPriorityService(matchService: matchesOk),
      matchService: matchesOk,
    );
    expect(file, isNotNull);
    expect(monoOk.downloadedIds, ['x:ok']);
    expect(ytUnused.downloadedIds, isEmpty);

    // 2. Monochrome 404 NOT_AVAILABLE -> marks unavailable and falls back to YT.
    final mono404 = _FakeStreamService(
      SongSource.monochrome,
      onDownload: (_, _) async => throw const HifiException(
        'https://conductor.monochrome.st returned 404 (NOT_AVAILABLE)',
        statusCode: 404,
        errorCode: 'NOT_AVAILABLE',
      ),
    );
    final ytFallback = _FakeStreamService(SongSource.youtubeMusic);
    providerRegistry.registerAudio(SongSource.monochrome, mono404);
    providerRegistry.registerAudio(SongSource.youtubeMusic, ytFallback);

    final matches404 = _MatchStub('x:missing');
    final fallbackFile = await cache.preCacheSong(
      id: 'yt:song2',
      title: 'Song 2',
      artist: 'Artist',
      durationMs: 200000,
      priorityService: ProviderPriorityService(matchService: matches404),
      matchService: matches404,
    );
    expect(fallbackFile, isNotNull);
    expect(matches404.markedUnavailable, isTrue);
    expect(ytFallback.downloadedIds, ['song2']);
  });
  test('cacheStream returns null and does not download when playback reserved',
      () async {
    final dir = await Directory.systemTemp.createTemp('ecilaes_cache_reserved_');
    addTearDown(() => dir.delete(recursive: true));
    final cache = AudioCacheService()..setCacheDirForTest(dir.path);
    addTearDown(() => cache.setCacheDirForTest(null));
    final prevPreCache = settingsSignal.enablePreCaching.value;
    settingsSignal.enablePreCaching.value = true;
    addTearDown(() => settingsSignal.enablePreCaching.value = prevPreCache);

    final prevMono = providerRegistry.canServeAudio(SongSource.monochrome)
        ? providerRegistry.streamService(SongSource.monochrome)
        : null;
    addTearDown(() {
      if (prevMono != null) providerRegistry.registerAudio(SongSource.monochrome, prevMono);
    });
    final fake = _FakeStreamService(SongSource.monochrome);
    providerRegistry.registerAudio(SongSource.monochrome, fake);

    cache.reservePlaybackPath(SongSource.monochrome, 'x:reserved', '${dir.path}/x:reserved.audio');
    addTearDown(() => cache.releasePlaybackPath(SongSource.monochrome, 'x:reserved'));

    final result = await cache.cacheStream(SongSource.monochrome, 'x:reserved');
    expect(result, isNull);
    expect(fake.downloadedIds, isEmpty);
  });

  test('cancelAll stops queued waiters and invokes onCancelAllDownloads', () async {
    final dir = await Directory.systemTemp.createTemp('ecilaes_cache_cancel_');
    addTearDown(() => dir.delete(recursive: true));
    final cache = AudioCacheService()..setCacheDirForTest(dir.path);
    addTearDown(() => cache.setCacheDirForTest(null));
    final prevPreCache = settingsSignal.enablePreCaching.value;
    settingsSignal.enablePreCaching.value = true;
    addTearDown(() => settingsSignal.enablePreCaching.value = prevPreCache);

    final prevMono = providerRegistry.canServeAudio(SongSource.monochrome)
        ? providerRegistry.streamService(SongSource.monochrome)
        : null;
    addTearDown(() {
      if (prevMono != null) providerRegistry.registerAudio(SongSource.monochrome, prevMono);
      cache.cancelAll();
    });

    final gates = <String, Completer<void>>{
      'block1': Completer<void>(),
      'block2': Completer<void>(),
    };
    final fake = _FakeStreamService(
      SongSource.monochrome,
      onDownload: (id, outputPath) async {
        final gate = gates[id];
        if (gate != null) await gate.future;
        final file = File(outputPath);
        await file.create(recursive: true);
        await file.writeAsBytes(List.filled(5000, 1));
        return file;
      },
    );
    providerRegistry.registerAudio(SongSource.monochrome, fake);

    var cancelCalled = false;
    cache.onCancelAllDownloads = () async { cancelCalled = true; };

    final f1 = cache.cacheStream(SongSource.monochrome, 'block1');
    final f2 = cache.cacheStream(SongSource.monochrome, 'block2');
    final f3 = cache.cacheStream(SongSource.monochrome, 'queued1');
    await Future<void>.delayed(const Duration(milliseconds: 30));

    cache.cancelAll();
    await Future<void>.delayed(Duration.zero);
    expect(cancelCalled, isTrue);

    for (final g in gates.values) { g.complete(); }
    await f1; await f2;
    final queuedResult = await f3;
    expect(queuedResult, isNull);
    expect(fake.downloadedIds, isNot(contains('queued1')));
  });

  test('preCacheSong falls back to YouTube on null or poison Monochrome download',
      () async {
    final dir = await Directory.systemTemp.createTemp('ecilaes_precache_null_');
    addTearDown(() => dir.delete(recursive: true));
    final cache = AudioCacheService()..setCacheDirForTest(dir.path);
    addTearDown(() => cache.setCacheDirForTest(null));
    final prevPriority = settingsSignal.providerPriorityStream.value.toList();
    final prevPreCache = settingsSignal.enablePreCaching.value;
    settingsSignal.enablePreCaching.value = true;
    settingsSignal.providerPriorityStream.value = [
      SongSource.monochrome,
      SongSource.youtubeMusic,
    ];
    addTearDown(() {
      settingsSignal.providerPriorityStream.value = prevPriority;
      settingsSignal.enablePreCaching.value = prevPreCache;
    });

    final prevMono = providerRegistry.canServeAudio(SongSource.monochrome)
        ? providerRegistry.streamService(SongSource.monochrome)
        : null;
    final prevYt = providerRegistry.canServeAudio(SongSource.youtubeMusic)
        ? providerRegistry.streamService(SongSource.youtubeMusic)
        : null;
    addTearDown(() {
      if (prevMono != null) {
        providerRegistry.registerAudio(SongSource.monochrome, prevMono);
      }
      if (prevYt != null) {
        providerRegistry.registerAudio(SongSource.youtubeMusic, prevYt);
      }
    });

    for (final mode in ['null', 'poison']) {
      final mono = _FakeStreamService(
        SongSource.monochrome,
        onDownload: (_, outputPath) async {
          if (mode == 'null') return null;
          final file = File(outputPath);
          await file.create(recursive: true);
          await file.writeAsBytes(List.filled(16, 1));
          return file;
        },
      );
      final yt = _FakeStreamService(SongSource.youtubeMusic);
      providerRegistry.registerAudio(SongSource.monochrome, mono);
      providerRegistry.registerAudio(SongSource.youtubeMusic, yt);

      final matches = _MatchStub('x:$mode');
      final file = await cache.preCacheSong(
        id: 'yt:$mode',
        title: 'Song',
        artist: 'Artist',
        durationMs: 200000,
        priorityService: ProviderPriorityService(matchService: matches),
        matchService: matches,
      );
      expect(
        file,
        isNotNull,
        reason: 'YouTube fallback for $mode must succeed',
      );
      expect(mono.downloadedIds, ['x:$mode']);
      expect(yt.downloadedIds, [mode]);
    }
  });

}
