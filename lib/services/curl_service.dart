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
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_curl/flutter_curl.dart' as fc;

class CurlResponse {
  final int statusCode;
  final String body;
  final Map<String, String> headers;

  CurlResponse({
    required this.statusCode,
    required this.body,
    required this.headers,
  });

  @override
  String toString() => 'CurlResponse(status: $statusCode, bodyLength: ${body.length})';
}

class CurlService {
  static fc.Client? _mobileClient;

  static Future<CurlResponse> get(
    String url, {
    Map<String, String>? headers,
    bool followRedirects = true,
    String? userAgent,
  }) async {
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      return _getMobile(
        url,
        headers: headers,
        followRedirects: followRedirects,
        userAgent: userAgent,
      );
    } else {
      return _getDesktop(
        url,
        headers: headers,
        followRedirects: followRedirects,
        userAgent: userAgent,
      );
    }
  }

  static Future<CurlResponse> _getMobile(
    String url, {
    Map<String, String>? headers,
    bool followRedirects = true,
    String? userAgent,
  }) async {
    _mobileClient ??= fc.Client();
    final requestHeaders = Map<String, String>.from(headers ?? {});
    if (userAgent != null) {
      requestHeaders['User-Agent'] = userAgent;
    }

    final request = fc.Request(
      url: url,
      method: 'GET',
      headers: requestHeaders,
    );

    final response = await _mobileClient!.send(request);
    final body = utf8.decode(response.body);

    return CurlResponse(
      statusCode: response.statusCode,
      body: body,
      headers: response.headers.map((k, v) => MapEntry(k, v.toString())),
    );
  }

  static Future<CurlResponse> _getDesktop(
    String url, {
    Map<String, String>? headers,
    bool followRedirects = true,
    String? userAgent,
  }) async {
    final args = <String>['-s', '-i'];
    if (followRedirects) {
      args.add('-L');
    }
    if (userAgent != null) {
      args.addAll(['-A', userAgent]);
    }
    if (headers != null) {
      headers.forEach((k, v) {
        args.addAll(['-H', '$k: $v']);
      });
    }
    // `--` stops curl from interpreting the URL or any of its characters as
    // options, preventing a user-supplied URL from injecting flags (e.g. -o).
    args.addAll(['--', url]);

    // Wall-clock budget for the whole request, including curl invocation.
    // Without this, a stalled `Process.run` Future never resolves.
    final proc = await Process.start('curl', args);
    try {
      // The pipes must be drained BEFORE waiting for the exit code. curl
      // writes ~600KB to stdout; the OS pipe buffer is 64KB, so curl blocks
      // on write until the reader drains it. Awaiting exitCode first
      // deadlocks until the timeout.
      //
      // The timeout covers the whole read, not just the exit code, so a curl
      // that hangs without writing is still bounded.
      final result = await Future.wait([
        proc.stdout.transform(utf8.decoder).join(),
        proc.stderr.transform(utf8.decoder).join(),
      ]).timeout(const Duration(seconds: 15));
      final exitCode = await proc.exitCode.timeout(
        const Duration(seconds: 15),
      );
      final stdout = result[0];
      final stderr = result[1];

      if (exitCode != 0) {
        throw Exception('curl failed with exit code $exitCode: $stderr');
      }

      return _parseCurlOutput(stdout);
    } on TimeoutException {
      proc.kill(ProcessSignal.sigterm);
      // Give it a moment to exit cleanly, then force-kill.
      try {
        await proc.exitCode.timeout(const Duration(seconds: 2));
      } catch (_) {
        proc.kill(ProcessSignal.sigkill);
      }
      throw Exception('curl timed out after 15s: $url');
    }
  }

  static CurlResponse _parseCurlOutput(String output) {
    // In case of HTTP redirects (-L), curl -i outputs each redirect response block.
    // We want the headers and body of the final response.
    final blocks = output.split(RegExp(r'\r?\n\r?\n'));
    if (blocks.length < 2) {
      return CurlResponse(
        statusCode: 200,
        body: output,
        headers: {},
      );
    }

    // Find the last block that starts with HTTP/ (the final response header block)
    int finalHeaderIndex = 0;
    for (int i = 0; i < blocks.length - 1; i++) {
      if (blocks[i].trimLeft().startsWith('HTTP/')) {
        finalHeaderIndex = i;
      }
    }

    final headerPart = blocks[finalHeaderIndex];
    final bodyPart = blocks.sublist(finalHeaderIndex + 1).join('\n\n');

    final headerLines = headerPart.split(RegExp(r'\r?\n'));
    final statusLine = headerLines.first;
    int statusCode = 0;
    try {
      final parts = statusLine.split(' ');
      if (parts.length > 1) {
        statusCode = int.parse(parts[1]);
      }
    } catch (e) {
      debugPrint('CurlService: Status code parse error: $e');
    }

    final responseHeaders = <String, String>{};
    for (var i = 1; i < headerLines.length; i++) {
        final line = headerLines[i];
        final colonIndex = line.indexOf(':');
        if (colonIndex != -1) {
            final key = line.substring(0, colonIndex).trim().toLowerCase();
            final value = line.substring(colonIndex + 1).trim();
            // Append multiple values (like set-cookie) if needed, but for now just store
            if (responseHeaders.containsKey(key)) {
                responseHeaders[key] = '${responseHeaders[key]}; $value';
            } else {
                responseHeaders[key] = value;
            }
        }
    }

    return CurlResponse(
      statusCode: statusCode,
      body: bodyPart,
      headers: responseHeaders,
    );
  }
}
