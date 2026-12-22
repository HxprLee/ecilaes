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

/// One resolved Tidal manifest: either a direct URL or an ordered DASH
/// fragment list, plus the headers the fetcher must send with each request.
sealed class TidalManifest {
  /// Headers to send with every request for this manifest's URLs.
  Map<String, String> get headers;

  /// The instance origin, used to retry a refused segment URL through the
  /// proxy once. Null when the manifest carries no usable origin.
  String? get proxyPrefix;
}

/// A single URL that serves the whole track.
class TidalDirect extends TidalManifest {
  final Uri url;

  /// A direct URL is one request, so the list holds exactly [url]. The
  /// engine takes a list either way, which keeps one call site.
  final List<Uri> urls;
  @override
  final Map<String, String> headers;
  @override
  final String? proxyPrefix;

  TidalDirect(
    this.url, {
    this.headers = const {},
    this.proxyPrefix,
  }) : urls = [url];
}

/// A DASH stream: an optional init segment followed by media fragments.
class TidalDash extends TidalManifest {
  /// Init segment first (when the MPD declares one), then media in order.
  final List<Uri> urls;
  @override
  final Map<String, String> headers;
  @override
  final String? proxyPrefix;

  /// The codec of the chosen representation, for the info badge
  /// (`flac`, `mp4a.40.2`, ...).
  final String? codecs;

  TidalDash(
    this.urls, {
    this.headers = const {},
    this.proxyPrefix,
    this.codecs,
  });
}

/// The stream is DRM-protected (a `cenc` playback type or a
/// `ContentProtection` element), so it cannot be played.
class TidalDrm extends TidalManifest {
  final String reason;
  @override
  final Map<String, String> headers;
  @override
  final String? proxyPrefix;

  TidalDrm(this.reason, {this.headers = const {}, this.proxyPrefix});
}

/// A manifest that could not be read at all.
class TidalManifestError implements Exception {
  final String message;
  const TidalManifestError(this.message);
  @override
  String toString() => message;
}

/// Parses a base64 manifest from a HiFi instance into a playable form.
///
/// Pure: no I/O, no client. Rules, in order:
/// 1. [originalTrackUrl] wins (the source handed us a direct URL).
/// 2. Base64-decode; a payload containing `<MPD` is DASH.
/// 3. JSON with a `urls` array: prefer `flac`, then `lossless`, then
///    `hi-res`, else the first entry.
/// 4. A bare URL string is a direct URL.
/// 5. A `bts` MIME without a `urls` array is an error, never a URL.
///
/// Every URL is validated: only `https` is accepted, except `http` for
/// [instanceBase]'s own host (the user typed it). Loopback, link-local and
/// private addresses are rejected, so a hostile instance cannot turn the
/// player into a port scanner.
TidalManifest parseTidalManifest({
  required String base64Manifest,
  required String mimeType,
  required Uri instanceBase,
  String? originalTrackUrl,
}) {
  final headers = <String, String>{};
  final proxyPrefix = _origin(instanceBase);

  if (originalTrackUrl != null && originalTrackUrl.isNotEmpty) {
    return TidalDirect(
      _checkedUri(originalTrackUrl, instanceBase),
      headers: headers,
      proxyPrefix: proxyPrefix,
    );
  }

  final String decoded;
  try {
    decoded = utf8.decode(base64.decode(base64Manifest.trim()));
  } catch (_) {
    throw const TidalManifestError('unrecognised Tidal manifest');
  }

  final isBts = mimeType.toLowerCase().contains('bts');

  if (decoded.contains('<MPD')) {
    return _parseDash(
      decoded,
      instanceBase: instanceBase,
      proxyPrefix: proxyPrefix,
    );
  }

  final trimmed = decoded.trim();
  final asJson = _tryJson(trimmed);
  if (asJson != null && asJson['urls'] is List) {
    final urls = (asJson['urls'] as List).whereType<String>().toList();
    if (urls.isEmpty) {
      throw const TidalManifestError('unrecognised Tidal manifest');
    }
    final picked = _pickBestUrl(urls);
    return TidalDirect(
      _checkedUri(picked, instanceBase),
      headers: headers,
      proxyPrefix: proxyPrefix,
    );
  }

  if (!isBts && _looksLikeUrl(trimmed)) {
    return TidalDirect(
      _checkedUri(trimmed, instanceBase),
      headers: headers,
      proxyPrefix: proxyPrefix,
    );
  }

  throw const TidalManifestError('unrecognised Tidal manifest');
}

/// Picks the highest-quality URL from a `urls[]` array.
///
/// The order is by name, not by trust: a `flac` URL is lossless, `lossless`
/// is Tidal's own name for it, and `hi-res` is the largest. Falling back to
/// the first entry keeps a manifest that names none of them playable.
String _pickBestUrl(List<String> urls) {
  for (final needle in ['flac', 'lossless', 'hi-res']) {
    for (final url in urls) {
      if (url.toLowerCase().contains(needle)) return url;
    }
  }
  return urls.first;
}

// ---------------------------------------------------------------------------
// DASH
// ---------------------------------------------------------------------------

/// A short targeted scan of an MPD, not a full XML parse.
///
/// `package:xml` is only worth adding if this proves error-prone against a
/// captured MPD; the fields read here are a handful of attributes.
TidalManifest _parseDash(
  String mpd, {
  required Uri instanceBase,
  required String? proxyPrefix,
}) {
  if (mpd.contains('<ContentProtection') ||
      RegExp(r'playbackType\s*[=:]\s*"?[^"<\s]*cenc', caseSensitive: false)
          .hasMatch(mpd)) {
    return TidalDrm(
      'this Tidal stream is DRM-protected',
      proxyPrefix: proxyPrefix,
    );
  }

  // Each AdaptationSet up to the next one (or the end) is one audio group,
  // and each holds one or more Representations; the highest bandwidth wins.
  final setStarts = RegExp('<AdaptationSet\\b[^>]*>').allMatches(mpd).toList();
  _DashSet? best;
  for (var i = 0; i < setStarts.length; i++) {
    final start = setStarts[i].start;
    final end = i + 1 < setStarts.length ? setStarts[i + 1].start : mpd.length;
    final block = mpd.substring(start, end);
    for (final set in _parseSets(block, mpd)) {
      if (!_isDecodable(set.codecs)) continue;
      if (best == null || (set.bandwidth ?? 0) > (best.bandwidth ?? 0)) {
        best = set;
      }
    }
  }
  if (best == null) {
    throw const TidalManifestError('the manifest has no playable audio stream');
  }

  final urls = <Uri>[];
  final base = best.baseUrl;

  /// A template is relative to the set's BaseURL (which may itself be
  /// relative to the instance), so it is joined before it is validated.
  Uri join(String expanded) {
    final uri = Uri.parse(expanded);
    if (uri.hasScheme) return uri;
    return base == null ? uri : Uri.parse(base).resolveUri(uri);
  }

  if (best.initTemplate != null) {
    urls.add(_checkedUri(
      join(_expandTemplate(best.initTemplate!, best)).toString(),
      instanceBase,
    ));
  }
  for (var n = best.startNumber; n < best.startNumber + best.segmentCount; n++) {
    urls.add(_checkedUri(
      join(_expandTemplate(best.mediaTemplate!, best,
              number: n, time: best.timeOf(n)))
          .toString(),
      instanceBase,
    ));
  }
  if (urls.isEmpty) {
    throw const TidalManifestError('the manifest has no segments');
  }

  // A leading init segment is optional; the media fragments are not.
  return TidalDash(
    urls,
    proxyPrefix: proxyPrefix,
    codecs: best.codecs,
  );
}

class _DashSet {
  final String? mimeType;
  final String? codecs;
  final int? bandwidth;
  final String? representationId;
  String? baseUrl;
  String? initTemplate;
  String? mediaTemplate;
  int startNumber = 1;
  int? duration;
  int timescale = 1;
  int segmentCount = 1;
  int? mediaPresentationDurationMs;

  /// (t, d, r) entries of a SegmentTimeline, in order.
  final List<(int, int, int)> timeline = [];

  _DashSet({
    required this.mimeType,
    required this.codecs,
    required this.bandwidth,
    required this.representationId,
  });

  /// The presentation time of the [number]-th media segment.
  int? timeOf(int number) {
    if (timeline.isEmpty) return null;
    var index = 0;
    var t = timeline.first.$1;
    for (final entry in timeline) {
      final repeats = entry.$3 + 1;
      if (number - startNumber < index + repeats) return t;
      t += entry.$2 * repeats;
      index += repeats;
    }
    return null;
  }
}

bool _isDecodable(String? codecs) {
  if (codecs == null) return true;
  final c = codecs.toLowerCase();
  return c.startsWith('flac') || c.startsWith('mp4a') || c.startsWith('aac');
}

/// Every Representation in one AdaptationSet, as a parsed set each.
///
/// A set's `BaseURL`, `SegmentTemplate` and `ContentProtection` are inherited
/// Period -> AdaptationSet -> Representation, so each representation is
/// parsed with its own block as the deepest source.
List<_DashSet> _parseSets(String block, String mpd) {
  final open = RegExp('<AdaptationSet\\b[^>]*>').firstMatch(block);
  if (open == null) return const [];
  final openTag = open.group(0)!;
  final mimeType = _attr(openTag, 'mimeType');

  final reps = RegExp('<Representation\\b[^>]*>').allMatches(block).toList();
  // A set without a Representation tag still carries its template.
  final ranges = reps.isEmpty
      ? [(null, block)]
      : [
          for (var i = 0; i < reps.length; i++)
            (
              reps[i].group(0),
              block.substring(
                reps[i].start,
                i + 1 < reps.length ? reps[i + 1].start : block.length,
              ),
            ),
        ];

  final sets = <_DashSet>[];
  for (final (repTag, repBlock) in ranges) {
    final tag = repTag ?? '';
    final set = _DashSet(
      mimeType: mimeType,
      codecs: _attr(tag, 'codecs') ?? _attr(openTag, 'codecs'),
      bandwidth: int.tryParse(_attr(tag, 'bandwidth') ?? ''),
      representationId: _attr(tag, 'id'),
    );

    final periodTag = RegExp('<Period\\b[^>]*>').firstMatch(mpd)?.group(0) ?? '';

    // BaseURL: the deepest one wins.
    for (final source in [periodTag, openTag, tag, repBlock]) {
      final base = RegExp('<BaseURL[^>]*>([^<]*)</BaseURL>').firstMatch(source);
      if (base != null) set.baseUrl = base.group(1)!.trim();
    }

    // The template may sit on the AdaptationSet or on the Representation,
    // so the set block is searched as a whole, the rep block last.
    for (final source in [openTag, block, repBlock]) {
      final template = RegExp('<SegmentTemplate\\b[^>]*>').firstMatch(source);
      if (template == null) continue;
      final tTag = template.group(0)!;
      set.initTemplate = _attr(tTag, 'initialization') ?? set.initTemplate;
      set.mediaTemplate = _attr(tTag, 'media') ?? set.mediaTemplate;
      final start = int.tryParse(_attr(tTag, 'startNumber') ?? '');
      if (start != null) set.startNumber = start;
      set.duration = int.tryParse(_attr(tTag, 'duration') ?? '') ?? set.duration;
      set.timescale =
          int.tryParse(_attr(tTag, 'timescale') ?? '') ?? set.timescale;

      final timelineTag =
          RegExp('<SegmentTimeline\\b[^>]*>(.*?)</SegmentTimeline>',
                  dotAll: true)
              .firstMatch(repBlock);
      if (timelineTag != null) {
        set.timeline.clear();
        for (final s in RegExp('<S\\b[^>]*>').allMatches(timelineTag.group(1)!)) {
          final sTag = s.group(0)!;
          final t = int.tryParse(_attr(sTag, 't') ?? '');
          final d = int.tryParse(_attr(sTag, 'd') ?? '') ?? 0;
          final r = int.tryParse(_attr(sTag, 'r') ?? '') ?? 0;
          set.timeline.add((t ?? 0, d, r));
        }
      }
    }

    // Segment count: timeline entries (each @r repeats) or duration-based.
    final mpdTag = RegExp('<MPD\\b[^>]*>').firstMatch(mpd)?.group(0) ?? '';
    final total = _parseDurationMs(_attr(mpdTag, 'mediaPresentationDuration'));
    set.mediaPresentationDurationMs = total;
    if (set.timeline.isNotEmpty) {
      set.segmentCount = set.timeline.fold(0, (sum, e) => sum + e.$3 + 1);
    } else if (set.duration != null && total != null && set.duration! > 0) {
      // @duration is in timescale ticks, not milliseconds.
      final segmentMs = set.duration! * 1000 / set.timescale;
      set.segmentCount = (total / segmentMs).ceil();
    }

    if (set.mediaTemplate != null) sets.add(set);
  }
  return sets;
}

String _expandTemplate(
  String template,
  _DashSet set, {
  int? number,
  int? time,
}) {
  var out = template;
  out = out.replaceAllMapped(
    RegExp(r'\$RepresentationID\$'),
    (_) => set.representationId ?? '',
  );
  out = out.replaceAllMapped(
    RegExp(r'\$Bandwidth\$'),
    (_) => '${set.bandwidth ?? 0}',
  );
  out = out.replaceAllMapped(
    RegExp(r'\$Time(\%0(\d+)d)?\$'),
    (m) => _formatNumber(time ?? 0, int.tryParse(m.group(2) ?? '')),
  );
  out = out.replaceAllMapped(
    RegExp(r'\$Number(\%0(\d+)d)?\$'),
    (m) => _formatNumber(number ?? set.startNumber, int.tryParse(m.group(2) ?? '')),
  );
  return out;
}

String _formatNumber(int value, int? width) {
  final s = '$value';
  if (width == null || s.length >= width) return s;
  return s.padLeft(width, '0');
}

/// Reads an attribute value from one element's opening tag.
String? _attr(String tag, String name) {
  final match = RegExp('$name\\s*=\\s*"([^"]*)"').firstMatch(tag) ??
      RegExp("$name\\s*=\\s*'([^']*)'").firstMatch(tag);
  return match?.group(1);
}

/// ISO 8601 duration (`PT0H4M12.000S`) to milliseconds.
int? _parseDurationMs(String? value) {
  if (value == null) return null;
  final match = RegExp(
    r'P(?:(\d+)D)?T?(?:(\d+)H)?(?:(\d+)M)?(?:([\d.]+)S)?',
  ).firstMatch(value);
  if (match == null) return null;
  final d = int.tryParse(match.group(1) ?? '') ?? 0;
  final h = int.tryParse(match.group(2) ?? '') ?? 0;
  final m = int.tryParse(match.group(3) ?? '') ?? 0;
  final s = double.tryParse(match.group(4) ?? '') ?? 0;
  return ((d * 24 + h) * 60 + m) * 60000 + (s * 1000).round();
}

// ---------------------------------------------------------------------------
// URL validation
// ---------------------------------------------------------------------------

Map<String, dynamic>? _tryJson(String text) {
  if (!text.startsWith('{') && !text.startsWith('[')) return null;
  try {
    final value = jsonDecode(text);
    return value is Map<String, dynamic> ? value : null;
  } catch (_) {
    return null;
  }
}

bool _looksLikeUrl(String text) =>
    text.startsWith('http://') || text.startsWith('https://');

/// The instance origin (`scheme://host[:port]`) used as the proxy prefix.
String? _origin(Uri base) {
  if (!base.hasScheme || base.host.isEmpty) return null;
  final port = base.hasPort ? ':${base.port}' : '';
  return '${base.scheme}://${base.host}$port';
}

/// Accepts only a safe URL: `https`, or `http` for the instance's own host,
/// and never a loopback, link-local or private address literal.
Uri _checkedUri(String raw, Uri instanceBase) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    throw TidalManifestError('the manifest contains an invalid URL: $raw');
  }
  final scheme = uri.scheme.toLowerCase();
  final cleartextAllowed =
      scheme == 'http' && uri.host == instanceBase.host;
  if (scheme != 'https' && !cleartextAllowed) {
    throw TidalManifestError(
      'the manifest contains a refused URL scheme ($scheme): $raw',
    );
  }
  if (_isUnsafeHost(uri.host)) {
    throw TidalManifestError(
      'the manifest points at a private address: $raw',
    );
  }
  return uri;
}

/// Loopback, link-local, unspecified and private address literals.
///
/// A hostname is allowed: the check is about a literal that aims the player
/// at the machine it runs on or the local network, which a hostile instance
/// controls.
bool _isUnsafeHost(String host) {
  final lower = host.toLowerCase();
  if (lower == 'localhost' || lower == '::1' || lower == '[::1]') return true;

  final bare = lower.replaceAll(RegExp(r'^\[|\]$'), '');
  final v4 = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$').firstMatch(bare);
  if (v4 != null) {
    final a = int.parse(v4.group(1)!);
    final b = int.parse(v4.group(2)!);
    if (a == 0 || a == 10 || a == 127) return true;
    if (a == 169 && b == 254) return true; // link-local
    if (a == 172 && b >= 16 && b <= 31) return true;
    if (a == 192 && b == 168) return true;
    if (a == 100 && b >= 64 && b <= 127) return true; // CGNAT
    return false;
  }
  if (bare.contains(':')) {
    // IPv6: loopback, unique-local (fc00::/7), link-local (fe80::/10).
    if (bare == '::1') return true;
    final first = bare.split(':').first;
    if (RegExp(r'^f[cd]').hasMatch(first)) return true;
    if (RegExp(r'^fe[89ab]').hasMatch(first)) return true;
  }
  return false;
}

/// Exposed for the settings UI: whether a user-typed instance is acceptable.
bool isUsableInstance(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  return !_isUnsafeHost(uri.host);
}

/// For tests: whether [host] is an address the parser refuses.
bool isPrivateHost(String host) => _isUnsafeHost(host);
