import 'dart:async';

import 'package:dart_discord_presence/dart_discord_presence.dart';
import 'package:ecilaes/models/song.dart';
import 'package:ecilaes/services/audio_cache_service.dart';
import 'package:ecilaes/services/discord_rpc_service.dart';
import 'package:ecilaes/signals/settings_signal.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeDiscord extends DiscordRPC {
  final controller = StreamController<DiscordEvent>.broadcast(sync: true);
  final activities = <DiscordPresence>[];
  int clears = 0;
  int shutdownCalls = 0;
  bool connected = false;

  /// When set, [initialize] waits on this before completing.
  Completer<void>? initializeGate;

  /// When set, [setPresence] waits on this before recording the activity.
  Completer<void>? setPresenceGate;

  /// Thrown by [initialize] when set.
  Object? initializeError;

  @override
  Stream<DiscordEvent> get events => controller.stream;

  @override
  bool get isInitialized => connected;

  @override
  bool get isConnected => connected;

  @override
  Future<void> initialize(String applicationId) async {
    final error = initializeError;
    if (error != null) throw error;
    final gate = initializeGate;
    if (gate != null) await gate.future;
    connected = true;
  }

  @override
  Future<void> setPresence(DiscordPresence presence) async {
    final gate = setPresenceGate;
    if (gate != null) await gate.future;
    activities.add(presence);
  }

  @override
  Future<void> clearPresence() async {
    clears++;
  }

  @override
  Future<void> shutdown() async {
    shutdownCalls++;
    connected = false;
    await controller.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    settingsSignal.enableDiscordRpc.value = true;
    settingsSignal.enablePreCaching.value = true;
  });

  tearDown(() {
    settingsSignal.enableDiscordRpc.value = true;
    settingsSignal.enablePreCaching.value = true;
  });

  final song = Song(path: 'yt:test', title: 'Test song', artist: 'Test artist');

  test(
    'disabled pre-cache returns before platform IO or provider lookup',
    () async {
      settingsSignal.enablePreCaching.value = false;
      expect(
        await audioCacheService.cacheStream(SongSource.youtubeMusic, 'test'),
        isNull,
      );
      audioCacheService.prefetchRadioSongs([
        song,
        Song(path: 'mono:x:preload', title: 'Mono', artist: 'Test artist'),
      ]);
      expect(
        audioCacheService.isCaching(SongSource.youtubeMusic, 'test'),
        isFalse,
      );
      expect(
        audioCacheService.isCaching(SongSource.monochrome, 'x:preload'),
        isFalse,
      );
    },
  );

  test(
    'first presence connects without blocking its own write queue',
    () async {
      final rpc = FakeDiscord();
      final service = DiscordRpcService.withClient(() => rpc);
      addTearDown(service.dispose);

      await service
          .updatePresence(song, buttons: [])
          .timeout(const Duration(seconds: 1));
      // Drain the replay queued by init.
      await service.updatePresence(song, buttons: []);
      expect(rpc.activities, hasLength(1));
      expect(rpc.activities.single.details, 'Test song');
    },
  );

  test('activity payload follows song, playback and timestamps', () async {
    final rpc = FakeDiscord();
    final service = DiscordRpcService.withClient(() => rpc);
    addTearDown(service.dispose);
    await service.init();
    await service.updatePresence(
      song,
      artworkUrl: 'https://example.com/cover.jpg',
      startTimeStamp: 1700000000000,
      endTimeStamp: 1700000180000,
      buttons: [],
    );
    final activity = rpc.activities.last;
    expect(activity.type, DiscordActivityType.listening);
    expect(activity.state, 'Test artist');
    expect(activity.timestamps?.start, 1700000000);
    expect(activity.timestamps?.end, 1700000180);
    expect(activity.largeAsset?.url, 'https://example.com/cover.jpg');
    expect(activity.largeAsset?.key, isNull);
    await service.updatePresence(song, isPlaying: false, buttons: []);
    expect(rpc.activities.last.timestamps, isNull);
    await service.updatePresence(
      Song(path: 'yt:next', title: 'Next song'),
      buttons: [],
    );
    expect(rpc.activities.last.details, 'Next song');
  });

  test('unusable artwork falls back to the app icon', () async {
    final rpc = FakeDiscord();
    final service = DiscordRpcService.withClient(() => rpc);
    addTearDown(service.dispose);
    await service.init();

    final unusable = <String?>[
      null,
      '',
      'ftp://example.com/cover.jpg',
      'not a url',
      'https://example.com/${'x' * 400}.jpg',
    ];
    for (var i = 0; i < unusable.length; i++) {
      await service.updatePresence(
        Song(path: 'yt:invalid$i', title: 'Track $i', artist: 'Artist'),
        artworkUrl: unusable[i],
        buttons: [],
      );
      final asset = rpc.activities.last.largeAsset;
      expect(asset?.effectiveKey, 'app_icon', reason: 'input: ${unusable[i]}');
      expect(asset?.url, isNull);
    }
  });

  test('protocol-relative artwork is normalized to https', () async {
    final rpc = FakeDiscord();
    final service = DiscordRpcService.withClient(() => rpc);
    addTearDown(service.dispose);
    await service.init();

    await service.updatePresence(
      song,
      artworkUrl: '//example.com/cover.jpg',
      buttons: [],
    );
    expect(
      rpc.activities.last.largeAsset?.url,
      'https://example.com/cover.jpg',
    );
  });

  test('changed artwork republishes while identical artwork dedupes', () async {
    final rpc = FakeDiscord();
    final service = DiscordRpcService.withClient(() => rpc);
    addTearDown(service.dispose);
    await service.init();

    await service.updatePresence(
      song,
      artworkUrl: 'https://example.com/a.jpg',
      buttons: [],
    );
    await service.updatePresence(
      song,
      artworkUrl: 'https://example.com/a.jpg',
      buttons: [],
    );
    expect(rpc.activities, hasLength(1));

    await service.updatePresence(
      song,
      artworkUrl: 'https://example.com/b.jpg',
      buttons: [],
    );
    expect(rpc.activities, hasLength(2));
    expect(rpc.activities.last.largeAsset?.url, 'https://example.com/b.jpg');
  });

  test('reconnect replays an unchanged song on the new client', () async {
    final clients = <FakeDiscord>[];
    final service = DiscordRpcService.withClient(() {
      final rpc = FakeDiscord();
      clients.add(rpc);
      return rpc;
    });
    addTearDown(service.dispose);

    await service.updatePresence(song, buttons: []);
    await service.updatePresence(song, buttons: []);
    clients.single.controller.add(
      const DiscordDisconnectedEvent(errorCode: 0, message: 'test disconnect'),
    );
    await service.init();
    await service.updatePresence(song, buttons: []);
    expect(clients, hasLength(2));
    expect(clients.last.activities, hasLength(1));
  });

  test('toggle off clears and toggle on republishes the same song', () async {
    final rpc = FakeDiscord();
    final service = DiscordRpcService.withClient(() => rpc);
    addTearDown(service.dispose);
    await service.updatePresence(song, buttons: []);
    await service.updatePresence(song, buttons: []);

    settingsSignal.enableDiscordRpc.value = false;
    await service.clearPresence();
    expect(rpc.clears, 1);
    settingsSignal.enableDiscordRpc.value = true;
    await service.updatePresence(song, buttons: []);
    expect(rpc.activities, hasLength(2));
  });

  test('async errors permit resend without reconnecting in a loop', () async {
    final rpc = FakeDiscord();
    final service = DiscordRpcService.withClient(() => rpc);
    addTearDown(service.dispose);
    await service.updatePresence(song, buttons: []);
    await service.updatePresence(song, buttons: []);

    rpc.controller.add(
      const DiscordErrorEvent(errorCode: 4000, message: 'Unknown Error'),
    );
    await service.updatePresence(song, buttons: []);
    expect(rpc.activities, hasLength(2));
    expect(rpc.connected, isTrue);
  });

  test('connect timeout tears the client down', () async {
    final rpc = FakeDiscord()..initializeGate = Completer<void>();
    final service = DiscordRpcService.withClient(
      () => rpc,
      connectTimeout: const Duration(milliseconds: 50),
      reconnectBaseDelay: const Duration(minutes: 1),
    );
    addTearDown(service.dispose);

    await service.init();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(rpc.shutdownCalls, 1);
    expect(rpc.connected, isFalse);
  });

  test('write timeout disconnects instead of wedging the queue', () async {
    final rpc = FakeDiscord()..setPresenceGate = Completer<void>();
    final service = DiscordRpcService.withClient(
      () => rpc,
      writeTimeout: const Duration(milliseconds: 50),
      reconnectBaseDelay: const Duration(minutes: 1),
    );
    addTearDown(service.dispose);

    await service.init();
    await service
        .updatePresence(song, buttons: [])
        .timeout(const Duration(seconds: 2));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(rpc.shutdownCalls, 1);
    expect(rpc.connected, isFalse);
  });

  test('a lost connection is torn down so clear cannot be skipped', () async {
    final rpc = FakeDiscord();
    final service = DiscordRpcService.withClient(
      () => rpc,
      reconnectBaseDelay: const Duration(minutes: 1),
    );
    addTearDown(service.dispose);

    await service.init();
    rpc.controller.add(
      const DiscordDisconnectedEvent(errorCode: 0, message: 'gone'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(rpc.shutdownCalls, 1);
    expect(rpc.connected, isFalse);

    await service.clearPresence();
    expect(rpc.clears, 0);
  });

  test('queued writes do not bypass reconnect backoff', () async {
    final rpcs = <FakeDiscord>[];
    final service = DiscordRpcService.withClient(() {
      final rpc = FakeDiscord()
        ..initializeError = const DiscordNotRunningException();
      rpcs.add(rpc);
      return rpc;
    }, reconnectBaseDelay: const Duration(minutes: 1));
    addTearDown(service.dispose);

    await service.init();
    expect(rpcs, hasLength(1));

    await service.updatePresence(song, buttons: []);
    expect(rpcs, hasLength(1));
  });

  test(
    'rate-limited activity updates coalesce into a trailing write',
    () async {
      final rpc = FakeDiscord();
      final service = DiscordRpcService.withClient(
        () => rpc,
        reconnectBaseDelay: const Duration(minutes: 1),
        rateLimitMaxWrites: 2,
        rateLimitWindow: const Duration(milliseconds: 150),
      );
      addTearDown(service.dispose);

      await service.init();
      await service.updatePresence(
        Song(path: 'yt:a', title: 'A', artist: 'X'),
        buttons: [],
      );
      await service.updatePresence(
        Song(path: 'yt:b', title: 'B', artist: 'X'),
        buttons: [],
      );
      await service.updatePresence(
        Song(path: 'yt:c', title: 'C', artist: 'X'),
        buttons: [],
      );
      expect(rpc.activities, hasLength(2));

      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(rpc.activities, hasLength(3));
      expect(rpc.activities.last.details, 'C');
    },
  );
}
