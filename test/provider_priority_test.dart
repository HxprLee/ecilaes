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

//! The priority resolver: an unmatched provider is skipped, the order comes
//! from the audio-priority setting (not the catalog toggle), and a `mono:`
//! id is never sent to the YouTube stream service.

import 'package:ecilaes/models/song.dart';
import 'package:ecilaes/models/song_extensions.dart';
import 'package:ecilaes/services/provider_priority_service.dart';
import 'package:ecilaes/services/tidal_match_service.dart';
import 'package:ecilaes/signals/settings_signal.dart';
import 'package:flutter_test/flutter_test.dart';

class _MatchStub implements TidalMatchService {
  _MatchStub(this.result);

  final TidalResolution? result;

  @override
  Future<TidalResolution?> resolve(
    String id, {
    required String title,
    required String artist,
    required int durationMs,
    Duration budget = const Duration(seconds: 2),
    bool manual = false,
    Set<String> excludeTidalIds = const {},
  }) async =>
      result;

  @override
  TidalMatch? get(String id, {DateTime? now}) => null;

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

TidalResolution _confirmed(String tidalId) => TidalResolution(
      TidalMatch(
        tidalId: tidalId,
        verdict: TidalVerdict.confirmed,
        score: 0.95,
        title: 'Song',
        artist: 'Artist',
        durationMs: 200000,
        resolvedAt: DateTime.now(),
        expiresAt: null,
      ),
    );

void main() {
  setUp(() {
    settingsSignal.providerPriorityStream.value = [
      SongSource.youtubeMusic,
      SongSource.monochrome,
    ];
    settingsSignal.providerPriorityDownload.value = [
      SongSource.youtubeMusic,
      SongSource.monochrome,
    ];
  });

  test('unmatched Monochrome is skipped, YouTube still resolves', () async {
    final service = ProviderPriorityService(matchService: _MatchStub(null));
    final assets = await service.resolveStreaming(
      'yt:abc',
      'Song',
      'Artist',
      200000,
    );
    expect(assets, [AudioAssetRef(SongSource.youtubeMusic, 'abc')]);
  });

  test('a matched Monochrome adds a mono: asset in priority order', () async {
    final service =
        ProviderPriorityService(matchService: _MatchStub(_confirmed('x:42')));
    final assets = await service.resolveStreaming(
      'yt:abc',
      'Song',
      'Artist',
      200000,
    );
    expect(assets, [
      AudioAssetRef(SongSource.youtubeMusic, 'abc'),
      AudioAssetRef(SongSource.monochrome, 'x:42'),
    ]);
    expect(assets.last.path, 'mono:x:42');
  });

  test('a reversed priority list reverses the assets', () async {
    settingsSignal.providerPriorityStream.value = [
      SongSource.monochrome,
      SongSource.youtubeMusic,
    ];
    final service =
        ProviderPriorityService(matchService: _MatchStub(_confirmed('x:7')));
    final assets = await service.resolveStreaming(
      'yt:abc',
      'Song',
      'Artist',
      200000,
    );
    expect(assets.map((a) => a.path), ['mono:x:7', 'yt:abc']);
  });

  test('a rejected verdict is never returned as an asset', () async {
    final service = ProviderPriorityService(
      matchService: _MatchStub(TidalResolution(TidalMatch(
        tidalId: 'x:99',
        verdict: TidalVerdict.rejected,
        score: 0.1,
        title: 'Song',
        artist: 'Artist',
        durationMs: 200000,
        resolvedAt: DateTime.now(),
        expiresAt: null,
      ))),
    );
    final assets = await service.resolveStreaming(
      'yt:abc',
      'Song',
      'Artist',
      200000,
    );
    expect(assets, [AudioAssetRef(SongSource.youtubeMusic, 'abc')]);
  });

  test('a mono: id is never handed to the YouTube stream service', () async {
    final service = ProviderPriorityService(matchService: _MatchStub(null));
    final assets = await service.resolveStreaming(
      'mono:x:42',
      'Song',
      'Artist',
      0,
    );
    expect(assets, isEmpty);
  });

  test('the download intent reads the download order', () async {
    settingsSignal.providerPriorityDownload.value = [SongSource.monochrome];
    final service =
        ProviderPriorityService(matchService: _MatchStub(_confirmed('x:11')));
    final asset = await service.firstForDownload(
      'yt:abc',
      'Song',
      'Artist',
      200000,
    );
    expect(asset, AudioAssetRef(SongSource.monochrome, 'x:11'));
  });

  test('the priority lists are ordered copies, not live views', () {
    final service = ProviderPriorityService(matchService: _MatchStub(null));
    final order = service.order(AudioIntent.stream);
    order.clear();
    expect(service.order(AudioIntent.stream), [
      SongSource.youtubeMusic,
      SongSource.monochrome,
    ]);
  });

  test('firstForDownload excludes skipped providers', () async {
    settingsSignal.providerPriorityDownload.value = [
      SongSource.monochrome,
      SongSource.youtubeMusic,
    ];
    final service =
        ProviderPriorityService(matchService: _MatchStub(_confirmed('x:11')));
    final asset = await service.firstForDownload(
      'yt:abc',
      'Song',
      'Artist',
      200000,
      exclude: const {SongSource.monochrome},
    );
    expect(asset, AudioAssetRef(SongSource.youtubeMusic, 'abc'));
  });

  test('firstForPreCache follows streaming priority and respects exclude',
      () async {
    settingsSignal.providerPriorityStream.value = [
      SongSource.monochrome,
      SongSource.youtubeMusic,
    ];
    settingsSignal.providerPriorityDownload.value = [
      SongSource.youtubeMusic,
      SongSource.monochrome,
    ];
    final service =
        ProviderPriorityService(matchService: _MatchStub(_confirmed('x:55')));
    final top = await service.firstForPreCache(
      'yt:abc',
      'Song',
      'Artist',
      200000,
    );
    expect(top, AudioAssetRef(SongSource.monochrome, 'x:55'));

    final fallback = await service.firstForPreCache(
      'yt:abc',
      'Song',
      'Artist',
      200000,
      exclude: const {SongSource.monochrome},
    );
    expect(fallback, AudioAssetRef(SongSource.youtubeMusic, 'abc'));
  });
}
