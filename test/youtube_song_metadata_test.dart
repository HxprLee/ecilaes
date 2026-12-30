import 'dart:convert';

import 'package:ecilaes/models/song.dart';
import 'package:ecilaes/signals/audio_signal.dart';
import 'package:ecilaes/signals/queue_signal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('queue resolution retains supplied YouTube metadata over stale cache', () {
    final previous = audioSignal.ytRadioSongs.value.toList();
    addTearDown(() => audioSignal.ytRadioSongs.value = previous);
    const path = 'yt:metadata-test';
    final song = Song(
      path: path,
      title: 'Song title',
      artist: 'Song artist',
      thumbnailUrl: 'https://example.com/cover.jpg',
      duration: const Duration(minutes: 3),
    );

    audioSignal.ytRadioSongs.value = [];
    audioSignal.cacheRadioSongs([song]);

    void expectMetadata() {
      final queue = [path].map(audioSignal.resolveSong).toList();
      expect(queue.single.title, song.title);
      expect(queue.single.artist, song.artist);
      expect(queue.single.thumbnailUrl, song.thumbnailUrl);
      expect(queue.single.duration, song.duration);
      final persisted = jsonDecode(queueSignal.service.getYtSongJson(path)!);
      expect(persisted['title'], song.title);
      expect(persisted['artist'], song.artist);
      expect(persisted['thumbnailUrl'], song.thumbnailUrl);
      expect(audioSignal.ytRadioSongs.value, hasLength(1));
    }

    expectMetadata();
    audioSignal.cacheRadioSongs([Song.fromPath(path)]);
    audioSignal.cacheRadioSongs([song]);
    expectMetadata();
  });

  test('radio cache does not overwrite existing artwork with a null URL', () {
    final previous = audioSignal.ytRadioSongs.value.toList();
    addTearDown(() => audioSignal.ytRadioSongs.value = previous);
    const path = 'yt:artwork-merge-test';
    audioSignal.ytRadioSongs.value = [];
    audioSignal.cacheRadioSongs([
      Song(
        path: path,
        title: 'Good',
        thumbnailUrl: 'https://example.com/cover.jpg',
      ),
    ]);
    audioSignal.cacheRadioSongs([
      Song(path: path, title: 'Good', hasAlbumArt: false),
    ]);
    expect(audioSignal.ytRadioSongs.value.single.thumbnailUrl,
        'https://example.com/cover.jpg');
    expect(audioSignal.ytRadioSongs.value.single.hasAlbumArt, isTrue);
    final persisted = jsonDecode(queueSignal.service.getYtSongJson(path)!);
    expect(persisted['thumbnailUrl'], 'https://example.com/cover.jpg');
  });
}
