import 'dart:async';
import 'dart:io';

import 'package:ecilaes/services/loudness_cache_service.dart';
import 'package:ecilaes/services/loudness_scan_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ecilaes_loudness_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('LoudnessCacheService persists entries and validates size + mtime', () async {
    final cachePath = '${tempDir.path}/loudness_cache.json';
    final audioFile = File('${tempDir.path}/track.flac');
    await audioFile.writeAsBytes(List<int>.filled(128, 1));

    final cache = LoudnessCacheService(cacheFilePath: cachePath);
    expect(await cache.get(audioFile.path), isNull);

    await cache.put(audioFile.path, -11.42);
    expect(await cache.get(audioFile.path), closeTo(-11.42, 1e-6));

    // Reload from disk with a fresh instance.
    final reloaded = LoudnessCacheService(cacheFilePath: cachePath);
    expect(await reloaded.get(audioFile.path), closeTo(-11.42, 1e-6));

    // Modifying size invalidates the cached measurement.
    await audioFile.writeAsBytes(List<int>.filled(256, 2));
    expect(await reloaded.get(audioFile.path), isNull);

    final stats = await reloaded.getStats();
    expect(stats.fileCount, 1);
    expect(stats.sizeBytes, greaterThan(0));

    await reloaded.clear();
    expect(await reloaded.get(audioFile.path), isNull);
    expect((await reloaded.getStats()).fileCount, 0);
  });

  test('LoudnessScanService deduplicates concurrent scans for the same path', () async {
    final cache = LoudnessCacheService(
      cacheFilePath: '${tempDir.path}/loudness_cache.json',
    );
    final audioFile = File('${tempDir.path}/song.mp3');
    await audioFile.writeAsBytes([1, 2, 3, 4]);

    var calls = 0;
    final gate = Completer<double?>();
    final scanner = LoudnessScanService(
      cache: cache,
      measureFn: (path) {
        calls++;
        return gate.future;
      },
      maxConcurrent: 2,
    );

    final f1 = scanner.scanAndCache(audioFile.path);
    final f2 = scanner.scanAndCache(audioFile.path);
    await Future<void>.delayed(Duration.zero);
    gate.complete(-15.5);

    expect(await Future.wait([f1, f2]), [-15.5, -15.5]);
    expect(calls, 1);
    expect(await cache.get(audioFile.path), closeTo(-15.5, 1e-6));

    // Subsequent call hits cache without invoking measureFn.
    expect(await scanner.scanAndCache(audioFile.path), closeTo(-15.5, 1e-6));
    expect(calls, 1);
  });

  test('LoudnessScanService bounds concurrency across distinct paths', () async {
    final cache = LoudnessCacheService(
      cacheFilePath: '${tempDir.path}/loudness_cache.json',
    );
    final files = <File>[];
    for (var i = 0; i < 4; i++) {
      final f = File('${tempDir.path}/song_$i.mp3');
      await f.writeAsBytes([i, i + 1]);
      files.add(f);
    }

    var active = 0;
    var maxActive = 0;
    final scanner = LoudnessScanService(
      cache: cache,
      maxConcurrent: 2,
      measureFn: (path) async {
        active++;
        if (active > maxActive) maxActive = active;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        active--;
        return -12.0;
      },
    );

    final results = await Future.wait(files.map((f) => scanner.scanAndCache(f.path)));
    expect(results, everyElement(closeTo(-12.0, 1e-6)));
    expect(maxActive, lessThanOrEqualTo(2));
  });

  test('LoudnessScanService skips YouTube .loudness sidecars but scans rg: sidecars', () async {
    final cache = LoudnessCacheService(
      cacheFilePath: '${tempDir.path}/loudness_cache.json',
    );
    final ytAudio = File('${tempDir.path}/yt.audio');
    await ytAudio.writeAsBytes([1, 2, 3]);
    await File('${tempDir.path}/yt.loudness').writeAsString('6.69\n');

    final rgAudio = File('${tempDir.path}/tidal.audio');
    await rgAudio.writeAsBytes([1, 2, 3]);
    await File('${tempDir.path}/tidal.loudness').writeAsString('rg:-3.5\n');

    final scanned = <String>[];
    final scanner = LoudnessScanService(
      cache: cache,
      measureFn: (path) async {
        scanned.add(path);
        return -16.0;
      },
    );

    expect(await scanner.scanAndCache(ytAudio.path), isNull);
    expect(await scanner.scanAndCache(rgAudio.path), closeTo(-16.0, 1e-6));
    expect(scanned, [rgAudio.path]);
  });
}
