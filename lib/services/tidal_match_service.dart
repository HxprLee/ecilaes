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
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:romanize/romanize.dart';

import '../signals/settings_signal.dart';
import 'streaming/providers/monochrome/hifi_client.dart';

/// A persisted verdict for one YouTube song.
enum TidalVerdict { confirmed, candidate, rejected }

/// One entry of `ecilaes_match_index.json`.
class TidalMatch {
  /// An opaque Conductor id (`x:...`), or '' when the song was rejected.
  final String tidalId;
  final TidalVerdict verdict;
  final double score;
  final String title;
  final String artist;
  final int durationMs;
  final DateTime resolvedAt;
  final DateTime? expiresAt;
  final String? downloadedPath;
  final bool manual;

  const TidalMatch({
    required this.tidalId,
    required this.verdict,
    required this.score,
    required this.title,
    required this.artist,
    required this.durationMs,
    required this.resolvedAt,
    required this.expiresAt,
    this.downloadedPath,
    this.manual = false,
  });

  bool isExpiredAt(DateTime now) =>
      expiresAt != null && !now.isBefore(expiresAt!);

  Map<String, dynamic> toJson() => {
        'tidalId': tidalId,
        'verdict': verdict.name,
        'score': score,
        'title': title,
        'artist': artist,
        'durationMs': durationMs,
        'resolvedAt': resolvedAt.toIso8601String(),
        'expiresAt': expiresAt?.toIso8601String(),
        'downloadedPath': downloadedPath,
        'manual': manual,
      };

  factory TidalMatch.fromJson(Map<String, dynamic> json) => TidalMatch(
        tidalId: _asId(json['tidalId']),
        verdict: TidalVerdict.values.firstWhere(
          (v) => v.name == json['verdict'],
          orElse: () => TidalVerdict.rejected,
        ),
        score: (json['score'] as num?)?.toDouble() ?? 0,
        title: (json['title'] as String?) ?? '',
        artist: (json['artist'] as String?) ?? '',
        durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
        resolvedAt: DateTime.tryParse(json['resolvedAt'] ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        expiresAt: DateTime.tryParse(json['expiresAt'] ?? ''),
        downloadedPath: json['downloadedPath'] as String?,
        manual: json['manual'] == true,
      );
}

String _asId(dynamic value) => value is String
    ? value
    : value is num
        ? value.toInt().toString()
        : '';

/// The Tidal id and verdict found for a YouTube song.
class TidalResolution {
  final TidalMatch match;
  final TidalQuality? quality;

  const TidalResolution(this.match, {this.quality});
}

/// A file-backed, framework-free match index.
class TidalMatchService {
  static final TidalMatchService _instance = TidalMatchService._internal();
  factory TidalMatchService() => _instance;
  TidalMatchService._internal({this.clientFactory});

  final HifiClient Function(List<String> instances)? clientFactory;
  List<String> Function()? instanceProvider;

  Future<String> Function()? _directoryProvider;

  @visibleForTesting
  static Future<TidalMatchService> withStore({
    required Future<String> Function() directory,
    required HifiClient Function(List<String>) clientFor,
  }) async {
    final service = TidalMatchService._internal(clientFactory: clientFor)
      .._directoryProvider = directory;
    await service.load();
    return service;
  }

  final Map<String, TidalMatch> _matches = {};

  Future<void> _writeTail = Future.value();
  bool _loaded = false;

  Future<String> get _filePath async {
    if (_directoryProvider != null) {
      return '${await _directoryProvider!()}/ecilaes_match_index.json';
    }
    final dir = await getApplicationSupportDirectory();
    return '${dir.path}/ecilaes_match_index.json';
  }

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final file = File(await _filePath);
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return;
      final numericId = RegExp(r'^\d+$');
      var migrated = false;
      for (final entry in decoded.entries) {
        final value = entry.value;
        if (value is! Map<String, dynamic>) continue;
        var match = TidalMatch.fromJson(value.cast<String, dynamic>());
        // Numeric ids belong to the retired legacy proxy. Expire the match
        // so streaming forces a fresh Conductor lookup while localTwinFor()
        // can still serve any existing downloaded twin.
        final isLegacyNumeric =
            value['tidalId'] is num || numericId.hasMatch(match.tidalId);
        if (isLegacyNumeric && match.tidalId.isNotEmpty) {
          match = TidalMatch(
            tidalId: match.tidalId,
            verdict: match.verdict,
            score: match.score,
            title: match.title,
            artist: match.artist,
            durationMs: match.durationMs,
            resolvedAt: match.resolvedAt,
            expiresAt: DateTime.fromMillisecondsSinceEpoch(0),
            downloadedPath: match.downloadedPath,
            manual: match.manual,
          );
          migrated = true;
        }
        _matches[entry.key] = match;
      }
      if (migrated) await _persist();
    } catch (e) {
      debugPrint('TidalMatchService: could not load the index: $e');
    }
  }

  @visibleForTesting
  void seed(Map<String, TidalMatch> matches) {
    _matches
      ..clear()
      ..addAll(matches);
  }

  TidalMatch? get(String id, {DateTime? now}) {
    final match = _matches[id];
    if (match == null) return null;
    if (match.isExpiredAt(now ?? DateTime.now())) return null;
    return match;
  }

  TidalMatch? operator [](String id) => get(id);

  Future<String?> localTwinFor(String id) async {
    await load();
    // Look up directly (ignoring expiry) so a downloaded twin stays playable
    // even when a legacy/stale remote tidalId has been expired for re-matching.
    final match = _matches[id];
    if (match?.downloadedPath == null) return null;
    final file = File(match!.downloadedPath!);
    if (await file.exists()) return file.path;

    _matches[id] = TidalMatch(
      tidalId: match.tidalId,
      verdict: TidalVerdict.candidate,
      score: match.score,
      title: match.title,
      artist: match.artist,
      durationMs: match.durationMs,
      resolvedAt: DateTime.now(),
      expiresAt: DateTime.now().add(const Duration(days: 1)),
      downloadedPath: null,
      manual: match.manual,
    );
    await _persist();
    return null;
  }

  /// Marks a song as temporarily unavailable on Conductor (e.g. after a 404
  /// that persisted through re-matching), preserving any local downloaded twin.
  Future<void> markUnavailable(
    String id, {
    Duration ttl = const Duration(hours: 24),
  }) async {
    await load();
    final existing = _matches[id];
    final now = DateTime.now();
    _matches[id] = TidalMatch(
      tidalId: '',
      verdict: TidalVerdict.rejected,
      score: 0,
      title: existing?.title ?? '',
      artist: existing?.artist ?? '',
      durationMs: existing?.durationMs ?? 0,
      resolvedAt: now,
      expiresAt: now.add(ttl),
      downloadedPath: existing?.downloadedPath,
      manual: false,
    );
    await _persist();
  }

  Future<void> setDownloadedPath(String id, String path) async {
    await load();
    final match = _matches[id];
    if (match == null) return;
    _matches[id] = TidalMatch(
      tidalId: match.tidalId,
      verdict: match.verdict,
      score: match.score,
      title: match.title,
      artist: match.artist,
      durationMs: match.durationMs,
      resolvedAt: match.resolvedAt,
      expiresAt: match.expiresAt,
      downloadedPath: path,
      manual: match.manual,
    );
    await _persist();
  }

  Future<void> clear(String id) async {
    await load();
    _matches.remove(id);
    await _persist();
  }

  Future<void> clearAll() async {
    await load();
    _matches.clear();
    await _persist();
  }

  final Map<String, Future<TidalResolution?>> _inFlight = {};

  Future<TidalResolution?> resolve(
    String id, {
    required String title,
    required String artist,
    required int durationMs,
    Duration budget = const Duration(seconds: 2),
    bool manual = false,
    Set<String> excludeTidalIds = const {},
  }) async {
    await load();
    final cached = get(id);
    if (!manual &&
        cached != null &&
        !excludeTidalIds.contains(cached.tidalId)) {
      return TidalResolution(cached);
    }

    if (excludeTidalIds.isNotEmpty) {
      return _search(
        id,
        title: title,
        artist: artist,
        durationMs: durationMs,
        manual: manual,
        excludeTidalIds: excludeTidalIds,
      ).timeout(budget, onTimeout: () => null);
    }

    final existing = _inFlight[id];
    if (existing != null) {
      return existing.timeout(budget, onTimeout: () => null);
    }

    final future = _search(
      id,
      title: title,
      artist: artist,
      durationMs: durationMs,
      manual: manual,
    );
    _inFlight[id] = future;
    try {
      return await future.timeout(budget, onTimeout: () => null);
    } finally {
      _inFlight.remove(id);
    }
  }

  Future<TidalResolution?> _search(
    String id, {
    required String title,
    required String artist,
    required int durationMs,
    required bool manual,
    Set<String> excludeTidalIds = const {},
  }) async {
    final existingDownloadedPath = _matches[id]?.downloadedPath;
    if (manual) _matches.remove(id);

    final instances =
        instanceProvider?.call() ?? settingsSignal.hifiInstances.value.toList();
    if (instances.isEmpty) return null;
    final client = clientFactory?.call(instances) ??
        HifiClient(
          instances: instances,
          timeout: const Duration(milliseconds: 1800),
        );

    List<TidalSearchHit> hits;
    try {
      hits = await client.search('${_leadArtist(artist)} $title'.trim());
    } on HifiException {
      // A Conductor outage is a missing match, not a fatal error: the
      // priority resolver must continue to the next provider without
      // persisting a 7-day rejection for a transient timeout.
      return null;
    }
    final now = DateTime.now();

    final gated = hits.where((hit) {
      if (excludeTidalIds.contains(hit.id)) return false;
      if (hit.durationMs == null || durationMs <= 0) return true;
      return (hit.durationMs! - durationMs).abs() <= 3000;
    });

    TidalSearchHit? best;
    var bestScore = 0.0;
    for (final hit in gated) {
      final score = matchScore(
        title: title,
        artist: artist,
        hitTitle: hit.title,
        hitArtist: hit.artist,
        durationMs: durationMs,
        hitDurationMs: hit.durationMs,
      );
      if (score > bestScore) {
        best = hit;
        bestScore = score;
      }
    }
    if (best == null) {
      if (excludeTidalIds.isNotEmpty) return null;
      _matches[id] = TidalMatch(
        tidalId: '',
        verdict: TidalVerdict.rejected,
        score: 0,
        title: title,
        artist: artist,
        durationMs: durationMs,
        resolvedAt: now,
        expiresAt: now.add(const Duration(days: 7)),
        downloadedPath: existingDownloadedPath,
        manual: manual,
      );
      await _persist();
      return null;
    }

    final verdict = bestScore >= 0.75
        ? TidalVerdict.confirmed
        : bestScore >= 0.45
            ? TidalVerdict.candidate
            : TidalVerdict.rejected;
    final match = TidalMatch(
      tidalId: best.id,
      verdict: verdict,
      score: bestScore,
      title: best.title,
      artist: best.artist,
      durationMs: best.durationMs ?? durationMs,
      resolvedAt: now,
      expiresAt: verdict == TidalVerdict.confirmed
          ? (manual ? null : now.add(const Duration(days: 30)))
          : now.add(verdict == TidalVerdict.candidate
              ? const Duration(days: 1)
              : const Duration(days: 7)),
      downloadedPath: existingDownloadedPath,
      manual: manual,
    );
    _matches[id] = match;
    await _persist();
    return TidalResolution(match);
  }

  Future<void> _persist() {
    final data = _matches.map((k, v) => MapEntry(k, v.toJson()));
    _writeTail = _writeTail.then((_) async {
      try {
        final file = File(await _filePath);
        final parent = file.parent;
        if (!await parent.exists()) await parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(jsonEncode(data));
        await tmp.rename(file.path);
      } catch (e) {
        debugPrint('TidalMatchService: could not save the index: $e');
      }
    });
    return _writeTail;
  }
}

String _leadArtist(String artist) {
  return artist.split(RegExp(r'\s*(?:,|&|feat\.?|ft\.?)\s*')).first.trim();
}

const _stopWords = <String>{
  'the', 'a', 'an', 'and', 'or', 'of', 'in', 'on', 'at', 'to', 'for',
  'with', 'feat', 'ft', 'remastered', 'version', 'live', 'edit', 'mix',
};

Set<String> _tokens(String text) => text
    .split(RegExp(r'\s+'))
    .where((t) => t.isNotEmpty && !_stopWords.contains(t))
    .toSet();

double _tokenF1(Set<String> a, Set<String> b) {
  if (a.isEmpty || b.isEmpty) return 0;
  final overlap = a.intersection(b).length;
  if (overlap == 0) return 0;
  return 2 * overlap / (a.length + b.length);
}

double _dice(String a, String b) {
  if (a == b) return 1;
  if (a.length < 2 || b.length < 2) return 0;
  final grams = <String>[];
  for (var i = 0; i < a.length - 1; i++) {
    grams.add(a.substring(i, i + 2));
  }
  final counts = <String, int>{};
  for (final g in grams) {
    counts[g] = (counts[g] ?? 0) + 1;
  }
  var overlap = 0;
  for (var i = 0; i < b.length - 1; i++) {
    final g = b.substring(i, i + 2);
    final n = counts[g] ?? 0;
    if (n > 0) {
      overlap++;
      counts[g] = n - 1;
    }
  }
  return 2 * overlap / (a.length + b.length - 2);
}

/// Normalises a title for comparison: lowercase, romanized where possible,
/// with `feat.` and bracketed suffixes removed.
String normalizeMatchText(String raw) {
  var text = raw.toLowerCase().trim();
  try {
    final romanized = TextRomanizer.romanize(text);
    if (romanized.isNotEmpty) text = romanized.toLowerCase();
  } catch (_) {
    // A romanizer miss is not a match failure: the raw text still compares.
  }
  text = text.replaceAll(RegExp(r'\(feat[^)]*\)|\[feat[^\]]*\]'), ' ');
  text = text.replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), ' ');
  return text.replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// Scores a candidate 0..1 using token F1 and bigram Dice, with the lead
/// artist counted twice: Mochy's approach avoids matching a title against a
/// featured artist's catalog entry.
double matchScore({
  required String title,
  required String artist,
  required String hitTitle,
  required String hitArtist,
  required int durationMs,
  int? hitDurationMs,
}) {
  final a = normalizeMatchText(title);
  final b = normalizeMatchText(hitTitle);
  if (a.isEmpty || b.isEmpty) return 0;
  final at = _tokens(a);
  final bt = _tokens(b);
  final titleScore = a == b
      ? 1.0
      : (at.isNotEmpty && bt.isNotEmpty && (at.containsAll(bt) || bt.containsAll(at)))
          ? 0.9
          : (_tokenF1(at, bt) + _dice(a, b)) / 2;

  final ar = normalizeMatchText(_leadArtist(artist));
  final br = normalizeMatchText(hitArtist);
  final artistScore = ar.isEmpty || br.isEmpty
      ? 0.5
      : (ar == br || br.contains(ar) || ar.contains(br))
          ? 1.0
          : (_tokenF1(_tokens(ar), _tokens(br)) + _dice(ar, br)) / 2;

  var score = titleScore * 0.6 + artistScore * 0.4;
  if (titleScore < 0.7) score = score.clamp(0.0, 0.44);
  if (artistScore < 0.6) score = score.clamp(0.0, 0.44);

  if (hitDurationMs != null && durationMs > 0) {
    final delta = (hitDurationMs - durationMs).abs();
    if (delta > 3000) return 0;
    score -= (delta / 3000) * 0.05;
  }
  return score.clamp(0.0, 1.0);
}

final tidalMatchService = TidalMatchService();
