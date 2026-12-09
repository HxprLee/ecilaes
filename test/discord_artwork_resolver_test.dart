import 'package:ecilaes/models/song.dart';
import 'package:ecilaes/services/discord_artwork_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final faerie = Song(
    path: '/music/Geoxor/Faerie.flac',
    title: 'Faerie',
    artist: 'Geoxor',
    album: 'Geoxor',
  );
  final funkyWorld = Song(
    path: '/music/Geoxor/Funky World.flac',
    title: 'Funky World',
    artist: 'Geoxor',
    album: 'Geoxor',
  );

  test('concurrent resolves for one song share a single lookup', () async {
    var lookups = 0;
    final resolver = DiscordArtworkResolver.withResolvers(
      localArtwork: (song) async {
        lookups++;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        return 'https://cdn.example/${song.title}.jpg';
      },
      streamingArtwork: (_) => null,
    );

    final results = await Future.wait([
      resolver.resolve(faerie),
      resolver.resolve(faerie),
      resolver.resolve(faerie),
    ]);

    expect(lookups, 1);
    expect(results, everyElement('https://cdn.example/Faerie.jpg'));
    expect(resolver.isResolved(faerie), isTrue);
    expect(resolver.artworkFor(faerie), 'https://cdn.example/Faerie.jpg');
  });

  test('different tracks on the same album resolve separately', () async {
    final looked = <String>[];
    final resolver = DiscordArtworkResolver.withResolvers(
      localArtwork: (song) async {
        looked.add(song.title);
        return 'https://cdn.example/${song.title}.jpg';
      },
      streamingArtwork: (_) => null,
    );

    await resolver.resolve(faerie);
    await resolver.resolve(funkyWorld);

    expect(looked, ['Faerie', 'Funky World']);
    expect(resolver.artworkFor(faerie), 'https://cdn.example/Faerie.jpg');
    expect(
      resolver.artworkFor(funkyWorld),
      'https://cdn.example/Funky World.jpg',
    );
  });

  test('a miss is cached until its TTL expires', () async {
    var lookups = 0;
    final resolver = DiscordArtworkResolver.withResolvers(
      localArtwork: (_) async {
        lookups++;
        return null;
      },
      streamingArtwork: (_) => null,
      negativeTtl: const Duration(milliseconds: 40),
    );

    expect(resolver.isResolved(faerie), isFalse);
    expect(await resolver.resolve(faerie), isNull);
    expect(resolver.isResolved(faerie), isTrue);

    expect(await resolver.resolve(faerie), isNull);
    expect(lookups, 1);

    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(resolver.isResolved(faerie), isFalse);
    expect(await resolver.resolve(faerie), isNull);
    expect(lookups, 2);
  });

  test(
    'streaming artwork answers synchronously and skips local lookup',
    () async {
      var localLookups = 0;
      final resolver = DiscordArtworkResolver.withResolvers(
        localArtwork: (_) async {
          localLookups++;
          return null;
        },
        streamingArtwork: (song) =>
            'https://i.ytimg.com/vi/${song.streamingId}/hqdefault.jpg',
      );
      final stream = Song(path: 'yt:abc123', title: 'Stream', artist: 'Artist');

      expect(
        resolver.artworkFor(stream),
        'https://i.ytimg.com/vi/abc123/hqdefault.jpg',
      );
      expect(resolver.isResolved(stream), isTrue);
      expect(
        await resolver.resolve(stream),
        'https://i.ytimg.com/vi/abc123/hqdefault.jpg',
      );
      expect(localLookups, 0);
    },
  );

  test('a failed provider lookup stays retryable', () async {
    var attempts = 0;
    final resolver = DiscordArtworkResolver.withResolvers(
      localArtwork: (_) async => null,
      streamingArtwork: (_) {
        attempts++;
        return attempts == 1 ? null : 'https://i.ytimg.com/vi/abc123/hq.jpg';
      },
    );
    final stream = Song(path: 'yt:abc123', title: 'Stream', artist: 'Artist');

    expect(resolver.artworkFor(stream), isNull);
    expect(resolver.isResolved(stream), isFalse);

    expect(
      await resolver.resolve(stream),
      'https://i.ytimg.com/vi/abc123/hq.jpg',
    );
    expect(attempts, 2);
  });

  test('thrown lookups do not poison the cache', () async {
    var attempts = 0;
    final resolver = DiscordArtworkResolver.withResolvers(
      localArtwork: (_) async {
        attempts++;
        if (attempts == 1) throw StateError('network down');
        return 'https://cdn.example/retry.jpg';
      },
      streamingArtwork: (_) => null,
    );

    expect(await resolver.resolve(faerie), isNull);
    expect(resolver.isResolved(faerie), isFalse);
    expect(await resolver.resolve(faerie), 'https://cdn.example/retry.jpg');
  });
}
