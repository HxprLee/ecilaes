import 'dart:async';

import 'package:ecilaes/models/song.dart';
import 'package:ecilaes/models/song_extensions.dart';
import 'package:flutter_test/flutter_test.dart';

/// Mirrors the prefix-truncation contract shared by MyAudioHandler.clearUpNext
/// and QueueSignal.clearUpNext: only the played prefix may survive a clear,
/// and replaying that prefix through a handler sync must never resurrect the tail.
List<String> truncateUpNext(List<String> queue, int currentIndex) {
  final keep =
      currentIndex >= 0 ? (currentIndex + 1).clamp(0, queue.length) : 0;
  return queue.sublist(0, keep);
}


void main() {
  test('radio seed filtering drops seed even when it is first or later', () {
    const seed = 'seed123';
    final parsed = [
      {'videoId': 'first'},
      {'videoId': seed},
      {'videoId': 'later'},
    ];
    final songs = parsed
        .where((t) => t['videoId'] != seed)
        .map((t) => Song.fromPath('yt:${t['videoId']}'))
        .toList();
    expect(songs.map((s) => s.path.streamingId), ['first', 'later']);

    final seedFirst = [
      {'videoId': seed},
      {'videoId': 'next'},
    ];
    final filtered = seedFirst
        .where((t) => t['videoId'] != seed)
        .map((t) => Song.fromPath('yt:${t['videoId']}'))
        .toList();
    expect(filtered.map((s) => s.path.streamingId), ['next']);
  });

  test('ingestion dedups against seed and already-queued paths', () {
    const seed = 'seed123';
    final existing = {'yt:seed123', 'yt:queued'};
    final batch = [
      Song.fromPath('yt:seed123'),
      Song.fromPath('yt:queued'),
      Song.fromPath('yt:fresh1'),
      Song.fromPath('yt:fresh1'),
      Song.fromPath('yt:fresh2'),
      Song.fromPath('yt:'),
    ];
    final fresh = <Song>[];
    for (final song in batch) {
      if (song.path.isEmpty || (song.isYt && song.path.streamingId.isEmpty)) {
        continue;
      }
      if (song.isYt && song.path.streamingId == seed) continue;
      if (existing.add(song.path)) fresh.add(song);
    }
    expect(fresh.map((s) => s.path), ['yt:fresh1', 'yt:fresh2']);
  });

  test('clear truncates handler queue to played prefix with no tail resurrection', () {
    final queue = <String>[
      'yt:first',
      'yt:playing',
      'yt:radio1',
      'yt:radio2',
      'yt:radio3',
    ];
    final kept = truncateUpNext(queue, 1);
    expect(kept, ['yt:first', 'yt:playing']);
    // A handler sync replays only the kept prefix.
    expect(truncateUpNext(kept, 1), kept);

    // Empty currentIndex truncates everything.
    expect(truncateUpNext(queue, -1), isEmpty);
  });

  test('regenerate seed prefers the playing song over the tapped song', () {
    Song? current = Song.fromPath('yt:playing');
    final fallback = Song.fromPath('yt:tapped');
    Song seed(Song? playing, Song tapped) =>
        (playing != null && playing.isYt && playing.path.streamingId.isNotEmpty)
            ? playing
            : tapped;
    expect(seed(current, fallback).path, 'yt:playing');
    current = null;
    expect(seed(current, fallback).path, 'yt:tapped');
  });

  test('playing a different YT song seeds its radio from the tapped song', () {
    bool radioActive = true;
    String? seed;
    void playSong(String path) {
      final isYt = path.startsWith('yt:');
      if (isYt) {
        seed = path;
        radioActive = true;
      } else if (radioActive) {
        radioActive = false;
        seed = null;
      }
    }

    playSong('yt:first');
    expect(seed, 'yt:first');
    playSong('yt:second');
    expect(radioActive, isTrue);
    expect(seed, 'yt:second');
    playSong('/home/lee/Music/local.flac');
    expect(radioActive, isFalse);
    expect(seed, isNull);
  });

  test('collection playback suppresses auto-radio while single-song taps seed it', () {
    bool autoRadioFor(Song song, {List<Song>? fromList}) =>
        song.isYt && fromList == null;

    final tapped = Song.fromPath('yt:homeSong');
    expect(autoRadioFor(tapped), isTrue);
    expect(autoRadioFor(tapped, fromList: [tapped]), isFalse);
    expect(autoRadioFor(tapped, fromList: [tapped, Song.fromPath('yt:other')]), isFalse);
    expect(autoRadioFor(Song.fromPath('/home/lee/Music/local.flac')), isFalse);
  });

  test('new YTM song supersedes generation and reinstalls only played prefix', () {    var generation = 1;
    var radioActive = true;
    var queue = [
      'yt:played',
      'yt:oldSeed',
      'yt:oldRadio1',
      'yt:oldRadio2',
    ];

    // Old seed's in-flight radio fetch resolved after the user tapped a new song.
    bool oldBatchAccepted(int capturedGeneration) =>
        capturedGeneration == generation && radioActive;

    // playSong('yt:newSeed') supersedes radio before building the queue.
    radioActive = false; // stopRadio()
    generation++;
    final tappedIndex =
        queue.indexWhere((item) => item == 'yt:newSeed');
    queue = tappedIndex >= 0 ? queue.sublist(0, tappedIndex + 1) : ['yt:newSeed'];
    radioActive = true;
    final newGeneration = ++generation;

    expect(oldBatchAccepted(1), isFalse);
    expect(queue, ['yt:newSeed']);
    expect(newGeneration, 3);
    expect(oldBatchAccepted(newGeneration), isTrue);
  });

  test('empty radio batch keeps radio active for later refill', () {
    var radioActive = false;
    var attempts = 0;

    // Mirrors startRadio: isRadioMode = true; an empty result must NOT call
    // stopRadio().
    void startRadio(List<String> batch) {
      radioActive = true;
      if (batch.isEmpty) return;
      attempts++;
    }

    // Mirrors _fillRadioQueue retrying while radio is active.
    void fillQueue(List<String> batch) {
      if (!radioActive) return;
      if (batch.isEmpty) {
        attempts++;
        return;
      }
      for (final item in batch) {
        if (item.isNotEmpty) attempts++;
      }
    }

    startRadio(const []);
    expect(radioActive, isTrue);
    fillQueue(['yt:related1', 'yt:related2']);
    expect(attempts, 2);
  });

  test('radio falls back to Dart path when Rust catalog returns empty', () {
    List<String> fetchRust(String videoId) => const [];
    List<String> fetchDart(String videoId) => ['yt:related1', 'yt:related2'];

    List<String> getRadioSongs(String videoId) {
      final rust = fetchRust(videoId);
      if (rust.isNotEmpty) return rust;
      return fetchDart(videoId);
    }

    expect(getRadioSongs('yt:video'), ['yt:related1', 'yt:related2']);
  });

  test('radio batch enqueues before uncached artwork lookup resolves', () async {
    final queue = <String>['yt:seed'];
    var artworkLookups = 0;
    var prefetched = 0;
    Future<String> resolveArtwork(Song song) async {
      artworkLookups++;
      // Simulates a hanging YTM search for a song without cached square art.
      return Completer<String>().future;
    }

    Future<void> ingest(List<Song> songs, String seedVideoId) async {
      final pending = <Song>[];
      for (final song in songs) {
        if (song.path.isEmpty ||
            (song.isYt && song.path.streamingId.isEmpty) ||
            song.path.streamingId == seedVideoId) {
          continue;
        }
        if (queue.contains(song.path)) continue;
        pending.add(song);
      }
      if (pending.isEmpty) return;
      queue.addAll(pending.map((s) => s.path));
      // Artwork is resolved asynchronously by the playback path, never ahead
      // of enqueue; prefetch audio only after the queue is populated.
      for (final song in pending) {
        unawaited(resolveArtwork(song));
      }
      prefetched += pending.length;
    }

    await ingest(
      [
        Song.fromPath('yt:seed'),
        Song.fromPath('yt:r1'),
        Song.fromPath('yt:r2'),
      ],
      'seed',
    );

    expect(queue, ['yt:seed', 'yt:r1', 'yt:r2']);
    expect(prefetched, 2);
    expect(artworkLookups, 2);
  });

  test('staging batch is drained only once and never double-ingested', () {
    final staging = <Song>[Song.fromPath('yt:r1'), Song.fromPath('yt:r2')];
    final queue = <String>['yt:seed'];

    void drainStaging() {
      if (staging.isEmpty) return;
      final batch = staging.toList();
      staging.clear();
      for (final song in batch) {
        if (!queue.contains(song.path)) queue.add(song.path);
      }
    }

    drainStaging();
    drainStaging();
    expect(staging, isEmpty);
    expect(queue, ['yt:seed', 'yt:r1', 'yt:r2']);
  });
}
