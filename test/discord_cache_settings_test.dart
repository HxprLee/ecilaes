import 'dart:async';

import 'package:dart_discord_presence/dart_discord_presence.dart';
import 'package:ecilaes/models/song.dart';
import 'package:ecilaes/services/audio_cache_service.dart';
import 'package:ecilaes/services/discord_rpc_service_io.dart';
import 'package:ecilaes/signals/settings_signal.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeDiscord extends DiscordRPC {
  final controller = StreamController<DiscordEvent>.broadcast(sync: true);
  final activities = <DiscordPresence>[];
  int clears = 0;
  bool connected = false;

  @override
  Stream<DiscordEvent> get events => controller.stream;

  @override
  bool get isInitialized => connected;

  @override
  Future<void> initialize(String applicationId) async {
    connected = true;
  }

  @override
  Future<void> setPresence(DiscordPresence presence) async {
    activities.add(presence);
  }

  @override
  Future<void> clearPresence() async {
    clears++;
  }

  @override
  Future<void> shutdown() async {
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
      audioCacheService.prefetchRadioSongs([song]);
      expect(
        audioCacheService.isCaching(SongSource.youtubeMusic, 'test'),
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

  test(
    'activity payload follows song, artwork, playback and timestamps',
    () async {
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
      // External URLs can stall the client's SET_ACTIVITY handler.
      expect(activity.largeAsset?.effectiveKey, 'app_icon');
      expect(activity.largeAsset?.url, isNull);
      await service.updatePresence(song, isPlaying: false, buttons: []);
      expect(rpc.activities.last.timestamps, isNull);
      await service.updatePresence(
        Song(path: 'yt:next', title: 'Next song'),
        buttons: [],
      );
      expect(rpc.activities.last.details, 'Next song');
    },
  );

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
}
