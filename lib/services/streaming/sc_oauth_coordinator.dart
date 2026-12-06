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
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

/// Drives the SoundCloud OAuth2 + PKCE sign-in flow.
///
/// Spawns a loopback HTTP server, opens the SC consent page in the user's
/// default browser, captures the `?code=...` redirect, and exchanges it for
/// a long-lived access token via api.soundcloud.com/oauth2/token.
///
/// The `client_id` is the SoundCloud Web app's public client id
/// (redirect_uri restricted to api.soundcloud.com callback hostnames by
/// SC's OAuth config).
class ScOAuthCoordinator {
  static final ScOAuthCoordinator _instance = ScOAuthCoordinator._();
  factory ScOAuthCoordinator() => _instance;
  ScOAuthCoordinator._();

  /// Public web client id shipped with soundcloud.com. SC's OAuth config
  /// accepts loopback redirect URIs for this client.
  static const _clientId = 'W6c2GgsOu0w4WpYr9dA5sAvAjFPjpvUk';
  static const _authorizeUrl = 'https://secure.soundcloud.com/authorize';
  static const _tokenUrl = 'https://api.soundcloud.com/oauth2/token';

  /// Local loopback port for the OAuth redirect. SC's allowlist contains
  /// 127.0.0.1 + port 8080 for the official web client.
  static const _redirectPort = 8080;
  static const _redirectPath = '/callback';
  static String get _redirectUri => 'http://127.0.0.1:$_redirectPort$_redirectPath';

  Future<ScOAuthResult> signIn() async {
    final server = await _bindLoopbackServer();
    try {
      final auth = await _awaitAuthorizationCode(server);
      if (auth == null) {
        return ScOAuthResult(success: false, error: 'Sign-in cancelled.');
      }
      final token = await _exchangeCodeForToken(auth.code, auth.verifier);
      return ScOAuthResult(success: true, accessToken: token);
    } catch (e) {
      debugPrint('SC OAuth sign-in failed: $e');
      return ScOAuthResult(success: false, error: e.toString());
    } finally {
      await server.close(force: true);
    }
  }

  Future<HttpServer> _bindLoopbackServer() async {
    final candidates = [_redirectPort, 0];
    Object? lastError;
    for (final port in candidates) {
      try {
        return await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      } catch (e) {
        lastError = e;
      }
    }
    throw StateError('Failed to bind loopback OAuth server: $lastError');
  }

  Future<_AuthResult?> _awaitAuthorizationCode(HttpServer server) async {
    final verifier = _generateCodeVerifier();
    final challenge = await _computeCodeChallenge(verifier);

    final authUrl = Uri.parse(_authorizeUrl).replace(queryParameters: {
      'client_id': _clientId,
      'response_type': 'code',
      'redirect_uri': _redirectUri,
      'code_challenge': challenge,
      'code_challenge_method': 'S256',
      'scope': '*',
    });

    if (!await launchUrl(authUrl, mode: LaunchMode.externalApplication)) {
      throw StateError('Could not open the system browser for sign-in.');
    }

    final resultCompleter = Completer<_AuthResult?>();

    server.listen((req) async {
      final params = req.uri.queryParameters;
      if (params.containsKey('code')) {
        _respondWithPage(req.response, success: true);
        if (!resultCompleter.isCompleted) {
          resultCompleter.complete(_AuthResult(params['code']!, verifier));
        }
      } else if (params.containsKey('error')) {
        _respondWithPage(req.response, success: false,
            message: params['error_description'] ?? params['error'] ?? 'unknown_error');
        if (!resultCompleter.isCompleted) {
          resultCompleter.completeError(
              StateError(params['error'] ?? 'unknown_error'));
        }
      } else {
        _respondWithPage(req.response, success: false,
            message: 'Unexpected response.');
        if (!resultCompleter.isCompleted) {
          resultCompleter.completeError(
              StateError('Unexpected response from SoundCloud.'));
        }
      }
    });

    // Bound the wait — if the user never returns from the browser,
    // give up after 5 minutes.
    return resultCompleter.future.timeout(
      const Duration(minutes: 5),
      onTimeout: () => null,
    );
  }

  Future<String> _exchangeCodeForToken(String code, String verifier) async {
    final client = HttpClient();
    try {
      final req = await client.postUrl(Uri.parse(_tokenUrl));
      req.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
        charset: 'utf-8',
      );
      req.write(Uri(queryParameters: {
        'client_id': _clientId,
        'grant_type': 'authorization_code',
        'code': code,
        'redirect_uri': _redirectUri,
        'code_verifier': verifier,
      }).query);
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      if (resp.statusCode != 200) {
        throw StateError(
            'Token exchange failed (${resp.statusCode}): ${_truncate(body)}');
      }
      final json = jsonDecode(body) as Map<String, dynamic>;
      final token = json['access_token'] as String?;
      if (token == null || token.isEmpty) {
        throw StateError('Token exchange returned no access_token.');
      }
      return token;
    } finally {
      client.close(force: true);
    }
  }

  String _generateCodeVerifier() {
    final rnd = Random.secure();
    final bytes = List<int>.generate(32, (_) => rnd.nextInt(256));
    return base64Url
        .encode(bytes)
        .replaceAll('=', '')
        .replaceAll('+', '-')
        .replaceAll('/', '_');
  }

  Future<String> _computeCodeChallenge(String verifier) async {
    final digest = sha256.convert(utf8.encode(verifier));
    return base64Url
        .encode(digest.bytes)
        .replaceAll('=', '')
        .replaceAll('+', '-')
        .replaceAll('/', '_');
  }

  void _respondWithPage(HttpResponse response, {required bool success, String message = ''}) {
    response.headers.contentType = ContentType.html;
    final color = success ? '#1DB954' : '#cc0000';
    final title = success ? 'Signed in to SoundCloud' : 'Sign-in failed';
    response.write('''
<!doctype html>
<html><head><title>$title</title></head>
<body style="font-family: system-ui; padding: 40px; background: #111; color: #eee;">
  <h1 style="color: $color;">$title</h1>
  <p>${message.isEmpty ? 'You can close this window and return to Ecilaes.' : message}</p>
</body></html>''');
  }

  String _truncate(String s) => s.length > 200 ? '${s.substring(0, 200)}…' : s;
}

class _AuthResult {
  _AuthResult(this.code, this.verifier);
  final String code;
  final String verifier;
}

class ScOAuthResult {
  ScOAuthResult({required this.success, this.accessToken, this.error});
  final bool success;
  final String? accessToken;
  final String? error;
}

final scOAuthCoordinator = ScOAuthCoordinator();
