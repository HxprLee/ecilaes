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

import 'package:ecilaes/services/webview_platform.dart';
import 'package:ecilaes/services/yt_login_coordinator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Widget;
import 'package:webview_all/webview_all.dart' hide WebViewPlatform;

/// A cookie jar that answers per origin, like the platform one does.
class _FakeWebViewPlatform implements WebViewPlatform {
  _FakeWebViewPlatform(this.jar);

  final Map<String, List<WebViewCookie>> jar;

  @override
  Future<List<WebViewCookie>> cookies(Uri url) async => jar[url.host] ?? [];

  @override
  WebViewController controller() => throw UnimplementedError();

  @override
  Widget view(WebViewController controller) => throw UnimplementedError();
}

WebViewCookie _cookie(String name, String value) =>
    WebViewCookie(name: name, value: value, domain: '.google.com');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final coordinator = YtLoginCoordinator();

  tearDown(() => webViewPlatform = WebViewAllPlatform());

  test('a PREF-only jar is not a login', () {
    // PREF is kept (the library sends it back) but it carries nothing.
    webViewPlatform = _FakeWebViewPlatform({
      'music.youtube.com': [_cookie('PREF', 'f6=40000000')],
      'www.youtube.com': [_cookie('YSC', 'abc')],
    });

    expect(coordinator.validateCookieString('PREF=f6=40000000; YSC=abc'), isNull);
  });

  test('SAPISID from google.com makes the cookie valid', () async {
    webViewPlatform = _FakeWebViewPlatform({
      'www.google.com': [
        _cookie('SAPISID', 'sapisid-value'),
        _cookie('SID', 'sid-value'),
      ],
      'music.youtube.com': [
        _cookie('PREF', 'f6=40000000'),
        _cookie('__Secure-1PAPISID', 'one-p'),
      ],
    });

    final cookie = await coordinator.readCookies();
    expect(cookie, contains('SAPISID=sapisid-value'));
    expect(cookie, contains('SID=sid-value'));
    expect(cookie, contains('__Secure-1PAPISID=one-p'));
    expect(cookie, contains('PREF=f6=40000000'));
  });

  test('the auth cookie is matched by exact name', () {
    // A cookie whose *value* mentions SAPISID must not count.
    expect(coordinator.validateCookieString('FOO=SAPISID=x'), isNull);
    expect(coordinator.validateCookieString('__Secure-3PAPISID=abc'), isNotNull);
  });
}
