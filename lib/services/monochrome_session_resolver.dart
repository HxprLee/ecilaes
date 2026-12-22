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

import 'package:ecilaes/services/monochrome_session_service.dart';
import 'package:ecilaes/services/streaming/providers/monochrome/hifi_client.dart';
import 'package:ecilaes/services/webview_platform.dart';

const monochromeChallengeUrl = 'https://monochrome.st/challenge';

/// Extracts the Turnstile token from JavaScript evaluation, with the quotes
/// WebKitGTK/WebView2 may add around a returned string removed.
String turnstileTokenFromJs(dynamic value) {
  if (value == null) return '';
  final raw = value.toString();
  if (raw.length >= 2 && raw.startsWith('"') && raw.endsWith('"')) {
    return raw.substring(1, raw.length - 1);
  }
  return raw == 'null' ? '' : raw;
}

/// Runs the Turnstile challenge WebView and passes its token to the client.
class MonochromeSessionResolver implements HifiSessionResolver {
  MonochromeSessionResolver({
    Future<String?> Function()? challenge,
    MonochromeSessionService? service,
  })  : _challenge = challenge,
        _service = service ?? monochromeSessionService;

  final Future<String?> Function()? _challenge;
  final MonochromeSessionService _service;

  static const tokenScript =
      "document.getElementsByName('cf-turnstile-response')[0]?.value ?? ''";

  @override
  Future<HifiSession?> resolve() async {
    final token = await (_challenge ?? _challengeInWebView)();
    if (token == null || token.trim().isEmpty) return null;
    return _service.exchange(token);
  }

  Future<String?> _challengeInWebView() async {
    final controller = webViewPlatform.controller();
    await controller.loadRequest(Uri.parse(monochromeChallengeUrl));
    final completer = Completer<String?>();
    final timer = Timer.periodic(const Duration(milliseconds: 500), (t) async {
      final value = await controller.runJavaScriptReturningResult(tokenScript);
      final token = turnstileTokenFromJs(value);
      if (token.isNotEmpty) {
        t.cancel();
        if (!completer.isCompleted) completer.complete(token);
      }
    });
    return completer.future.timeout(
      const Duration(minutes: 2),
      onTimeout: () {
        timer.cancel();
        return null;
      },
    );
  }
}
