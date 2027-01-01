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

//! The match index: verdicts, expiry, duration gate, single-flight, local
//! twins and the persisted file. A fake HiFi client stands in for the
//! network and a temporary directory stands in for app support.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ecilaes/services/streaming/providers/monochrome/hifi_client.dart';
import 'package:ecilaes/services/tidal_match_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// A fake /search/ endpoint with configurable answers and a call counter.
class _Hifi extends HifiClient {
  _Hifi(this.answer) : super(instances: const ['https://hifi.example.test']);

    final List<TidalSearchHit> Function(String query) answer;

  int calls = 0;
  Completer<void>? gate;
  Object? error;

  @override
  Future<List<TidalSearchHit>> search(String query) async {
    calls++;
    await gate?.future;
    if (error != null) throw error!;
    return answer(query);
  }
}

Future<Directory> _tempDir() =>
    Directory.systemTemp.createTemp('ecilaes_match_test_');

Future<TidalMatchService> _service(
  Directory dir,
  _Hifi hifi, {
  bool load = true,
}) async {
  final service = await TidalMatchService.withStore(
    directory: () async => dir.path,
    clientFor: (_) => hifi,
  );
  if (load) await service.load();
  return service;
}

final _good = TidalSearchHit(
  id: 'x:123456',
  title: 'Bohemian Rhapsody (Remastered 2011)',
  artist: 'Queen',
  durationMs: 354000,
);

void main() {
  group('scoring', () {
    test('normalises case, romanization, feat. and brackets', () {
      expect(normalizeMatchText('Bohemian Rhapsody (Remastered)'),
          'bohemian rhapsody');
      expect(normalizeMatchText('Song (feat. Someone) [Live]'), 'song');
    });

    test('an exact title and artist score as confirmed', () {
      final score = matchScore(
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        hitTitle: 'Bohemian Rhapsody',
        hitArtist: 'Queen',
        durationMs: 354000,
        hitDurationMs: 354000,
      );
      expect(score, greaterThanOrEqualTo(0.8));
    });

    test('a different title is capped below confirmed', () {
      final score = matchScore(
        title: 'Another Song',
        artist: 'Queen',
        hitTitle: 'Bohemian Rhapsody',
        hitArtist: 'Queen',
        durationMs: 354000,
        hitDurationMs: 354000,
      );
      expect(score, lessThan(0.8));
    });

    test('a duration outside the hard gate is rejected', () {
      final score = matchScore(
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        hitTitle: 'Bohemian Rhapsody',
        hitArtist: 'Queen',
        durationMs: 354000,
        hitDurationMs: 400000,
      );
      expect(score, 0);
    });
  });

  group('resolution', () {
    test('a confirmed match is indexed and returned immediately next time',
        () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final hifi = _Hifi((_) => [_good]);
      final service = await _service(dir, hifi);

      final first = await service.resolve(
        'yt:54yOElN agn',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
      );
      expect(first?.match.tidalId, 'x:123456');
      expect(first?.match.verdict, TidalVerdict.confirmed);
      expect(hifi.calls, 1);

      final second = await service.resolve(
        'yt:54yOElN agn',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
      );
      expect(second?.match.tidalId, 'x:123456');
      expect(hifi.calls, 1); // an index hit makes no network request

      final persisted = File('${dir.path}/ecilaes_match_index.json');
      expect(await persisted.exists(), isTrue);
      final decoded = jsonDecode(await persisted.readAsString());
      expect(decoded['yt:54yOElN agn']['tidalId'], 'x:123456');
    });

    test('the duration gate filters a mismatched hit', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final hifi = _Hifi((_) => [
            TidalSearchHit(
              id: 'x:9',
              title: 'Bohemian Rhapsody',
              artist: 'Queen',
              durationMs: 400000,
            ),
          ]);
      final service = await _service(dir, hifi);

      final result = await service.resolve(
        'yt:x',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
      );
      expect(result, isNull);
      expect(service.get('yt:x')?.verdict, TidalVerdict.rejected);
    });

    test('a failed search caches a rejection for a week', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final hifi = _Hifi((_) => const []);
      final service = await _service(dir, hifi);

      await service.resolve(
        'yt:none',
        title: 'Unfindable',
        artist: 'Nobody',
        durationMs: 100000,
      );
      expect(service.get('yt:none')?.verdict, TidalVerdict.rejected);
      final days = service.get('yt:none')?.expiresAt
          ?.difference(DateTime.now()).inDays;
      expect(days, 6); // 7 days from just before the assertion
    });

    test('two callers share one in-flight search', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final hifi = _Hifi((_) => [_good]);
      hifi.gate = Completer<void>();
      final service = await _service(dir, hifi);

      final a = service.resolve(
        'yt:shared',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
      );
      final b = service.resolve(
        'yt:shared',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
      );
      hifi.gate!.complete();
      await Future.wait([a, b]);

      expect(hifi.calls, 1);
    });

    test('the search continues after the caller times out', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final hifi = _Hifi((_) => [_good]);
      hifi.gate = Completer<void>();
      final service = await _service(dir, hifi);

      final resolution = await service.resolve(
        'yt:slow',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
        budget: const Duration(milliseconds: 20),
      );
      expect(resolution, isNull);
      hifi.gate!.complete();
      // Let the retained continuation finish and persist.
      await Future.delayed(const Duration(milliseconds: 50));
      expect(service.get('yt:slow')?.tidalId, 'x:123456');
    });

    test('a manual re-match clears the old entry', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final hifi = _Hifi((_) => [_good]);
      final service = await _service(dir, hifi);
      await service.resolve(
        'yt:x',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
      );
      await service.resolve(
        'yt:x',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
        manual: true,
      );
      expect(hifi.calls, 2);
      expect(service.get('yt:x')?.manual, isTrue);
      expect(service.get('yt:x')?.expiresAt, isNull);
    });
  });

  group('local twins', () {
    test('a recorded twin that exists is returned as a local file', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final twin = File('${dir.path}/song.flac');
      await twin.writeAsString('audio');

      final service = await _service(dir, _Hifi((_) => const []));
      service.seed({
        'yt:x': TidalMatch(
          tidalId: 'x:1',
          verdict: TidalVerdict.confirmed,
          score: 1,
          title: 'Song',
          artist: 'Artist',
          durationMs: 100,
          resolvedAt: DateTime.now(),
          expiresAt: null,
          downloadedPath: twin.path,
        ),
      });
      expect(await service.localTwinFor('yt:x'), twin.path);
    });

    test('a missing twin is demoted and reported absent', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final service = await _service(dir, _Hifi((_) => const []));
      service.seed({
        'yt:x': TidalMatch(
          tidalId: 'x:1',
          verdict: TidalVerdict.confirmed,
          score: 1,
          title: 'Song',
          artist: 'Artist',
          durationMs: 100,
          resolvedAt: DateTime.now(),
          expiresAt: null,
          downloadedPath: '${dir.path}/gone.flac',
        ),
      });

      expect(await service.localTwinFor('yt:x'), isNull);
      expect(service.get('yt:x')?.verdict, TidalVerdict.candidate);
      expect(service.get('yt:x')?.downloadedPath, isNull);
    });

    test('a new twin is persisted', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final service = await _service(dir, _Hifi((_) => const []));
      await service.resolve(
        'yt:x',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
      );
      await service.setDownloadedPath('yt:x', '/music/song.flac');
      expect(service.get('yt:x')?.downloadedPath, '/music/song.flac');
    });
  });

  group('expiry', () {
    test('expired records are hidden, not returned', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final service = await _service(dir, _Hifi((_) => const []));
      service.seed({
        'yt:x': TidalMatch(
          tidalId: 'x:1',
          verdict: TidalVerdict.confirmed,
          score: 1,
          title: 'Song',
          artist: 'Artist',
          durationMs: 100,
          resolvedAt: DateTime.now().subtract(const Duration(days: 31)),
          expiresAt: DateTime.now().subtract(const Duration(seconds: 1)),
        ),
      });
      expect(service.get('yt:x'), isNull);
    });

    test('a manual confirmation never expires', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final service = await _service(dir, _Hifi((_) => [_good]));
      await service.resolve(
        'yt:x',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
        manual: true,
      );
      expect(service.get('yt:x')?.expiresAt, isNull);
    });

    test('legacy numeric tidalId entries are expired while keeping local twins',
        () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final twin = File('${dir.path}/legacy.flac');
      await twin.writeAsString('audio');

      final futureExp =
          DateTime.now().add(const Duration(days: 20)).toIso8601String();
      final indexFile = File('${dir.path}/ecilaes_match_index.json');
      await indexFile.writeAsString(jsonEncode({
        'yt:num': {
          'tidalId': 123456,
          'verdict': 'confirmed',
          'score': 1.0,
          'title': 'Legacy Num',
          'artist': 'Artist',
          'durationMs': 180000,
          'resolvedAt': DateTime.now().toIso8601String(),
          'expiresAt': futureExp,
          'downloadedPath': twin.path,
          'manual': false,
        },
        'yt:strnum': {
          'tidalId': '654321',
          'verdict': 'confirmed',
          'score': 1.0,
          'title': 'Legacy Str Num',
          'artist': 'Artist',
          'durationMs': 180000,
          'resolvedAt': DateTime.now().toIso8601String(),
          'expiresAt': futureExp,
          'downloadedPath': null,
          'manual': false,
        },
      }));

      final service = await _service(dir, _Hifi((_) => const []));
      expect(service.get('yt:num'), isNull);
      expect(service.get('yt:strnum'), isNull);
      expect(await service.localTwinFor('yt:num'), twin.path);
    });

    test('markUnavailable persists a short-TTL rejection', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final service = await _service(dir, _Hifi((_) => [_good]));
      await service.markUnavailable('yt:missing');
      final entry = service.get('yt:missing');
      expect(entry?.verdict, TidalVerdict.rejected);
      expect(entry?.tidalId, isEmpty);
      expect(entry?.expiresAt, isNotNull);
    });

    test('resolve with excludeTidalIds skips the failed hit and picks alternate',
        () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final bad = TidalSearchHit(
        id: 'x:bad',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
      );
      final alt = TidalSearchHit(
        id: 'x:alt',
        title: 'Bohemian Rhapsody (Remastered)',
        artist: 'Queen',
        durationMs: 354500,
      );
      final service = await _service(dir, _Hifi((_) => [bad, alt]));

      final first = await service.resolve(
        'yt:queen',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
      );
      expect(first?.match.tidalId, 'x:bad');

      final second = await service.resolve(
        'yt:queen',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
        excludeTidalIds: const {'x:bad'},
      );
      expect(second?.match.tidalId, 'x:alt');
      expect(service.get('yt:queen')?.tidalId, 'x:alt');
    });

    test('resolve with excludeTidalIds returns null without clobbering twin',
        () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final twin = File('${dir.path}/queen.flac');
      await twin.writeAsString('audio');
      final only = TidalSearchHit(
        id: 'x:only',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
      );
      final service = await _service(dir, _Hifi((_) => [only]));
      service.seed({
        'yt:queen': TidalMatch(
          tidalId: 'x:only',
          verdict: TidalVerdict.confirmed,
          score: 1,
          title: 'Bohemian Rhapsody',
          artist: 'Queen',
          durationMs: 354000,
          resolvedAt: DateTime.now(),
          expiresAt: DateTime.now().add(const Duration(days: 30)),
          downloadedPath: twin.path,
        ),
      });

      final res = await service.resolve(
        'yt:queen',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
        excludeTidalIds: const {'x:only'},
      );
      expect(res, isNull);
      expect(await service.localTwinFor('yt:queen'), twin.path);
    });

    test('a Conductor timeout is treated as no match, not a 7-day rejection',
        () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final hifi = _Hifi((_) => const [])..error =
          const HifiException('https://conductor.monochrome.st timed out');
      final service = await _service(dir, hifi);

      final res = await service.resolve(
        'yt:offline',
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        durationMs: 354000,
      );
      expect(res, isNull);
      expect(hifi.calls, 1);
      expect(service.get('yt:offline'), isNull);
    });
  });
}
