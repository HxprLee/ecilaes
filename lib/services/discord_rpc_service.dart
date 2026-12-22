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

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:dart_discord_presence/dart_discord_presence.dart';
import '../models/song.dart';
import '../signals/settings_signal.dart';
import 'streaming/provider_registry.dart';

/// Snapshot of the desired Discord Rich Presence.
///
/// Used as the key for both deduplication and the latest-intent queue so
/// rapid playback changes coalesce into a single in-flight write.
class DiscordPresenceSnapshot {
  const DiscordPresenceSnapshot({
    required this.song,
    required this.artworkUrl,
    required this.isPlaying,
    required this.startTimeStamp,
    required this.endTimeStamp,
    required this.buttons,
  });

  final Song? song;
  final String? artworkUrl;
  final bool isPlaying;
  final int? startTimeStamp;
  final int? endTimeStamp;
  final List<DiscordButton> buttons;

  bool get isCleared => song == null;

  static const DiscordPresenceSnapshot cleared = DiscordPresenceSnapshot(
    song: null,
    artworkUrl: null,
    isPlaying: false,
    startTimeStamp: null,
    endTimeStamp: null,
    buttons: <DiscordButton>[],
  );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! DiscordPresenceSnapshot) return false;
    if (song?.path != other.song?.path) return false;
    if (song?.title != other.song?.title) return false;
    if (song?.artist != other.song?.artist) return false;
    if (song?.album != other.song?.album) return false;
    if (artworkUrl != other.artworkUrl) return false;
    if (isPlaying != other.isPlaying) return false;
    if (startTimeStamp != other.startTimeStamp) return false;
    if (endTimeStamp != other.endTimeStamp) return false;
    if (buttons.length != other.buttons.length) return false;
    for (var i = 0; i < buttons.length; i++) {
      if (buttons[i].label != other.buttons[i].label) return false;
      if (buttons[i].url != other.buttons[i].url) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    song?.path,
    song?.title,
    song?.artist,
    song?.album,
    artworkUrl,
    isPlaying,
    startTimeStamp,
    endTimeStamp,
    Object.hashAll([for (final b in buttons) Object.hash(b.label, b.url)]),
  );
}

/// Serializes access to the underlying `dart_discord_presence` client,
/// coalesces rapid presence changes into last-write-wins, and recovers
/// automatically when Discord disconnects or restarts.
class DiscordRpcService {
  static final DiscordRpcService _instance = DiscordRpcService._internal();
  factory DiscordRpcService() => _instance;

  static const Duration _defaultConnectTimeout = Duration(seconds: 10);
  static const Duration _defaultWriteTimeout = Duration(seconds: 5);
  static const Duration _defaultShutdownTimeout = Duration(seconds: 2);
  static const Duration _defaultReconnectBaseDelay = Duration(seconds: 2);
  static const Duration _defaultReconnectMaxDelay = Duration(seconds: 30);
  static const int _defaultRateLimitMaxWrites = 5;
  static const Duration _defaultRateLimitWindow = Duration(seconds: 20);

  DiscordRpcService._internal()
    : _createRpc = DiscordRPC.new,
      _connectTimeout = _defaultConnectTimeout,
      _writeTimeout = _defaultWriteTimeout,
      _shutdownTimeout = _defaultShutdownTimeout,
      _reconnectBaseDelay = _defaultReconnectBaseDelay,
      _reconnectMaxDelay = _defaultReconnectMaxDelay,
      _rateLimitMaxWrites = _defaultRateLimitMaxWrites,
      _rateLimitWindow = _defaultRateLimitWindow;

  @visibleForTesting
  DiscordRpcService.withClient(
    this._createRpc, {
    Duration connectTimeout = _defaultConnectTimeout,
    Duration writeTimeout = _defaultWriteTimeout,
    Duration shutdownTimeout = _defaultShutdownTimeout,
    Duration reconnectBaseDelay = _defaultReconnectBaseDelay,
    Duration reconnectMaxDelay = _defaultReconnectMaxDelay,
    int rateLimitMaxWrites = _defaultRateLimitMaxWrites,
    Duration rateLimitWindow = _defaultRateLimitWindow,
  }) : _connectTimeout = connectTimeout,
       _writeTimeout = writeTimeout,
       _shutdownTimeout = shutdownTimeout,
       _reconnectBaseDelay = reconnectBaseDelay,
       _reconnectMaxDelay = reconnectMaxDelay,
       _rateLimitMaxWrites = rateLimitMaxWrites,
       _rateLimitWindow = rateLimitWindow;

  final DiscordRPC Function() _createRpc;
  final Duration _connectTimeout;
  final Duration _writeTimeout;
  final Duration _shutdownTimeout;
  final Duration _reconnectBaseDelay;
  final Duration _reconnectMaxDelay;
  final int _rateLimitMaxWrites;
  final Duration _rateLimitWindow;

  DiscordRPC? _rpc;
  StreamSubscription<DiscordEvent>? _rpcEventSubscription;
  bool _initialized = false;
  bool _disposed = false;
  bool _connecting = false;
  Timer? _reconnectTimer;
  DateTime? _lastInitAttemptAt;

  // Latest intent requested by the app.
  DiscordPresenceSnapshot _pending = DiscordPresenceSnapshot.cleared;
  // Snapshot currently considered "committed" — used for dedup so the next
  // request short-circuits only when nothing meaningful changed.
  DiscordPresenceSnapshot? _committed;

  // Serial tail of RPC write operations so concurrent flushes always observe
  // last-write-wins ordering at the Discord IPC layer.
  Future<void> _writeTail = Future<void>.value();

  // Bumped on every dispose() and reconnect; in-flight writes compare against
  // it so a write started before teardown doesn't resurrect state.
  int _writeGeneration = 0;

  // Sliding-window counter for non-fatal RPC errors. We don't disconnect on
  // the first failure — Discord rate-limits presence writes and would
  // otherwise cause reconnect storms when the user scrubs a playlist.
  int _consecutiveWriteFailures = 0;
  DateTime? _writeFailureWindowStart;
  static const Duration _writeFailureWindow = Duration(seconds: 30);
  static const int _writeFailureThreshold = 3;

  // Token bucket for SET_ACTIVITY. Discord allows five activity updates per
  // twenty seconds; a seek drag or a fast skip burst can exceed that. Writes
  // over the limit are coalesced into a trailing flush instead of dropped.
  final List<DateTime> _recentWrites = <DateTime>[];
  Timer? _rateLimitTimer;

  // Exponential backoff for reconnect attempts.
  late Duration _reconnectDelay = _reconnectBaseDelay;

  static const String _applicationId = '1453422309057757307';

  /// Discord rejects asset keys longer than this. URLs are dropped rather
  /// than truncated, since a clipped URL cannot be fetched.
  static const int _maxArtworkUrlLength = 313;

  // ─────────────────────────────────────────────────────────────────────
  // Public API
  // ─────────────────────────────────────────────────────────────────────

  /// Establish the Discord IPC connection. Safe to call repeatedly; only
  /// one connection attempt is in flight at a time. Honours the master
  /// `enableDiscordRpc` toggle.
  Future<void> init() async {
    if (_disposed) return;
    if (!_isEnabled) {
      debugPrint('DiscordRpcService: Skipping init (master toggle off).');
      return;
    }
    if (!DiscordRPC.isAvailable) {
      debugPrint('DiscordRpcService: Skipping init (unsupported platform).');
      return;
    }
    if (_initialized && _rpc?.isInitialized == true) return;
    if (_connecting) return;
    _connecting = true;
    _lastInitAttemptAt = DateTime.now();
    try {
      _reconnectTimer?.cancel();
      _reconnectTimer = null;

      // Tear down any leftover client from a previous failed attempt.
      await _disposeRpc();

      _rpc = _createRpc();
      _subscribeRpcEvents(_rpc!);

      final rpc = _rpc!;
      await rpc.initialize(_applicationId).timeout(_connectTimeout);
      if (_disposed || rpc != _rpc) return;
      _initialized = true;
      _reconnectDelay = _reconnectBaseDelay;
      _resetWriteFailures();
      debugPrint('DiscordRpcService: Connected.');
      // Replay the most recent intent so reconnects restore the user's state.
      // Initialization may itself be awaited by the current queued write.
      // Enqueue replay without waiting on that same queue.
      unawaited(_flushPending());
    } on TimeoutException {
      _initialized = false;
      debugPrint('DiscordRpcService: Init timed out.');
      _handleDisconnect();
    } on DiscordNotRunningException {
      _initialized = false;
      debugPrint('DiscordRpcService: Discord is not running.');
      _scheduleReconnect();
    } on DiscordRPCException catch (e) {
      _initialized = false;
      debugPrint('DiscordRpcService: Init error: $e');
      _scheduleReconnect();
    } catch (e) {
      _initialized = false;
      debugPrint('DiscordRpcService: Init error: $e');
      _scheduleReconnect();
    } finally {
      _connecting = false;
      if (!_initialized &&
          !_disposed &&
          !(_reconnectTimer?.isActive ?? false)) {
        _scheduleReconnect();
      }
    }
  }

  /// Apply the latest presence. Subsequent calls coalesce — only the
  /// most recent snapshot is written to Discord.
  Future<void> updatePresence(
    Song song, {
    String? artworkUrl,
    bool isPlaying = true,
    int? startTimeStamp,
    int? endTimeStamp,
    List<DiscordButton>? buttons,
  }) async {
    try {
      _pending = DiscordPresenceSnapshot(
        song: song,
        artworkUrl: _normalizeArtworkUrl(artworkUrl),
        isPlaying: isPlaying,
        startTimeStamp: startTimeStamp,
        endTimeStamp: endTimeStamp,
        buttons: buttons ?? _buildButtons(song),
      );
      await _flushPending();
    } catch (e) {
      debugPrint('DiscordRpcService: update failed: $e');
    }
  }

  /// Clear the active presence. Coalesces with concurrent updates — a
  /// fresh `updatePresence` that wins the race will be written instead.
  Future<void> clearPresence() async {
    try {
      _pending = DiscordPresenceSnapshot.cleared;
      await _flushPending();
    } catch (e) {
      debugPrint('DiscordRpcService: clear failed: $e');
    }
  }

  /// Shut the service down. Safe to call repeatedly.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _rateLimitTimer?.cancel();
    _rateLimitTimer = null;
    _writeGeneration++;
    await _disposeRpc();
    _pending = DiscordPresenceSnapshot.cleared;
    _committed = null;
    _recentWrites.clear();
  }

  // ─────────────────────────────────────────────────────────────────────
  // Internals
  // ─────────────────────────────────────────────────────────────────────

  bool get _isEnabled {
    // settingsSignal is a top-level singleton; tolerate it not being ready
    // during very early startup by defaulting to enabled.
    try {
      return settingsSignal.enableDiscordRpc.value;
    } catch (_) {
      return true;
    }
  }

  void _subscribeRpcEvents(DiscordRPC rpc) {
    _rpcEventSubscription?.cancel();
    _rpcEventSubscription = rpc.events.listen(
      _onRpcEvent,
      onError: (Object e, StackTrace _) {
        debugPrint('DiscordRpcService: event error: $e');
        _handleDisconnect();
      },
      onDone: _handleDisconnect,
    );
  }

  void _onRpcEvent(DiscordEvent event) {
    switch (event) {
      case DiscordReadyEvent():
        _initialized = true;
        debugPrint('DiscordRpcService: ready.');
      case DiscordDisconnectedEvent():
        debugPrint('DiscordRpcService: disconnected (${event.message}).');
        _handleDisconnect();
      case DiscordErrorEvent():
        debugPrint(
          'DiscordRpcService: error event (${event.errorCode}: ${event.message}).',
        );
        // The package exposes errors without the command/nonce. This may be
        // an automatic subscription failure, so do not reconnect or retry it.
        // Allow the next requested presence to be sent again instead.
        _committed = null;
        _writeGeneration++;
      case DiscordJoinGameEvent():
      case DiscordSpectateGameEvent():
      case DiscordJoinRequestEvent():
        break;
    }
  }

  void _handleDisconnect() {
    _initialized = false;
    _committed = null;
    // Invalidate any in-flight write so it doesn't resurrect state, then drop
    // the client. Closing the socket also removes the activity on Discord's
    // side, so a later "clear" intent can't be silently skipped on a live
    // connection.
    _writeGeneration++;
    unawaited(
      _disposeRpc().catchError((Object e, StackTrace _) {
        debugPrint('DiscordRpcService: teardown failed: $e');
      }),
    );
    if (_disposed) return;
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_disposed) return;
    if (!_isEnabled) {
      // Honour the master toggle across reconnects.
      _reconnectDelay = _reconnectBaseDelay;
      return;
    }
    if (_reconnectTimer?.isActive ?? false) return;
    final delay = _reconnectDelay;
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      if (_disposed) return;
      unawaited(init());
    });
    final next = delay * 2;
    _reconnectDelay = next > _reconnectMaxDelay ? _reconnectMaxDelay : next;
  }

  /// Make one connection attempt for a queued write, but never let a burst of
  /// queued writes bypass the reconnect backoff.
  Future<void> _ensureConnection() async {
    if (_connecting) return;
    final last = _lastInitAttemptAt;
    if (last != null && DateTime.now().difference(last) < _reconnectBaseDelay) {
      return;
    }
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await init();
  }

  Future<void> _disposeRpc() async {
    final rpc = _rpc;
    _rpc = null;
    _initialized = false;
    _committed = null;
    _writeGeneration++;
    _resetWriteFailures();
    await _rpcEventSubscription?.cancel();
    _rpcEventSubscription = null;
    if (rpc == null) return;
    try {
      await rpc.shutdown().timeout(_shutdownTimeout);
    } catch (_) {
      // Best effort during teardown.
    }
  }

  Future<void> _flushPending() {
    if (_disposed) return Future<void>.value();
    _writeTail = _writeTail.then((_) => _writeLatestOnce()).catchError((
      Object e,
      StackTrace _,
    ) {
      debugPrint('DiscordRpcService: write queue error: $e');
    });
    return _writeTail;
  }

  Future<void> _writeLatestOnce() async {
    if (_disposed) return;

    final generation = _writeGeneration;
    final pending = _isEnabled ? _pending : DiscordPresenceSnapshot.cleared;
    if (pending == _committed) return;

    if (!_initialized || _rpc == null) {
      // Don't spin up a connection just to write a "clear" intent. If a
      // client is still around (mid-connect), leave the intent pending so the
      // replay after connecting can send it.
      if (pending.isCleared) {
        if (_rpc == null) _committed = pending;
        return;
      }
      await _ensureConnection();
      return;
    }

    // Clears must always go out; activity updates are rate-limited.
    if (!pending.isCleared && !_hasRateLimitCapacity()) {
      _scheduleRateLimitFlush();
      return;
    }

    try {
      if (pending.isCleared) {
        await _rpc!.clearPresence().timeout(_writeTimeout);
      } else {
        await _rpc!
            .setPresence(_buildPackagePresence(pending))
            .timeout(_writeTimeout);
      }
      debugPrint(
        'DiscordRpcService: sent ${pending.isCleared ? 'clear' : 'activity'} to IPC.',
      );
      _committed = pending;
      _resetWriteFailures();
      if (!pending.isCleared) _recentWrites.add(DateTime.now());
    } on TimeoutException {
      debugPrint('DiscordRpcService: write timed out.');
      _handleDisconnect();
    } on DiscordConnectionException catch (e) {
      // Treat as fatal: drop the connection and reconnect with backoff.
      debugPrint('DiscordRpcService: write connection error: $e');
      _handleDisconnect();
    } on DiscordRPCException catch (e) {
      // A protocol/state error is usually a bad payload rather than a broken
      // socket. Log, count toward the threshold, and only reconnect once it
      // has been hit inside the failure window — otherwise we'd cycle the
      // socket on every transient RPC error.
      debugPrint('DiscordRpcService: write error: $e');
      _recordWriteFailure();
      if (_shouldReconnectForFailures()) {
        _handleDisconnect();
      }
    } catch (e) {
      // Unknown: log and let the connection ride. Don't churn the socket.
      debugPrint('DiscordRpcService: write error: $e');
      _recordWriteFailure();
      if (_shouldReconnectForFailures()) {
        _handleDisconnect();
      }
    } finally {
      // The write itself completed; if we were invalidated mid-flight, drop
      // any stale state we might have left behind.
      if (generation != _writeGeneration && !_disposed) {
        _committed = null;
      }
    }
  }

  bool _hasRateLimitCapacity() {
    final now = DateTime.now();
    _recentWrites.removeWhere(
      (write) => now.difference(write) >= _rateLimitWindow,
    );
    return _recentWrites.length < _rateLimitMaxWrites;
  }

  void _scheduleRateLimitFlush() {
    if (_rateLimitTimer?.isActive ?? false) return;
    final now = DateTime.now();
    _recentWrites.removeWhere(
      (write) => now.difference(write) >= _rateLimitWindow,
    );
    if (_recentWrites.isEmpty) return;
    final oldest = _recentWrites.first;
    final wait =
        _rateLimitWindow -
        now.difference(oldest) +
        const Duration(milliseconds: 50);
    _rateLimitTimer = Timer(wait, () {
      _rateLimitTimer = null;
      if (_disposed) return;
      unawaited(_flushPending());
    });
  }

  void _recordWriteFailure() {
    final now = DateTime.now();
    final window = _writeFailureWindowStart;
    if (window == null || now.difference(window) > _writeFailureWindow) {
      _writeFailureWindowStart = now;
      _consecutiveWriteFailures = 1;
    } else {
      _consecutiveWriteFailures++;
    }
  }

  void _resetWriteFailures() {
    _consecutiveWriteFailures = 0;
    _writeFailureWindowStart = null;
  }

  bool _shouldReconnectForFailures() =>
      _consecutiveWriteFailures >= _writeFailureThreshold;

  DiscordPresence _buildPackagePresence(DiscordPresenceSnapshot snapshot) {
    final song = snapshot.song!;
    final timestamps = snapshot.isPlaying && snapshot.startTimeStamp != null
        ? DiscordTimestamps(
            start: snapshot.startTimeStamp! ~/ 1000,
            end: snapshot.endTimeStamp != null
                ? snapshot.endTimeStamp! ~/ 1000
                : null,
          )
        : null;

    return DiscordPresence(
      type: DiscordActivityType.listening,
      details: _truncate(_sanitize(song.title), 128),
      state: _truncate(_sanitize(song.artist), 128),
      timestamps: timestamps,
      largeAsset: snapshot.artworkUrl != null
          ? DiscordAsset.fromUrl(snapshot.artworkUrl!)
          : const DiscordAsset.fromKey('app_icon'),
      buttons: snapshot.buttons.isEmpty ? null : snapshot.buttons,
    );
  }

  /// Discord proxies external asset URLs itself, but only accepts `http(s)`.
  /// Normalizing here keeps deduplication honest: two different unusable URLs
  /// both render the app icon, so they must produce the same snapshot.
  String? _normalizeArtworkUrl(String? url) {
    if (url == null) return null;
    var value = url.trim();
    if (value.isEmpty) return null;
    if (value.startsWith('//')) value = 'https:$value';
    if (value.length > _maxArtworkUrlLength) return null;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return null;
    }
    return value;
  }

  List<DiscordButton> _buildButtons(Song song) {
    final buttons = <DiscordButton>[];

    try {
      final listenEnabled = settingsSignal.enableDiscordListenButton.value;
      final projectEnabled = settingsSignal.enableDiscordProjectLink.value;

      if (listenEnabled && song.isStreaming && song.streamingSource != null &&
          providerRegistry.has(song.streamingSource!)) {
        final ds = providerRegistry.datasource(song.streamingSource!);
        final url = ds.getSongShareUrl(song);
        if (_isHttpUrl(url)) {
          buttons.add(
            DiscordButton(
              label: _truncate('Listen on ${ds.displayName}', 32),
              url: url,
            ),
          );
        }
      }

      if (projectEnabled && buttons.length < 2) {
        buttons.add(
          const DiscordButton(
            label: 'Open Project',
            url: 'https://github.com/HxprLee/ecilaes',
          ),
        );
      }
    } catch (e) {
      debugPrint('DiscordRpcService: button build failed: $e');
    }

    return buttons.take(2).toList(growable: false);
  }

  bool _isHttpUrl(String url) {
    final uri = Uri.tryParse(url);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  String _truncate(String? text, int maxLength) {
    if (text == null || text.isEmpty) return '';
    if (text.length <= maxLength) return text;
    var end = maxLength - 3;
    // Don't split a surrogate pair; the resulting U+FFFD is worse than
    // shortening the label by one code unit.
    if (end > 0 && _isHighSurrogate(text.codeUnitAt(end - 1))) {
      end--;
    }
    return '${text.substring(0, end)}...';
  }

  bool _isHighSurrogate(int codeUnit) =>
      codeUnit >= 0xD800 && codeUnit <= 0xDBFF;

  String _sanitize(String? text) {
    if (text == null) return '';
    return text
        .replaceAll('\u2018', "'")
        .replaceAll('\u2019', "'")
        .replaceAll('\u201C', '"')
        .replaceAll('\u201D', '"')
        .replaceAll('\u2026', '...')
        .replaceAll(
          RegExp('[\x00-\x1F\x7F\u0085\u2028\u2029\u202A-\u202E\u2066-\u2069]'),
          '',
        )
        .trim();
  }
}
