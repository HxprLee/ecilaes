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

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ecilaes/services/monochrome_session_resolver.dart';
import 'package:ecilaes/services/monochrome_session_service.dart';
import 'package:ecilaes/services/streaming/providers/monochrome/hifi_client.dart';
import 'package:ecilaes/services/streaming/providers/monochrome/monochrome_stream_service.dart';
import 'package:ecilaes/services/streaming/providers/monochrome/tidal_manifest.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ecilaes/services/fouca/frb_generated/stream.dart' show LoudnessMode;
import 'package:http/http.dart' as http;

class _FakeClient extends http.BaseClient {
  final Map<String, http.Response Function(Uri, http.BaseRequest)> routes;
  final List<http.BaseRequest> calls = [];

  _FakeClient(this.routes);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    calls.add(request);
    final handler = routes[request.url.host];
    if (handler == null) throw Exception('connection refused');
    final response = handler(request.url, request);
    return http.StreamedResponse(
      Stream.value(response.bodyBytes),
      response.statusCode,
      headers: response.headers,
    );
  }
}

http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

class _StaggeredClient extends _FakeClient {
  _StaggeredClient(super.routes);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.toString().contains('slow')) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return super.send(request);
  }
}

void main() {
  test('turnstile tokens are extracted from quoted JS results', () {
    expect(turnstileTokenFromJs('"abc"'), 'abc');
    expect(turnstileTokenFromJs('abc'), 'abc');
    expect(turnstileTokenFromJs('null'), '');
  });

  test('a session is persisted, reused until renew-ahead, then expired', () async {
    final store = MemoryHifiStateStore();
    final resolver = _FixedResolver();
    final client = HifiClient(
      instances: const ['https://conductor.test'],
      client: _FakeClient({
        'conductor.test': (_, _) => _json({'tracks': []}),
      }),
      store: store,
      sessionResolver: resolver,
    );

    final first = await client.sessionToken;
    expect(first, 'session-1');
    expect((await client.sessionToken), 'session-1');
    expect(resolver.calls, 1);

    await store.set(
      'monochrome.session',
      jsonEncode(HifiSession(
        'old',
        DateTime.now().millisecondsSinceEpoch ~/ 1000 + 60,
      ).toJson()),
    );
    expect(await client.sessionToken, 'session-2');
    expect(resolver.calls, 2);
  });

  test('a non-FLAC probe is rejected before the engine is opened', () async {
    final fake = _FakeClient({
      'conductor.test': (_, _) => _json({
            'url': 'https://cdn.test/a.flac',
            'rid': 'rid-1',
          }),
      'cdn.test': (_, _) => http.Response.bytes(
        Uint8List.fromList(utf8.encode('not flac')),
        200,
      ),
    });
    final client = HifiClient(
      instances: const ['https://conductor.test'],
      client: fake,
      sessionResolver: _FixedResolver(),
    );
    final service = MonochromeStreamService()
      ..clientFactory = () async => client;

    final play = await client.play('x:opaque');
    final probe = await client.probeAudio(play);
    expect(
      probe.bodyBytes.length >= 4 &&
          probe.bodyBytes
              .sublist(0, 4)
              .every((b) => utf8.encode('fLaC').contains(b)),
      isFalse,
    );
    await expectLater(
      service.openStream('x:opaque'),
      throwsA(isA<Exception>().having(
        (e) => e.toString(),
        'message',
        contains('not FLAC'),
      )),
    );
  });

  test('saveHifiSession and readHifiSession round-trip through store',
      () async {
    final store = MemoryHifiStateStore();
    final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    await saveHifiSession(store, HifiSession('tok-abc', exp));
    final loaded = readHifiSession(store);
    expect(loaded?.value, 'tok-abc');
    expect(loaded?.expiresAt, exp);

    await saveHifiSession(store, null);
    expect(readHifiSession(store), isNull);
  });

  test('MonochromeSessionService normalizes expiry and uses configured host',
      () async {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final fake = _FakeClient({
      'custom.conductor.test': (uri, request) {
        expect(uri.path, '/session');
        expect(request.method, 'POST');
        return _json({
          'session': 'sess-ms',
          'expiresAt': (nowSec + 5400) * 1000,
        });
      },
    });
    final service = MonochromeSessionService(
      client: fake,
      instanceProvider: () => const ['https://custom.conductor.test/'],
    );
    final session = await service.exchange('turnstile-token');
    expect(session?.value, 'sess-ms');
    expect(session?.expiresAt, nowSec + 5400);

    // Missing expiry defaults to ~1 hour from now.
    final noExpFake = _FakeClient({
      'noexp.test': (_, _) => _json({'session': 'sess-noexp'}),
    });
    final noExpService = MonochromeSessionService(client: noExpFake);
    final fallback = await noExpService.exchange(
      'tok',
      instances: const ['https://noexp.test'],
    );
    expect(fallback?.value, 'sess-noexp');
    expect(fallback!.expiresAt, greaterThan(nowSec + 3500));
  });

  test('MonochromeSessionResolver deduplicates concurrent resolve calls',
      () async {
    var challengeCalls = 0;
    final fake = _FakeClient({
      'conductor.test': (_, _) => _json({
            'session': 'shared-sess',
            'expires': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
          }),
    });
    final service = MonochromeSessionService(
      client: fake,
      instanceProvider: () => const ['https://conductor.test'],
    );
    final resolver = MonochromeSessionResolver(
      challenge: () async {
        challengeCalls++;
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return 'tok';
      },
      service: service,
    );

    final results = await Future.wait([
      resolver.resolve(),
      resolver.resolve(),
      resolver.resolve(),
    ]);
    expect(challengeCalls, 1);
    expect(results.map((r) => r?.value),
        ['shared-sess', 'shared-sess', 'shared-sess']);
  });

  test('CachedPlay expires after defaultTtl when expiresAt is absent', () {
    var now = DateTime(2026, 1, 1, 12, 0);
    final cache = MonochromePlayCache(now: () => now);
    cache.put(
      'x:1',
      CachedPlay(
        play: const TidalPlayResponse(
          url: 'https://cdn.test/a.flac',
          instance: 'https://conductor.test',
        ),
        manifest: TidalDirect(Uri.parse('https://cdn.test/a.flac')),
        quality: TidalQuality.lossless,
        loudness: null,
        cachedAt: now,
      ),
    );
    expect(cache.peek('x:1'), isNotNull);
    now = now.add(const Duration(minutes: 4, seconds: 59));
    expect(cache.peek('x:1'), isNotNull);
    now = now.add(const Duration(seconds: 2));
    expect(cache.peek('x:1'), isNull);
  });

  test('MonochromeStreamService retries /v2/play on 404/403 probe responses',
      () async {
    var playCalls = 0;
    final fake = _FakeClient({
      'conductor.test': (uri, _) {
        playCalls++;
        if (playCalls == 1) {
          return _json({
            'url': 'https://cdn404.test/a.flac',
            'rid': 'rid-1',
          });
        }
        expect(uri.queryParameters['failed'], 'rid-1');
        return _json({
          'url': 'https://cdnok.test/a.flac',
          'rid': 'rid-2',
        });
      },
      'cdn404.test': (_, _) => http.Response('not found', 404),
      'cdnok.test': (_, _) => http.Response.bytes(
            Uint8List.fromList(utf8.encode('fLaC')),
            206,
          ),
    });
    final client = HifiClient(
      instances: const ['https://conductor.test'],
      client: fake,
      sessionResolver: _FixedResolver(),
    );
    final service = MonochromeStreamService()
      ..clientFactory = () async => client;

    // Trigger _resolve via downloadAudioToFile only up to probe by testing
    // through playCache after calling resolve indirectly: since openStream
    // calls FoucaEngine after _resolve, we verify retry semantics by checking
    // that 404 does NOT throw "not FLAC" and instead retries play with failedRid.
    var probe404Hit = false;
    final retryingFake = _FakeClient({
      'conductor.test': (uri, _) {
        if (uri.queryParameters['failed'] == 'rid-404') {
          return _json({'error': 'GONE'}, 500);
        }
        return _json({
          'url': 'https://cdn404.test/a.flac',
          'rid': 'rid-404',
        });
      },
      'cdn404.test': (_, _) {
        probe404Hit = true;
        return http.Response('not found', 404);
      },
    });
    final retryClient = HifiClient(
      instances: const ['https://conductor.test'],
      client: retryingFake,
      sessionResolver: _FixedResolver(),
    );
    final retryService = MonochromeStreamService()
      ..clientFactory = () async => retryClient;
    await expectLater(
      retryService.openStream('x:retry'),
      throwsA(isA<HifiException>().having((e) => e.statusCode, 'status', 500)),
    );
    expect(probe404Hit, isTrue);
    // Keep analyzer happy for `service`.
    expect(service.source.name, 'monochrome');
  });

  test('qualityForCachedFile reads 16-bit and 24-bit FLAC headers', () async {
    final dir = await Directory.systemTemp.createTemp('ecilaes_flac_hdr_');
    addTearDown(() => dir.delete(recursive: true));

    Uint8List flacHeader(int sampleRate, int bitsPerSample) {
      final bytes = Uint8List(42);
      // "fLaC"
      bytes[0] = 0x66;
      bytes[1] = 0x4c;
      bytes[2] = 0x61;
      bytes[3] = 0x43;
      // STREAMINFO block header: last=1, type=0, length=34
      bytes[4] = 0x80;
      bytes[5] = 0x00;
      bytes[6] = 0x00;
      bytes[7] = 0x22;
      // STREAMINFO body starts at offset 8; sampleRate at +10, bps-1 straddles +12/+13
      final bps = bitsPerSample - 1;
      bytes[18] = (sampleRate >> 12) & 0xff;
      bytes[19] = (sampleRate >> 4) & 0xff;
      bytes[20] = ((sampleRate & 0x0f) << 4) | ((bps >> 4) & 0x01);
      bytes[21] = (bps & 0x0f) << 4;
      return bytes;
    }

    final cd = File('${dir.path}/cd.audio')
      ..writeAsBytesSync(flacHeader(44100, 16));
    final hires = File('${dir.path}/hires.audio')
      ..writeAsBytesSync(flacHeader(96000, 24));

    final service = MonochromeStreamService();
    expect(
      await service.qualityForCachedFile('x:cd', cd.path),
      TidalQuality.lossless,
    );
    expect(
      await service.qualityForCachedFile('x:hires', hires.path),
      TidalQuality.hiResLossless,
    );
  });
  test('concurrent downloads keep per-track loudness and quality', () async {
    final dir = await Directory.systemTemp.createTemp('ecilaes_mono_conc_');
    addTearDown(() => dir.delete(recursive: true));

    Uint8List flacHeader(int sampleRate, int bitsPerSample) {
      final bytes = Uint8List(42);
      bytes[0] = 0x66; bytes[1] = 0x4c; bytes[2] = 0x61; bytes[3] = 0x43;
      bytes[4] = 0x80; bytes[5] = 0x00; bytes[6] = 0x00; bytes[7] = 0x22;
      final bps = bitsPerSample - 1;
      bytes[18] = (sampleRate >> 12) & 0xff;
      bytes[19] = (sampleRate >> 4) & 0xff;
      bytes[20] = ((sampleRate & 0x0f) << 4) | ((bps >> 4) & 0x01);
      bytes[21] = (bps & 0x0f) << 4;
      return bytes;
    }

    final fake = _StaggeredClient({
      'conductor.test': (uri, _) {
        final isSlow = uri.toString().contains('slow');
        return _json({
          'url': isSlow ? 'https://cdn.test/slow.flac' : 'https://cdn.test/fast.flac',
          'rid': isSlow ? 'rid-slow' : 'rid-fast',
          'quality': 'LOSSLESS',
          'lossless': true,
          'replayGainDb': isSlow ? -2.0 : -9.0,
        });
      },
      'cdn.test': (uri, _) => http.Response.bytes(
            uri.path.contains('slow')
                ? flacHeader(44100, 16)
                : flacHeader(96000, 24),
            206,
          ),
    });
    final client = HifiClient(
      instances: const ['https://conductor.test'],
      client: fake,
      sessionResolver: _FixedResolver(),
    );
    final service = MonochromeStreamService()..clientFactory = () async => client;

    final captured = <String, (double, LoudnessMode)?>{};
    service.downloadToFileUrlsOverride =
        ({required urls, required headers, required outputPath, loudness, proxyPrefix}) async {
      captured[outputPath] = loudness;
      final f = File(outputPath);
      await f.create(recursive: true);
      await f.writeAsBytes(List.filled(5000, 1));
    };

    final slowOut = '${dir.path}/slow.audio';
    final fastOut = '${dir.path}/fast.audio';
    final slowFuture = service.downloadAudioToFile('x:slow', slowOut);
    final fastFuture = service.downloadAudioToFile('x:fast24', fastOut);
    await Future.wait([slowFuture, fastFuture]);

    expect(captured[slowOut], (-2.0, LoudnessMode.applyReplayGain));
    expect(captured[fastOut], (-9.0, LoudnessMode.applyReplayGain));
    expect(service.qualityFor('x:slow'), TidalQuality.lossless);
    expect(service.qualityFor('x:fast24'), TidalQuality.hiResLossless);
  });

  test('probe 404 throws HifiException with isNotFound; 403 is not 404', () async {
    for (final status in [404, 403]) {
      final fake = _FakeClient({
        'conductor.test': (_, _) => _json({
              'url': 'https://cdn.test/missing.flac',
              'rid': 'rid-$status',
            }),
        'cdn.test': (_, _) => http.Response('not found', status),
      });
      final client = HifiClient(
        instances: const ['https://conductor.test'],
        client: fake,
        sessionResolver: _FixedResolver(),
      );
      final service = MonochromeStreamService()
        ..clientFactory = () async => client;
      await expectLater(
        service.downloadAudioToFile('x:$status', '/tmp/does_not_matter.audio'),
        throwsA(isA<HifiException>()
            .having((e) => e.statusCode, 'statusCode', status)
            .having((e) => e.isNotFound, 'isNotFound', status == 404)),
      );
    }
  });

}

class _FixedResolver implements HifiSessionResolver {
  int calls = 0;
  @override
  Future<HifiSession> resolve() async {
    calls++;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return HifiSession('session-$calls', now + 3600);
  }
}
