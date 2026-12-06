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

//! Regression test for the `CurlService` desktop pipe-buffer deadlock.
//!
//! The desktop path shells out to `curl`. The Linux kernel pipe buffer is
//! 64KB, so a response larger than that fills the pipe and blocks `curl` in
//! `write()` until the reader drains it. The old implementation awaited
//! `proc.exitCode` *before* reading stdout, so both sides waited on each
//! other and the request only ended when the 15s timeout fired.
//!
//! The test serves a body well over the pipe buffer from a local HTTP server
//! and asserts the request completes fast and with the full body.

import 'dart:convert';
import 'dart:io';

import 'package:ecilaes/services/curl_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Comfortably over the 64KB pipe buffer, and over the 32KB pipe limit on
  // other kernels too.
  final body = 'x' * (512 * 1024);

  late HttpServer server;
  late Uri url;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    url = Uri.parse('http://127.0.0.1:${server.port}/big');
    server.listen((HttpRequest request) async {
      request.response
        ..statusCode = 200
        ..headers.contentLength = body.length
        ..add(utf8.encode(body));
      await request.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  test('a response larger than the pipe buffer does not deadlock', () async {
    final stopwatch = Stopwatch()..start();

    final response = await CurlService.get(url.toString());

    stopwatch.stop();

    expect(response.statusCode, 200);
    expect(response.body.length, body.length);
    // The old ordering hit the 15s timeout. The fix returns in well under
    // a second for a local server.
    expect(
      stopwatch.elapsed,
      lessThan(const Duration(seconds: 5)),
      reason: 'the curl pipes were not drained before awaiting the exit code',
    );
  });
}
