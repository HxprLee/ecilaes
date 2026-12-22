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

import 'package:ecilaes/services/streaming/providers/monochrome/hifi_client.dart';
import 'package:http/http.dart' as http;

const _sessionUrl = 'https://conductor.monochrome.st/session';

/// Exchanges a Turnstile token for a Conductor session.
class MonochromeSessionService {
  MonochromeSessionService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  Future<HifiSession?> exchange(String token) async {
    try {
      final response = await _client.post(
        Uri.parse(_sessionUrl),
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
          'User-Agent': 'Ecilaes/0.6.0',
        },
        body: jsonEncode({'token': token.trim()}),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) return null;
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return null;
      final session = decoded['session'] as String?;
      if (session == null || session.isEmpty) return null;
      return HifiSession(session, (decoded['expires'] as num?)?.toInt() ?? 0);
    } catch (_) {
      return null;
    }
  }
}

final monochromeSessionService = MonochromeSessionService();
