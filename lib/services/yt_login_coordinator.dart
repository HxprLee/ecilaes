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

import 'package:ecilaes/services/webview_platform.dart';
import 'package:material_ui/material_ui.dart';
import '../../signals/settings_signal.dart';
import 'youtube_datasource.dart';

class YtLoginResult {
  final bool success;
  final String? error;
  final String? username;

  const YtLoginResult(this.success, {this.error, this.username});

  static const invalid = YtLoginResult(
    false,
    error: 'Cookie string invalid. Expected SAPISID, __Secure-1PAPISID, '
        'or __Secure-3PAPISID.',
  );
}

/// Reads and validates the YouTube Music cookies from the embedded WebView.
class YtLoginCoordinator {
  static final Uri signInUri = Uri.parse(
    'https://accounts.google.com/ServiceLogin?continue='
    'https%3A%2F%2Fmusic.youtube.com',
  );

  /// Origins whose cookie jars hold the sign-in cookies.
  ///
  /// Google sets the auth cookies on `.google.com`, and the YouTube ones on
  /// `.youtube.com`; asking only music.youtube.com misses `SAPISID`
  /// entirely. Only cookies that are not HttpOnly are visible to WebKitGTK,
  /// so `SAPISID` is the one that can actually be read.
  static final List<Uri> _cookieOrigins = [
    Uri.parse('https://music.youtube.com'),
    Uri.parse('https://www.youtube.com'),
    Uri.parse('https://www.google.com'),
  ];

  /// The cookie names that carry a session.
  static const Set<String> _authCookieNames = {
    'SAPISID',
    '__Secure-1PAPISID',
    '__Secure-3PAPISID',
  };

  static const Set<String> _keptCookieNames = {
    ..._authCookieNames,
    'SID',
    '__Secure-1PSID',
    '__Secure-3PSID',
    'HSID',
    'SSID',
    'APISID',
    'LOGIN_INFO',
    'PREF',
  };

  String? validateCookieString(String input) {
    final sanitized = input.trim().replaceAll(RegExp(r'[^\x20-\x7E]'), '');
    final names = _cookieNames(sanitized);
    final hasAuth = names.any(_authCookieNames.contains);
    return hasAuth && sanitized.contains('=') ? sanitized : null;
  }

  /// Parses a `name=value; name=value` string into its cookie names.
  static Set<String> _cookieNames(String cookies) {
    return cookies
        .replaceAll('"', '')
        .split(';')
        .map((pair) {
          final idx = pair.indexOf('=');
          return idx == -1 ? '' : pair.substring(0, idx).trim();
        })
        .where((name) => name.isNotEmpty)
        .toSet();
  }

  /// Reads the cookies and saves them, without asking YouTube whether the
  /// session works. The WebView page-finished hook uses this; the check
  /// button uses [verifyAndFinalize].
  Future<YtLoginResult?> finalizeFromCookies() async {
    final cookie = await readCookies();
    if (cookie == null) return null;
    await settingsSignal.updateYtAuthCookie(cookie);
    return const YtLoginResult(true);
  }

  /// Saves the cookies, re-initializes the datasource with them, and asks
  /// YouTube who the session belongs to.
  ///
  /// Only a real answer from the account endpoint counts as connected: a
  /// cookie string that parses is not a login.
  Future<YtLoginResult> verifyAndFinalize() async {
    final cookie = await readCookies();
    if (cookie == null) {
      return const YtLoginResult(
        false,
        error: 'No auth cookie found. Finish signing in, then try again.',
      );
    }
    await settingsSignal.updateYtAuthCookie(cookie);

    // The datasource caches its client; rebuild it so the new cookie is
    // the one the next request carries.
    await youtubeDatasource.init(force: true);
    final username = await youtubeDatasource.getAccountName();
    if (username == null || username.isEmpty) {
      return const YtLoginResult(
        false,
        error: 'YouTube rejected the session. Sign in again.',
      );
    }
    await settingsSignal.updateYtAuthCookie(cookie, username: username);
    return YtLoginResult(true, username: username);
  }

  Future<YtLoginResult> acceptManualCookie(String input) async {
    final cookie = validateCookieString(input);
    if (cookie == null) return YtLoginResult.invalid;
    await settingsSignal.updateYtAuthCookie(cookie);

    await youtubeDatasource.init(force: true);
    final username = await youtubeDatasource.getAccountName();
    if (username == null || username.isEmpty) {
      return const YtLoginResult(
        false,
        error: 'YouTube rejected the pasted cookie. Copy it again from a '
            'signed-in music.youtube.com request.',
      );
    }
    await settingsSignal.updateYtAuthCookie(cookie, username: username);
    return YtLoginResult(true, username: username);
  }

  Future<String?> readCookies() async {
    try {
      // Merge every origin's jar by name; the same cookie can be set on more
      // than one domain.
      final merged = <String, String>{};
      for (final origin in _cookieOrigins) {
        final cookies = await webViewPlatform.cookies(origin);
        for (final c in cookies) {
          if (c.name.isEmpty || c.value.isEmpty) continue;
          if (_keptCookieNames.contains(c.name) ||
              c.name.startsWith('VISITOR_INFO1_LIVE') ||
              c.name == 'YSC') {
            merged.putIfAbsent(c.name, () => c.value);
          }
        }
      }
      if (merged.isEmpty) return null;
      final joined = merged.entries.map((e) => '${e.key}=${e.value}').join('; ');
      final stripped = joined.replaceAll(RegExp(r'[^\x20-\x7E]'), '');
      final hasAuth = _authCookieNames.any(merged.containsKey);
      return hasAuth ? stripped : null;
    } catch (e) {
      debugPrint('YtLoginCoordinator.readCookies error: $e');
      return null;
    }
  }

  Future<String?> readCookiesForMusicYoutube() => readCookies();
}

final ytLoginCoordinator = YtLoginCoordinator();
