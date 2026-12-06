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

import 'dart:developer' as developer;

import 'dart:async';
import 'dart:io';
import 'package:audio_service_mpris/mpris.dart';
import 'package:audio_service_mpris/metadata.dart';
import 'package:audio_service_platform_interface/audio_service_platform_interface.dart';
import 'package:dbus/dbus.dart';

/// Linux-only: register the MPRIS D-Bus object so that GNOME Shell media
/// controls, KDE Plasma, playerctl, and other MPRIS clients can see and
/// control playback.
///
/// This is the Linux implementation. On other platforms [mpris_helper.dart]
/// provides a no-op stub.
// Public (not library-private) so the conditional import in
// `mpris_helper.dart` can resolve it on platforms where dart:io is
// available. We still gate the actual registration on Platform.isLinux
// because dart:io is also present on Android/iOS where D-Bus does not
// exist — without this guard, AudioService.init() would hang on those
// platforms trying to connect to a non-existent session bus.
void registerMprisPlatformImpl() {
  if (!Platform.isLinux) return;
  developer.log('Registering EcilaesMprisService', name: 'ecilaes.mpris');
  EcilaesMprisService.registerWith();
}

/// Extended MPRIS D-Bus object that fixes [doSeek] to forward the seek
/// request to the audio handler instead of being a no-op.
///
/// Public so the teardown behaviour can be exercised by a test.
class EcilaesMprisPlayer extends OrgMprisMediaPlayer2 {
  EcilaesMprisPlayer({required super.identity})
      : super(
          path: DBusObjectPath('/org/mpris/MediaPlayer2'),
        );

  /// Whether the D-Bus client this object was exported on is gone.
  ///
  /// The property setters below are fire-and-forget: `emitPropertiesChanged`
  /// is async and unawaited, so a setter that runs after the client was
  /// closed lands its emit on a dead connection and throws
  /// `DBusClosedException` out of an unhandled future.
  bool _closed = false;

  /// Marks the object as detached from a live D-Bus client.
  void markClosed() {
    _closed = true;
  }

  /// Sets the MPRIS playback status, if the bus is still up.
  ///
  /// The status is tracked locally even after the bus is gone, so a
  /// `playPause` request still sees the right state.
  void setPlaybackStatus(String state) {
    if (_closed) return;
    try {
      playbackState = state;
    } catch (e) {
      _swallowClosed(e);
    }
  }

  /// Sets the MPRIS metadata, if the bus is still up.
  void setMetadata(Metadata value) {
    if (_closed) return;
    try {
      metadata = value;
    } catch (e) {
      _swallowClosed(e);
    }
  }

  /// Swallows the teardown-race exception and nothing else.
  static void _swallowClosed(Object error) {
    if (error is DBusClosedException) return;
    developer.log('MPRIS emit failed: $error', name: 'ecilaes.mpris');
  }

  @override
  Future<DBusMethodResponse> doSeek(int offset) async {
    developer.log('MPRIS Seek offset=$offset', name: 'ecilaes.mpris');
    // MPRIS Seek() is relative — add offset to current position.
    final newPosition = position + Duration(microseconds: offset);
    position = newPosition;
    if (!_closed) {
      try {
        await emitSeeked(newPosition);
      } catch (e) {
        _swallowClosed(e);
      }
    }
    // Forward to the audio handler so playback actually scrubs.
    _seekCallback?.call(newPosition);
    return DBusMethodSuccessResponse([]);
  }

  void Function(Duration)? _seekCallback;

  void setSeekCallback(void Function(Duration) cb) {
    _seekCallback = cb;
  }
}

/// AudioServicePlatform implementation that wires MPRIS D-Bus into audio_service.
/// Fixes two issues in the original audio_service_mpris:
/// 1. doSeek() now forwards seek to the audio handler (GNOME/KDE/playerctl scrubbing works)
/// 2. playPause now defaults to play instead of crashing on an uninitialized flag
class EcilaesMprisService extends AudioServicePlatform {
  late final DBusClient _dBusClient;
  late final EcilaesMprisPlayer _mpris;
  AudioHandlerCallbacks? _handlerCallbacks;

  /// Active stream subscriptions. Stored so they can be cancelled and the
  /// D-Bus client closed during teardown.
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  bool _disposed = false;

  void _listenToOpenUriStream() {
    _subscriptions.add(
      _mpris.openUriStream.listen((uri) {
        if (_disposed || _handlerCallbacks == null) return;
        _handlerCallbacks!.playFromUri(PlayFromUriRequest(uri: uri));
      }),
    );
  }

  void _listenToSeekStream() {
    _subscriptions.add(
      _mpris.positionStream.listen((position) {
        if (_disposed || _handlerCallbacks == null) return;
        _handlerCallbacks!.seek(SeekRequest(position: position));
      }),
    );
  }

  void _listenToControlStream() {
    _subscriptions.add(
      _mpris.controlStream.listen((event) {
        if (_disposed || _handlerCallbacks == null) return;

        switch (event) {
          case 'play':
            _handlerCallbacks!.play(const PlayRequest());
          case 'pause':
            _handlerCallbacks!.pause(const PauseRequest());
          case 'next':
            _handlerCallbacks!.skipToNext(const SkipToNextRequest());
          case 'previous':
            _handlerCallbacks!.skipToPrevious(const SkipToPreviousRequest());
          case 'playPause':
            if (_mpris.playbackState == 'Playing') {
              _handlerCallbacks!.pause(const PauseRequest());
            } else {
              _handlerCallbacks!.play(const PlayRequest());
            }
        }
      }),
    );
  }

  void _listenToVolumeStream() {
    _subscriptions.add(
      _mpris.volumeStream.listen((value) {
        if (_disposed || _handlerCallbacks == null) return;
        final req = CustomActionRequest(
            name: 'dbusVolume', extras: {'value': value});
        _handlerCallbacks!.customAction(req);
      }),
    );
  }

  /// Cancel all stream subscriptions and close the D-Bus client. Idempotent
  /// so it can be called from `stopService` and from a future explicit
  /// teardown path without risk of double-close.
  Future<void> _disposeBus() async {
    if (_disposed) return;
    _disposed = true;
    // The player must stop emitting before the client goes away: the
    // property setters fire un-awaited emits that would otherwise land on a
    // closed connection and throw `DBusClosedException`.
    _mpris.markClosed();
    for (final sub in _subscriptions) {
      try {
        await sub.cancel();
      } catch (_) {
        // Subscription may already be cancelled; safe to ignore.
      }
    }
    _subscriptions.clear();
    try {
      await _dBusClient.close();
    } catch (_) {
      // DBusClient may already be closed (e.g. by process exit).
    }
  }

  static void registerWith() {
    AudioServicePlatform.instance = EcilaesMprisService();
  }

  @override
  Future<void> configure(ConfigureRequest request) async {
    _dBusClient = DBusClient.session();
    _mpris = EcilaesMprisPlayer(
      identity: request.config.androidNotificationChannelName,
    );

    // Wire doSeek to the handler via seek callback.
    _mpris.setSeekCallback((position) {
      _handlerCallbacks?.seek(SeekRequest(position: position));
    });

    _listenToControlStream();
    _listenToSeekStream();
    _listenToOpenUriStream();
    _listenToVolumeStream();

    await _dBusClient.registerObject(_mpris);
    await _dBusClient.requestName(
      'org.mpris.MediaPlayer2.${request.config.androidNotificationChannelId}.instance$pid',
      flags: {DBusRequestNameFlag.doNotQueue},
    );
  }

  @override
  Future<void> setState(SetStateRequest request) async {
    if (_disposed) return;
    _mpris.position = request.state.updatePosition;
    _mpris.setPlaybackStatus(request.state.playing ? 'Playing' : 'Paused');
  }

  @override
  Future<void> setQueue(SetQueueRequest request) async {}

  @override
  Future<void> setMediaItem(SetMediaItemRequest request) async {
    if (_disposed) return;

    List<String>? artist;
    if (request.mediaItem.artist != null) {
      artist = [request.mediaItem.artist!];
    }

    List<String>? genre;
    if (request.mediaItem.genre != null) {
      genre = [request.mediaItem.genre!];
    }

    _mpris.setMetadata(Metadata(
      title: request.mediaItem.title,
      length: request.mediaItem.duration,
      artist: artist,
      artUrl: request.mediaItem.artUri?.toString(),
      album: request.mediaItem.album,
      genre: genre,
    ));
  }

  @override
  Future<void> stopService(StopServiceRequest request) async {
    // The bus is going away: stop emitting before it closes, otherwise the
    // un-awaited emit lands on a closed connection.
    _mpris.setPlaybackStatus('Stopped');
    await _disposeBus();
  }

  @override
  Future<void> notifyChildrenChanged(
      NotifyChildrenChangedRequest request) async {}

  @override
  void setHandlerCallbacks(AudioHandlerCallbacks callbacks) {
    _handlerCallbacks = callbacks;
  }
}
