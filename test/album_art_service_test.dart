import 'dart:async';
import 'dart:convert';

import 'package:ecilaes/services/album_art_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _iTunesResponse(String title) {
  return http.Response(
    jsonEncode({
      'resultCount': 1,
      'results': [
        {
          'trackName': title,
          'artworkUrl100': 'https://cdn.example/$title/100x100bb.jpg',
        },
      ],
    }),
    200,
  );
}

void main() {
  test('iTunes is queried first', () async {
    final requests = <Uri>[];
    final service = AlbumArtService.withClient(
      MockClient((request) async {
        requests.add(request.url);
        return _iTunesResponse('Faerie');
      }),
    );

    final url = await service.getAlbumArtUrl(
      'Geoxor',
      'Geoxor',
      'Faerie',
      timeout: const Duration(seconds: 2),
    );

    expect(url, 'https://cdn.example/Faerie/1000x1000bb.jpg');
    expect(requests, hasLength(1));
    expect(requests.single.host, 'itunes.apple.com');
  });

  test('an album tagged with the artist still keys per track', () async {
    final requests = <Uri>[];
    final service = AlbumArtService.withClient(
      MockClient((request) async {
        requests.add(request.url);
        final term = request.url.queryParameters['term'] ?? '';
        return _iTunesResponse(term.split(' ').last);
      }),
    );

    final faerie = await service.getAlbumArtUrl(
      'Geoxor',
      'Geoxor',
      'Faerie',
      timeout: const Duration(seconds: 2),
    );
    final funkyWorld = await service.getAlbumArtUrl(
      'Geoxor',
      'Geoxor',
      'Funky World',
      timeout: const Duration(seconds: 2),
    );

    expect(faerie, 'https://cdn.example/Faerie/1000x1000bb.jpg');
    expect(funkyWorld, 'https://cdn.example/World/1000x1000bb.jpg');
    expect(faerie, isNot(funkyWorld));
    expect(requests, hasLength(2));
  });

  test('an empty album keys per track', () async {
    final requests = <Uri>[];
    final service = AlbumArtService.withClient(
      MockClient((request) async {
        requests.add(request.url);
        final term = request.url.queryParameters['term'] ?? '';
        return _iTunesResponse(term.split(' ').last);
      }),
    );

    await service.getAlbumArtUrl(
      'Artist',
      '',
      'First',
      timeout: const Duration(seconds: 2),
    );
    await service.getAlbumArtUrl(
      'Artist',
      '',
      'Second',
      timeout: const Duration(seconds: 2),
    );

    expect(requests, hasLength(2));
  });

  test('an album-less track does not collide with an album of its title', () async {
    final requests = <Uri>[];
    final service = AlbumArtService.withClient(
      MockClient((request) async {
        requests.add(request.url);
        final term = request.url.queryParameters['term'] ?? '';
        return _iTunesResponse(term.split(' ').last);
      }),
    );

    // No album: the title stands in for the release.
    await service.getAlbumArtUrl(
      'Geoxor',
      '',
      'Faerie',
      timeout: const Duration(seconds: 2),
    );
    // A real release called "Faerie", with a different track on it.
    await service.getAlbumArtUrl(
      'Geoxor',
      'Faerie',
      'Funky World',
      timeout: const Duration(seconds: 2),
    );

    expect(requests, hasLength(2));
  });

  test('an iTunes failure still tries the next providers', () async {
    final hosts = <String>[];
    final service = AlbumArtService.withClient(
      MockClient((request) async {
        hosts.add(request.url.host);
        if (request.url.host == 'itunes.apple.com') {
          throw http.ClientException('itunes is down');
        }
        return http.Response(
          jsonEncode({
            'data': [
              {
                'album': {'cover_xl': 'https://cdn.example/deezer.jpg'},
              },
            ],
          }),
          200,
        );
      }),
    );

    final url = await service.getAlbumArtUrl(
      'Artist',
      'Album',
      'Track',
      timeout: const Duration(seconds: 2),
    );

    expect(url, 'https://cdn.example/deezer.jpg');
    expect(hosts, ['itunes.apple.com', 'api.deezer.com']);
  });

  test('the fallback only gets what is left of the deadline', () async {
    final service = AlbumArtService.withClient(
      MockClient((request) async {
        // Burn most of the budget on the first provider.
        await Future<void>.delayed(const Duration(milliseconds: 600));
        return http.Response('{"results":[]}', 200);
      }),
    );

    final started = DateTime.now();
    final url = await service.getAlbumArtUrl(
      'Artist',
      'Album',
      'Track',
      timeout: const Duration(milliseconds: 700),
      // Would hang far past the deadline if it were awaited without one.
      fallback: () => Completer<String?>().future,
    );

    expect(url, isNull);
    expect(
      DateTime.now().difference(started),
      lessThan(const Duration(seconds: 2)),
    );
  });

  test('concurrent lookups for one release share a single request', () async {
    final gate = Completer<void>();
    var requests = 0;
    final service = AlbumArtService.withClient(
      MockClient((request) async {
        requests++;
        await gate.future;
        return _iTunesResponse('Faerie');
      }),
    );

    final first = service.getAlbumArtUrl(
      'Geoxor',
      'Geoxor',
      'Faerie',
      timeout: const Duration(seconds: 2),
    );
    final second = service.getAlbumArtUrl(
      'Geoxor',
      'Geoxor',
      'Faerie',
      timeout: const Duration(seconds: 2),
    );
    gate.complete();

    final results = await Future.wait([first, second]);
    expect(requests, 1);
    expect(results, [
      'https://cdn.example/Faerie/1000x1000bb.jpg',
      'https://cdn.example/Faerie/1000x1000bb.jpg',
    ]);
  });

  test('a cached release issues no further requests', () async {
    var requests = 0;
    final service = AlbumArtService.withClient(
      MockClient((request) async {
        requests++;
        return _iTunesResponse('Faerie');
      }),
    );

    await service.getAlbumArtUrl(
      'Geoxor',
      'Geoxor',
      'Faerie',
      timeout: const Duration(seconds: 2),
    );
    await service.getAlbumArtUrl(
      'Geoxor',
      'Geoxor',
      'Faerie',
      timeout: const Duration(seconds: 2),
    );

    expect(requests, 1);
  });

  test('the provider fallback runs before MusicBrainz', () async {
    final hosts = <String>[];
    final service = AlbumArtService.withClient(
      MockClient((request) async {
        hosts.add(request.url.host);
        if (request.url.host == 'itunes.apple.com') {
          return http.Response('{"results":[]}', 200);
        }
        if (request.url.host == 'api.deezer.com') {
          return http.Response('{"data":[]}', 200);
        }
        return http.Response('unexpected', 500);
      }),
    );

    final url = await service.getAlbumArtUrl(
      'Artist',
      'Album',
      'Track',
      timeout: const Duration(seconds: 2),
      fallback: () async => 'https://music.youtube.com/thumb.jpg',
    );

    expect(url, 'https://music.youtube.com/thumb.jpg');
    expect(hosts, ['itunes.apple.com', 'api.deezer.com']);
  });
}
