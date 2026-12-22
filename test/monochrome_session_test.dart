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
import 'dart:typed_data';

import 'package:ecilaes/services/monochrome_session_resolver.dart';
import 'package:ecilaes/services/streaming/providers/monochrome/hifi_client.dart';
import 'package:ecilaes/services/streaming/providers/monochrome/monochrome_stream_service.dart';
import 'package:flutter_test/flutter_test.dart';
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

http.Response _json(Object body) => http.Response(
      jsonEncode(body),
      200,
      headers: {'content-type': 'application/json'},
    );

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
