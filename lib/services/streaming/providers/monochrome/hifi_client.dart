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

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Let's Encrypt's ISRG Root YE public certificate.
///
/// Some Monochrome hosts use Let's Encrypt's generation-Y chain, which is not
/// yet in every platform trust store. Trusting this public root keeps TLS
/// verification on.
const isrgRootYePem = '''
-----BEGIN CERTIFICATE-----
MIIB2TCCAWCgAwIBAgIRAKQCa6LvbHwg1AR+XmWmk4AwCgYIKoZIzj0EAwMwLjEL
MAkGA1UEBhMCVVMxDTALBgNVBAoTBElTUkcxEDAOBgNVBAMTB1Jvb3QgWUUwHhcN
MjUwOTAzMDAwMDAwWhcNNDUwOTAyMjM1OTU5WjAuMQswCQYDVQQGEwJVUzENMAsG
A1UEChMESVNSRzEQMA4GA1UEAxMHUm9vdCBZRTB2MBAGByqGSM49AgEGBSuBBAAi
A2IABDwS/6vhrcVqcbBo+wgdI3fwn9x7DNJJOY/lTOti0vkwuRN87RhEhTH17E7X
yFjWsPYhIPt/wzOqxTd2b+4ZJNy9ID04YywF9U5zasDVyGSNErVNtz8uSGh5izW8
7j77GaNCMEAwDgYDVR0PAQH/BAQDAgEGMA8GA1UdEwEB/wQFMAMBAf8wHQYDVR0O
BBYEFKPIJlqOoUzQNWP8myPIOq5W809WMAoGCCqGSM49BAMDA2cAMGQCMHhMr8N9
LdL1VQKs9BdV81r76eXRB6mtjuNjzk6/lBsPNToWLTDzGYgtQKO1jl63uAIwGV7m
onyF377c+MM1oqVNs17sgu7F9YKZwgLmVbeOMDbKAXHtKMDLbiGllCcs8f47
-----END CERTIFICATE-----
''';

/// What the player should call the resolved stream.
enum TidalQuality {
  hiResLossless('HI_RES_LOSSLESS', 'Hi-Res Lossless'),
  lossless('LOSSLESS', 'Lossless'),
  high('HIGH', 'High'),
  low('LOW', 'Low');

  final String param;
  final String label;
  const TidalQuality(this.param, this.label);

  static TidalQuality? fromResponse(String? value, {bool? lossless}) {
    final raw = value?.toUpperCase().trim();
    if (raw == 'HI_RES_LOSSLESS' || raw == 'HI-RES LOSSLESS' || raw == 'HIRES') {
      return TidalQuality.hiResLossless;
    }
    if (raw == 'LOSSLESS' || lossless == true) return TidalQuality.lossless;
    if (raw == 'HIGH') return TidalQuality.high;
    if (raw == 'LOW') return TidalQuality.low;
    return null;
  }
}

/// Conductor v2's `/v2/play/` envelope.
class TidalPlayResponse {
  final String url;
  final String? rid;
  final DateTime? expiresAt;
  final String? quality;
  final bool? lossless;
  final String? format;
  final String? source;
  /// ReplayGain in dB from Conductor's play envelope, when present.
  final double? replayGainDb;
  final String instance;

  const TidalPlayResponse({
    required this.url,
    required this.instance,
    this.rid,
    this.expiresAt,
    this.quality,
    this.lossless,
    this.format,
    this.source,
    this.replayGainDb,
  });

  String? get absoluteUrl {
    final parsed = Uri.tryParse(url);
    if (parsed != null && parsed.hasScheme) return url;
    return Uri.parse(instance).resolve(url).toString();
  }
}

/// One `/catalog/search/tracks` hit.
class TidalSearchHit {
  final String id;
  final String title;
  final String artist;
  final int? durationMs;
  final String? album;
  final String? isrc;
  final String? artwork;

  const TidalSearchHit({
    required this.id,
    required this.title,
    required this.artist,
    this.durationMs,
    this.album,
    this.isrc,
    this.artwork,
  });
}

/// Creates an [http.Client] that trusts Let's Encrypt's ISRG Root YE.
http.Client createMonochromeHttpClient() {
  final context = SecurityContext(withTrustedRoots: true)
    ..setTrustedCertificatesBytes(utf8.encode(isrgRootYePem));
  return IOClient(HttpClient(context: context));
}

http.Client? _sharedMonochromeHttpClient;

/// Process-wide shared HTTP client for Monochrome/Conductor requests.
///
/// Must not be closed by callers.
http.Client sharedMonochromeHttpClient() =>
    _sharedMonochromeHttpClient ??= createMonochromeHttpClient();

/// Normalizes a unix timestamp that may be expressed in milliseconds to
/// seconds.
int? normalizeUnixSeconds(int? raw) {
  if (raw == null || raw <= 0) return raw;
  if (raw > 1000000000000) return raw ~/ 1000;
  return raw;
}

/// Reads the persisted Conductor session from [store].
HifiSession? readHifiSession(HifiStateStore store) {
  final raw = store.get(HifiClient.sessionKey);
  if (raw == null || raw.isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) return null;
    final session = HifiSession.fromJson(decoded);
    return HifiSession(
      session.value,
      normalizeUnixSeconds(session.expiresAt) ?? 0,
    );
  } catch (_) {
    return null;
  }
}

/// Persists or clears the Conductor session in [store].
Future<void> saveHifiSession(HifiStateStore store, HifiSession? session) {
  if (session == null) return store.set(HifiClient.sessionKey, null);
  final normalized = HifiSession(
    session.value,
    normalizeUnixSeconds(session.expiresAt) ?? 0,
  );
  return store.set(HifiClient.sessionKey, jsonEncode(normalized.toJson()));
}

class HifiException implements Exception {
  final String message;
  final int? statusCode;
  final String? errorCode;
  const HifiException(this.message, {this.statusCode, this.errorCode});

  bool get isSessionError =>
      statusCode == 401 ||
      const {'SESSION_REQUIRED', 'SESSION_EXPIRED', 'INVALID_SESSION'}
          .contains(errorCode?.toUpperCase());

  bool get isNotFound => statusCode == 404 && !isSessionError;

  @override
  String toString() => message;
}

/// Session value and its expiry, in unix seconds.
class HifiSession {
  final String value;
  final int expiresAt;

  const HifiSession(this.value, this.expiresAt);

  bool isValidAt(int nowSeconds) => expiresAt > nowSeconds;

  Map<String, dynamic> toJson() => {
        'value': value,
        'expiresAt': expiresAt,
      };

  factory HifiSession.fromJson(Map<String, dynamic> json) => HifiSession(
        (json['value'] as String?) ?? '',
        (json['expiresAt'] as num?)?.toInt() ?? 0,
      );
}

/// Where [HifiClient] keeps per-server traffic state.
abstract class HifiStateStore {
  String? get(String key);
  Future<void> set(String key, String? value);
}

/// In-memory state; the app passes a SharedPreferences-backed store.
class MemoryHifiStateStore implements HifiStateStore {
  final Map<String, String> _values = {};

  @override
  String? get(String key) => _values[key];

  @override
  Future<void> set(String key, String? value) async {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }
}

/// Supplies the Turnstile token when Conductor asks for one.
abstract class HifiSessionResolver {
  Future<HifiSession?> resolve();
}

/// The current client: Mochy Music's Conductor v2 contract.
///
/// Instances are tried in order, never in parallel: rate-limit and dead-host
/// state is persisted per server, and a failed play link must be retried with
/// the same server's `failed={rid}` parameter.
class HifiClient {
  final List<String> _instances;
  final HifiStateStore store;
  final HifiSessionResolver? sessionResolver;
  final http.Client? _injectedClient;
  Duration timeout;

  HifiClient({
    required List<String> instances,
    http.Client? client,
    HifiStateStore? store,
    this.sessionResolver,
    this.timeout = const Duration(seconds: 15),
  })  : _instances = instances
            .map(_normalize)
            .where((s) => s.isNotEmpty)
            .toSet()
            .toList(),
        store = store ?? MemoryHifiStateStore(),
        _injectedClient = client;

  http.Client get _http => _injectedClient ?? sharedMonochromeHttpClient();

  List<String> get instances => List.unmodifiable(_instances);

  /// The instance that answered the last successful request.
  String? lastInstance;

  static const _downMs = 10 * 60 * 1000;
  static const sessionKey = 'monochrome.session';
  static const _renewAheadSeconds = 30 * 60;
  Future<String?> get sessionToken async {
    final saved = readHifiSession(store);
    final now = _nowSeconds;
    if (saved != null &&
        saved.value.isNotEmpty &&
        saved.expiresAt - _renewAheadSeconds > now) {
      return saved.value;
    }
    final fresh = await sessionResolver?.resolve();
    if (fresh != null && fresh.value.isNotEmpty) {
      final normalized = HifiSession(
        fresh.value,
        normalizeUnixSeconds(fresh.expiresAt) ?? 0,
      );
      await saveHifiSession(store, normalized);
      return normalized.value;
    }
    if (saved != null && saved.value.isNotEmpty && saved.isValidAt(now)) {
      return saved.value;
    }
    if (saved != null) {
      await saveHifiSession(store, null);
    }
    return null;
  }

  int get _nowSeconds => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  /// Search Conductor's catalog. Query is `<lead artist> <title>`.
  Future<List<TidalSearchHit>> search(String query) async {
    final path = '/catalog/search/tracks?q=${Uri.encodeQueryComponent(query)}'
        '&limit=8';
    final json = await _getJson(path);
    final tracks = json['tracks'];
    if (tracks is! List) {
      throw const HifiException('Conductor returned no track list');
    }
    return tracks
        .whereType<Map<String, dynamic>>()
        .map(decodeSearchHit)
        .whereType<TidalSearchHit>()
        .toList();
  }

  /// Resolves a track URL, appending the session when required.
  Future<TidalPlayResponse> play(
    String id, {
    String? failedRid,
  }) async {
    final query = StringBuffer('q=lossless');
    if (failedRid != null && failedRid.isNotEmpty) {
      query.write('&failed=${Uri.encodeQueryComponent(failedRid)}');
    }
    var attemptedSessionRefresh = false;
    Object lastError = const HifiException('no Conductor server answered');
    for (final instance in usableInstances) {
      for (var attempt = 0; attempt < 2; attempt++) {
        final session = await sessionToken;
        final suffix = session == null || session.isEmpty
            ? ''
            : '&s=${Uri.encodeQueryComponent(session)}';
        final path =
            '/v2/play/${Uri.encodeQueryComponent(id)}?$query$suffix';
        try {
          final response = await _send(instance, path, headers: _jsonHeaders);
          final errorCode = response.statusCode < 200 || response.statusCode >= 300
              ? _extractErrorCode(response.body)
              : null;
          final isSessionErr = response.statusCode == 401 ||
              const {'SESSION_REQUIRED', 'SESSION_EXPIRED', 'INVALID_SESSION'}
                  .contains(errorCode?.toUpperCase());
          if (isSessionErr &&
              sessionResolver != null &&
              !attemptedSessionRefresh) {
            attemptedSessionRefresh = true;
            await saveHifiSession(store, null);
            continue;
          }
          final retryAfter = _rateLimitSeconds(response);
          if (retryAfter != null) {
            await _noteRateLimit(instance, retryAfter);
            lastError = HifiException(
              '$instance is busy, retry in ${retryAfter}s',
              statusCode: 429,
              errorCode: errorCode,
            );
            break;
          }
          if (response.statusCode >= 400 && response.statusCode < 500) {
            lastError = HifiException(
              _statusMessage(instance, response.statusCode, errorCode),
              statusCode: response.statusCode,
              errorCode: errorCode,
            );
            break;
          }
          if (response.statusCode < 200 || response.statusCode >= 300) {
            lastError = HifiException(
              _statusMessage(instance, response.statusCode, errorCode),
              statusCode: response.statusCode,
              errorCode: errorCode,
            );
            break;
          }
          final decoded = jsonDecode(response.body);
          if (decoded is! Map<String, dynamic>) {
            throw const HifiException('Conductor returned no play envelope');
          }
          final url = decoded['url'] as String?;
          if (url == null || url.isEmpty) {
            throw const HifiException('Conductor returned no audio URL');
          }
          await store.set(_downKey(instance), null);
          lastInstance = instance;
          final exp = normalizeUnixSeconds(
            _intOf(decoded['exp'] ?? decoded['expires'] ?? decoded['expiresAt']),
          );
          return TidalPlayResponse(
            url: url,
            instance: instance,
            rid: decoded['rid'] as String?,
            expiresAt: (exp == null || exp <= 0)
                ? null
                : DateTime.fromMillisecondsSinceEpoch(exp * 1000),
            quality: decoded['quality'] as String?,
            lossless: decoded['lossless'] as bool?,
            format: decoded['format'] as String?,
            source: decoded['source'] as String?,
            replayGainDb: _doubleOf(
              decoded['replayGainDb'] ?? decoded['replay_gain_db'] ?? decoded['replayGain'],
            ),
          );
        } on TimeoutException {
          await _noteDown(instance);
          lastError = HifiException('$instance timed out');
          break;
        } on HifiException catch (e) {
          lastError = e;
          break;
        } catch (e) {
          await _noteDown(instance);
          lastError = HifiException('$instance failed: $e');
          break;
        }
      }
    }
    if (lastError is HifiException) throw lastError;
    throw HifiException(lastError.toString());
  }

  /// Probes the first 42 bytes of a resolved audio URL.
  Future<http.Response> probeAudio(TidalPlayResponse play) async {
    return _send(
      play.instance,
      play.absoluteUrl ?? play.url,
      headers: _audioHeaders,
      absolute: true,
    );
  }

  /// Reports a play attempt. Failures never hold up playback.
  Future<void> report(
    TidalPlayResponse play, {
    required bool ok,
    required int elapsedMs,
    required bool lossless,
  }) async {
    final rid = play.rid;
    if (rid == null || rid.isEmpty) return;
    final body = jsonEncode({
      'ok': ok,
      'ms': elapsedMs,
      'lossless': lossless,
    });
    try {
      await _http.post(
        Uri.parse('${play.instance}/v2/report/${Uri.encodeQueryComponent(rid)}'),
        headers: _audioHeaders,
        body: body,
      ).timeout(timeout);
    } catch (_) {
      // Reporting is best-effort by design.
    }
  }

  List<String> get usableInstances {
    final now = DateTime.now().millisecondsSinceEpoch;
    final usable = _instances.where((instance) {
      final downUntil = _intOf(store.get(_downKey(instance))) ?? 0;
      if (downUntil > now) return false;
      final rateUntil = _intOf(store.get(_rateKey(instance))) ?? 0;
      return rateUntil <= now;
    }).toList();
    return usable.isEmpty ? _instances : usable;
  }

  Future<dynamic> _getJson(String pathAndQuery) async {
    Object lastError = const HifiException('no Conductor server answered');
    for (final instance in usableInstances) {
      try {
        final response = await _send(instance, pathAndQuery, headers: _jsonHeaders);
        final retryAfter = _rateLimitSeconds(response);
        if (retryAfter != null) {
          await _noteRateLimit(instance, retryAfter);
          lastError = HifiException(
            '$instance is busy, retry in ${retryAfter}s',
          );
          continue;
        }
        if (response.statusCode < 200 || response.statusCode >= 300) {
          if (response.statusCode >= 500) await _noteDown(instance);
          final errorCode = _extractErrorCode(response.body);
          lastError = HifiException(
            _statusMessage(instance, response.statusCode, errorCode),
            statusCode: response.statusCode,
            errorCode: errorCode,
          );
          continue;
        }
        await store.set(_downKey(instance), null);
        lastInstance = instance;
        final body = response.body.trimLeft();
        if (body.startsWith('<')) {
          throw const HifiException('Conductor returned HTML, not JSON');
        }
        return jsonDecode(body);
      } on TimeoutException {
        await _noteDown(instance);
        lastError = HifiException('$instance timed out');
      } on HifiException catch (e) {
        lastError = e;
      } catch (e) {
        await _noteDown(instance);
        lastError = HifiException('$instance failed: $e');
      }
    }
    if (lastError is HifiException) throw lastError;
    throw HifiException(lastError.toString());
  }

  Future<http.Response> _send(
    String base,
    String pathOrUrl, {
    required Map<String, String> headers,
    bool absolute = false,
  }) {
    final uri = absolute
        ? Uri.parse(pathOrUrl)
        : Uri.parse('$base$pathOrUrl');
    return _http.get(uri, headers: headers).timeout(timeout);
  }

  static const _jsonHeaders = {
    'Accept': 'application/json',
    'User-Agent': 'Ecilaes/0.6.0',
  };
  static const _audioHeaders = {
    'User-Agent': 'Ecilaes/0.6.0',
    'Range': 'bytes=0-41',
  };

  int? _rateLimitSeconds(http.Response response) {
    if (response.statusCode != 429) return null;
    final header = int.tryParse(response.headers['retry-after']?.trim() ?? '');
    int? bodyValue;
    if (header == null) {
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) {
          bodyValue = _intOf(decoded['retryAfter']);
        }
      } catch (_) {}
    }
    return (header ?? bodyValue ?? 5).clamp(1, 300);
  }

  Future<void> _noteRateLimit(String instance, int seconds) =>
      store.set(_rateKey(instance),
          '${DateTime.now().millisecondsSinceEpoch + seconds * 1000}');

  Future<void> _noteDown(String instance) =>
      store.set(_downKey(instance),
          '${DateTime.now().millisecondsSinceEpoch + _downMs}');

  String _downKey(String instance) => 'monochrome.down.$instance';
  String _rateKey(String instance) => 'monochrome.rate.$instance';

  static String _normalize(String raw) {
    var s = raw.trim();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }
}

TidalSearchHit? decodeSearchHit(Map<String, dynamic> json) {
  if (json['playable'] == false) return null;
  final id = json['trackId'] as String? ?? json['id'] as String?;
  if (id == null || id.isEmpty) return null;
  final artistNames = json['artistNames'];
  final artists = json['artists'];
  String artist;
  if (artistNames is List && artistNames.isNotEmpty) {
    artist = artistNames.whereType<String>().join(', ');
  } else if (artists is List) {
    artist = artists
        .whereType<Map<String, dynamic>>()
        .map((a) => a['displayName'] as String? ?? a['name'] as String? ?? '')
        .where((s) => s.isNotEmpty)
        .join(', ');
  } else {
    artist = '';
  }
  if (artist.isEmpty) artist = json['artist'] as String? ?? '';
  final duration = _intOf(json['duration']);
  return TidalSearchHit(
    id: id,
    title: (json['title'] as String?) ?? '',
    artist: artist,
    durationMs: duration == null
        ? null
        : duration > 10000
            ? duration
            : duration * 1000,
    album: json['albumTitle'] as String? ?? json['releaseTitle'] as String?,
    isrc: json['isrc'] as String?,
    artwork: json['artwork'] as String?,
  );
}

int? _intOf(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}

double? _doubleOf(dynamic value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value);
  return null;
}

String? _extractErrorCode(String body) {
  final trimmed = body.trimLeft();
  if (!trimmed.startsWith('{')) return null;
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is Map<String, dynamic>) {
      final err = decoded['error'] ?? decoded['code'];
      if (err is String && err.isNotEmpty) return err;
    }
  } catch (_) {}
  return null;
}

String _statusMessage(String instance, int statusCode, String? errorCode) =>
    errorCode != null
        ? '$instance returned $statusCode ($errorCode)'
        : '$instance returned $statusCode';
