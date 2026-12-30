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
      streamingArtwork: (_) async => null,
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
      streamingArtwork: (_) async => null,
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
      streamingArtwork: (_) async => null,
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
    'streaming artwork resolves from provider and skips local lookup',
    () async {
      var localLookups = 0;
      final resolver = DiscordArtworkResolver.withResolvers(
        localArtwork: (_) async {
          localLookups++;
          return null;
        },
        streamingArtwork: (song) async =>
            'https://yt3.googleusercontent.com/art=s600?vid=${song.streamingId}',
      );
      final stream = Song(path: 'yt:abc123', title: 'Stream', artist: 'Artist');

      expect(resolver.artworkFor(stream), isNull);
      expect(resolver.isResolved(stream), isFalse);
      expect(
        await resolver.resolve(stream),
        'https://yt3.googleusercontent.com/art=s600?vid=abc123',
      );
      expect(
        resolver.artworkFor(stream),
        'https://yt3.googleusercontent.com/art=s600?vid=abc123',
      );
      expect(localLookups, 0);
    },
  );

  test('a failed provider lookup stays retryable', () async {
    var attempts = 0;
    final resolver = DiscordArtworkResolver.withResolvers(
      localArtwork: (_) async => null,
      streamingArtwork: (_) async {
        attempts++;
        return attempts == 1
            ? null
            : 'https://yt3.googleusercontent.com/art=s600?vid=abc123';
      },
    );
    final stream = Song(path: 'yt:abc123', title: 'Stream', artist: 'Artist');

    expect(resolver.artworkFor(stream), isNull);
    expect(resolver.isResolved(stream), isFalse);

    expect(await resolver.resolve(stream), isNull);
    expect(
      await resolver.resolve(stream),
      'https://yt3.googleusercontent.com/art=s600?vid=abc123',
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
      streamingArtwork: (_) async => null,
    );

    expect(await resolver.resolve(faerie), isNull);
    expect(resolver.isResolved(faerie), isFalse);
    expect(await resolver.resolve(faerie), 'https://cdn.example/retry.jpg');
  });
}
