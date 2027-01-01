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
import 'dart:convert';
import 'dart:typed_data';

import 'dart:io';

import 'package:ecilaes/services/streaming/providers/monochrome/hifi_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

/// Answers per host, and records what was asked.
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

final _sessionResolver = _FixedSession('session-123');

class _FixedSession implements HifiSessionResolver {
  String token;
  _FixedSession(this.token);
  @override
  Future<HifiSession> resolve() async =>
      HifiSession(token, DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600);
}

void main() {
  setUp(() {
    _sessionResolver.token = 'session-123';
  });

  test('the bundled ISRG Root YE is a loadable trusted certificate', () {
    final context = SecurityContext();
    expect(
      () => context.setTrustedCertificatesBytes(utf8.encode(isrgRootYePem)),
      returnsNormally,
    );
  });

  test('Conductor search decodes opaque ids and lead-artist queries', () async {
    final fake = _FakeClient({
      'conductor.test': (uri, request) {
        expect(uri.path, '/catalog/search/tracks');
        expect(uri.queryParameters['q'], 'Artist Song');
        expect(uri.queryParameters['limit'], '8');
        expect(request.headers['Accept'], 'application/json');
        expect(
          request.headers['User-Agent'],
          isNot(contains('Mozilla')),
        );
        return _json({
          'tracks': [
            {
              'trackId': 'x:opaque-1',
              'title': 'Song',
              'artistNames': ['Artist', 'Guest'],
              'duration': 213000,
              'albumTitle': 'Album',
              'isrc': 'USAAA0000001',
            },
            {
              'id': 'x:opaque-2',
              'title': 'Skipped',
              'artistNames': ['Artist'],
              'playable': false,
            },
            {
              'id': 'x:opaque-3',
              'title': 'Seconds',
              'artists': [
                {'name': 'Other'},
              ],
              'duration': 180,
            },
          ],
        });
      },
    });
    final client = HifiClient(
      instances: ['https://conductor.test'],
      client: fake,
      sessionResolver: _sessionResolver,
    );

    final hits = await client.search('Artist Song');
    expect(hits.length, 2);
    expect(hits.first.id, 'x:opaque-1');
    expect(hits.first.artist, 'Artist, Guest');
    expect(hits.first.durationMs, 213000);
    expect(hits.first.album, 'Album');
    expect(hits[1].artist, 'Other');
    expect(hits[1].durationMs, 180000);
  });

  test('a 401 refreshes the session once and retries the play request', () async {
    var calls = 0;
    final fake = _FakeClient({
      'conductor.test': (uri, request) {
        calls++;
        if (calls == 1) {
          expect(uri.queryParameters['s'], 'session-123');
          return _json({'error': 'unauthorized'}, 401);
        }
        expect(uri.queryParameters['s'], 'refreshed');
        expect(uri.path, '/v2/play/x%3Aopaque-1');
        expect(uri.queryParameters['q'], 'lossless');
        return _json({
          'url': 'https://cdn.test/a.flac',
          'rid': 'rid-1',
          'exp': 1_800_000_000,
          'quality': 'LOSSLESS',
          'lossless': true,
          'format': 'FLAC',
          'source': 'tidal',
        });
      },
    });
    final resolver = _ChangingSession(['session-123', 'refreshed']);
    final client = HifiClient(
      instances: ['https://conductor.test'],
      client: fake,
      sessionResolver: resolver,
    );

    final play = await client.play('x:opaque-1');
    expect(calls, 2);
    expect(play.rid, 'rid-1');
    expect(play.quality, 'LOSSLESS');
    expect(play.lossless, true);
    expect(play.expiresAt,
        DateTime.fromMillisecondsSinceEpoch(1_800_000_000 * 1000));
  });

  test('failed rid is sent and 429 cooldown skips a busy server', () async {
    final fake = _FakeClient({
      'busy.test': (uri, _) {
        expect(uri.queryParameters['failed'], 'old-rid');
        return http.Response(
          jsonEncode({'retryAfter': 60}),
          429,
          headers: {
            'content-type': 'application/json',
            'retry-after': '60',
          },
        );
      },
      'ok.test': (_, _) => _json({
            'url': 'https://cdn.test/a.flac',
            'rid': 'rid-2',
          }),
    });
    final store = MemoryHifiStateStore();
    final client = HifiClient(
      instances: [
        'https://busy.test',
        'https://ok.test',
      ],
      client: fake,
      store: store,
      sessionResolver: _sessionResolver,
    );

    final play = await client.play('x:opaque-1', failedRid: 'old-rid');
    expect(play.rid, 'rid-2');
    expect(
      int.parse(store.get('monochrome.rate.https://busy.test')!) >
          DateTime.now().millisecondsSinceEpoch,
      isTrue,
    );
    expect(client.usableInstances, ['https://ok.test']);
  });

  test('probe and report use plain UA, Range, and the rid', () async {
    final fake = _FakeClient({
      'conductor.test': (_, _) => _json({
            'url': 'https://cdn.test/a.flac',
            'rid': 'rid-3',
          }),
      'cdn.test': (_, request) {
        expect(request.headers['Range'], 'bytes=0-41');
        expect(
          request.headers['User-Agent'],
          isNot(contains('Mozilla')),
        );
        return http.Response.bytes(
          Uint8List.fromList(utf8.encode('fLaC')),
          206,
        );
      },
      'report.test': (uri, request) {
        expect(uri.path, '/v2/report/rid-4');
        expect(
          (request as http.Request).body,
          contains('"lossless":true'),
        );
        return http.Response('ok', 200);
      },
    });
    final client = HifiClient(
      instances: ['https://conductor.test'],
      client: fake,
      sessionResolver: _sessionResolver,
    );
    final play = await client.play('x:opaque-1');

    final probe = await client.probeAudio(play);
    expect(probe.statusCode, 206);
    expect(probe.bodyBytes.sublist(0, 4), utf8.encode('fLaC'));
    await client.report(
      TidalPlayResponse(
        url: play.url,
        instance: 'https://report.test',
        rid: 'rid-4',
      ),
      ok: true,
      elapsedMs: 1200,
      lossless: true,
    );
    expect(fake.calls.last.method, 'POST');
  });

  test('a down instance is skipped in order, and no server is a clear failure',
      () async {
    final fake = _FakeClient({
      'down.test': (_, _) => throw Exception('connection refused'),
      'up.test': (_, _) => _json({'tracks': []}),
    });
    final client = HifiClient(
      instances: [
        'https://down.test',
        'https://up.test',
      ],
      client: fake,
      sessionResolver: _sessionResolver,
    );
    expect(await client.search('q'), isEmpty);
    expect(fake.calls.last.url.host, 'up.test');

    final none = HifiClient(
      instances: [],
      client: _FakeClient({}),
      sessionResolver: _sessionResolver,
    );
    await expectLater(none.search('q'), throwsA(isA<HifiException>()));
  });

  test('HifiException preserves statusCode and parsed errorCode', () async {
    final fake = _FakeClient({
      'conductor.test': (_, _) => _json({'error': 'NOT_FOUND'}, 404),
    });
    final client = HifiClient(
      instances: ['https://conductor.test'],
      client: fake,
      sessionResolver: _sessionResolver,
    );
    await expectLater(
      client.play('x:missing'),
      throwsA(isA<HifiException>()
          .having((e) => e.statusCode, 'statusCode', 404)
          .having((e) => e.errorCode, 'errorCode', 'NOT_FOUND')
          .having((e) => e.isNotFound, 'isNotFound', isTrue)
          .having((e) => e.isSessionError, 'isSessionError', isFalse)),
    );
  });

  test('403/404 with SESSION_REQUIRED clears session and retries once',
      () async {
    var calls = 0;
    final fake = _FakeClient({
      'conductor.test': (uri, _) {
        calls++;
        if (calls == 1) {
          expect(uri.queryParameters['s'], 'stale');
          return _json({'error': 'SESSION_REQUIRED'}, 403);
        }
        expect(uri.queryParameters['s'], 'fresh');
        return _json({
          'url': 'https://cdn.test/a.flac',
          'rid': 'rid-session',
        });
      },
    });
    final store = MemoryHifiStateStore();
    await saveHifiSession(
      store,
      HifiSession(
        'stale',
        DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
      ),
    );
    final client = HifiClient(
      instances: ['https://conductor.test'],
      client: fake,
      store: store,
      sessionResolver: _ChangingSession(['fresh']),
    );

    final play = await client.play('x:opaque-1');
    expect(calls, 2);
    expect(play.rid, 'rid-session');
  });

  test('expired session is not returned when resolver fails; ms exp normalizes',
      () async {
    final store = MemoryHifiStateStore();
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    await saveHifiSession(
      store,
      HifiSession('expired', nowSec - 60),
    );
    final client = HifiClient(
      instances: ['https://conductor.test'],
      client: _FakeClient({}),
      store: store,
      sessionResolver: _NullSession(),
    );
    expect(await client.sessionToken, isNull);
    expect(readHifiSession(store), isNull);

    // Millisecond expiry timestamp is normalized to unix seconds.
    final msExp = (nowSec + 7200) * 1000;
    expect(normalizeUnixSeconds(msExp), nowSec + 7200);
    await saveHifiSession(store, HifiSession('valid-ms', msExp));
    expect(await client.sessionToken, 'valid-ms');
  });

  test('non-expired session within renew-ahead window is used as fallback',
      () async {
    final store = MemoryHifiStateStore();
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    await saveHifiSession(
      store,
      HifiSession('grace-session', nowSec + 300),
    );
    final client = HifiClient(
      instances: ['https://conductor.test'],
      client: _FakeClient({}),
      store: store,
      sessionResolver: _NullSession(),
    );
    expect(await client.sessionToken, 'grace-session');
  });
}

class _NullSession implements HifiSessionResolver {
  @override
  Future<HifiSession?> resolve() async => null;
}

class _ChangingSession implements HifiSessionResolver {
  final List<String> values;
  _ChangingSession(this.values);
  @override
  Future<HifiSession> resolve() async => HifiSession(
        values.removeAt(0),
        DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
      );
}
