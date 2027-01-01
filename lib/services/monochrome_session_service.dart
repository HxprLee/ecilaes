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

import 'package:ecilaes/services/streaming/providers/monochrome/default_instances.dart';
import 'package:ecilaes/services/streaming/providers/monochrome/hifi_client.dart';
import 'package:ecilaes/signals/settings_signal.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Exchanges a Turnstile token for a Conductor session.
class MonochromeSessionService {
  MonochromeSessionService({
    http.Client? client,
    List<String> Function()? instanceProvider,
  })  : _injectedClient = client,
        _instanceProvider = instanceProvider;

  final http.Client? _injectedClient;
  final List<String> Function()? _instanceProvider;

  http.Client get _client => _injectedClient ?? sharedMonochromeHttpClient();

  List<String> _resolveInstances(List<String>? explicit) {
    final raw = explicit ??
        _instanceProvider?.call() ??
        settingsSignal.hifiInstances.value.toList();
    final cleaned = raw
        .map((s) {
          var v = s.trim();
          while (v.endsWith('/')) {
            v = v.substring(0, v.length - 1);
          }
          return v;
        })
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();
    return cleaned.isEmpty ? defaultHifiInstances : cleaned;
  }

  Future<HifiSession?> exchange(
    String token, {
    List<String>? instances,
  }) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty) return null;
    for (final instance in _resolveInstances(instances)) {
      try {
        final response = await _client.post(
          Uri.parse('$instance/session'),
          headers: {
            'Accept': 'application/json',
            'Content-Type': 'application/json',
            'User-Agent': 'Ecilaes/0.6.0',
          },
          body: jsonEncode({'token': trimmed}),
        );
        if (response.statusCode < 200 || response.statusCode >= 300) {
          debugPrint(
            'MonochromeSessionService: $instance/session returned '
            '${response.statusCode}: ${response.body}',
          );
          continue;
        }
        final decoded = jsonDecode(response.body);
        if (decoded is! Map<String, dynamic>) continue;
        final session = decoded['session'] as String?;
        if (session == null || session.isEmpty) continue;
        final rawExp =
            decoded['expires'] ?? decoded['expiresAt'] ?? decoded['exp'];
        final parsedExp = normalizeUnixSeconds(_intOf(rawExp));
        final expiresAt = (parsedExp == null || parsedExp <= 0)
            ? DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600
            : parsedExp;
        return HifiSession(session, expiresAt);
      } catch (e) {
        debugPrint(
          'MonochromeSessionService: failed to exchange session at $instance: $e',
        );
      }
    }
    return null;
  }
}

int? _intOf(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}

final monochromeSessionService = MonochromeSessionService();
