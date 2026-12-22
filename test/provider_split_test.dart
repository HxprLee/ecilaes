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

//! The identity/capability split: a source can serve audio without having a
//! catalog, and a path's scheme names which of the two it is.

import 'dart:io';

import 'package:ecilaes/models/song.dart';
import 'package:ecilaes/models/song_extensions.dart';
import 'package:ecilaes/services/streaming/provider_registry.dart';
import 'package:flutter_test/flutter_test.dart';

/// A stream service that does nothing; the registry only keys on it.
class _NoopStreamService implements StreamingStreamService {
  @override
  SongSource get source => SongSource.monochrome;

  @override
  String? get lastStreamMimeType => null;

  @override
  int? get lastStreamBitrateKbps => null;

  @override
  Future<File?> downloadAudioToFile(String id, String outputPath) async => null;

  @override
  Future<ProgressiveStream?> openStream(String id, {String cachePath = ''}) async =>
      null;
}

void main() {
  test('registerAudio gives a catalog-less source an audio path only', () {
    final registry = ProviderRegistry();
    registry.registerAudio(SongSource.monochrome, _NoopStreamService());

    // Not a catalog provider: no tab, no search cache.
    expect(registry.has(SongSource.monochrome), isFalse);
    // But it can serve bytes.
    expect(registry.canServeAudio(SongSource.monochrome), isTrue);
    // And the catalog enumeration stays empty.
    expect(registry.sources, isEmpty);
    expect(registry.audioSources, [SongSource.monochrome]);
    // displayName answers without throwing through datasource().
    expect(registry.displayName(SongSource.monochrome), 'Monochrome');
  });

  test('catalogOf drops audio-only sources', () {
    final registry = ProviderRegistry();
    registry.registerAudio(SongSource.monochrome, _NoopStreamService());

    // Monochrome has no catalog, so it never survives the filter; an
    // unregistered source is dropped for the same reason.
    expect(registry.catalogOf([SongSource.monochrome]), isEmpty);
    expect(registry.catalogOf([SongSource.youtubeMusic]), isEmpty);
  });

  test('a path scheme decides the source and the id', () {
    expect('yt:dQw4w9WgXcQ'.streamingSource, SongSource.youtubeMusic);
    expect('mono:123456'.streamingSource, SongSource.monochrome);
    expect('/home/lee/song.flac'.streamingSource, isNull);

    expect('yt:dQw4w9WgXcQ'.streamingId, 'dQw4w9WgXcQ');
    // Splits on the first ':' only.
    expect('mono:123456'.streamingId, '123456');
    expect('/home/lee/song.flac'.streamingId, '/home/lee/song.flac');

    expect('yt:dQw4w9WgXcQ'.isStreaming, isTrue);
    expect('mono:123456'.isStreaming, isTrue);
    expect('/home/lee/song.flac'.isStreaming, isFalse);
    expect('mono:123456'.isYt, isFalse);
  });

  test('AudioAssetRef round-trips both schemes', () {
    final yt = AudioAssetRef.fromPath('yt:dQw4w9WgXcQ')!;
    expect(yt.source, SongSource.youtubeMusic);
    expect(yt.providerId, 'dQw4w9WgXcQ');
    expect(yt.path, 'yt:dQw4w9WgXcQ');

    final mono = AudioAssetRef.fromPath('mono:42')!;
    expect(mono.source, SongSource.monochrome);
    expect(mono.providerId, '42');
    expect(mono.scheme, 'mono');
    expect(mono.path, 'mono:42');

    expect(AudioAssetRef.fromPath('/tmp/x.flac'), isNull);
    expect(AudioAssetRef.fromPath('sc:1'), isNull);
  });
}
