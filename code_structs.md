# code_structs.md

Detailed architecture reference for **Ecilaes**. See `AGENTS.md` for the project overview and conventions.

---

## 1. Directory tree

```
lib/
├── main.dart
├── router.dart
├── router/routes.dart
├── router/transitions.dart
├── models/
│   ├── song.dart                    ← Song model + SongSource enum
│   ├── song_extensions.dart         ← SongExt / StringExt streaming helpers
│   ├── playlist.dart
│   ├── queue_model.dart
│   ├── history_entry.dart
│   └── library_models.dart
├── signals/
│   ├── audio_signal.dart
│   ├── settings_signal.dart
│   ├── queue_signal.dart
│   ├── search_signal.dart
│   ├── navigation_signal.dart
│   ├── overlay_signal.dart
│   ├── share_signal.dart
│   └── shell_layout_signal.dart
├── services/
│   ├── audio_handler.dart
│   ├── audio_cache_service.dart     ← provider-keyed audio cache
│   ├── album_art_cache.dart
│   ├── album_art_service.dart       ← iTunes/Deezer/MusicBrainz cover lookup
│   ├── discord_artwork_resolver.dart ← per-song Discord cover resolution
│   ├── artist_art_cache.dart
│   ├── cache_service.dart
│   ├── lyrics_service.dart
│   ├── metadata_service.dart
│   ├── playlist_service.dart
│   ├── queue_service.dart
│   ├── playback_history_service.dart
│   ├── song_cache.dart
│   ├── scrobble_service.dart
│   ├── share_intent_service.dart
│   ├── local_search_service.dart
│   ├── palette_cache_service.dart
│   ├── youtube_datasource.dart      ← StreamingDatasource impl (YTM)
│   ├── youtube_service.dart           ← back-compat facade → youtubeStreamService
│   ├── yt_cache_helper.dart
│   ├── curl_service.dart
│   ├── platform_service.dart
│   ├── platform_service_desktop_impl.dart
│   ├── platform_service_stub.dart
│   ├── mpris_helper.dart
│   ├── mpris_helper_native.dart
│   ├── mpris_helper_stub.dart
│   ├── discord_rpc_service.dart
│   ├── yt_login_coordinator.dart          ← webview_all cookie reader
│   ├── webview_platform.dart              ← injectable webview_all surface
│   ├── monochrome_session_service.dart    ← Turnstile token → session exchange
│   ├── monochrome_session_resolver.dart   ← WebView challenge + JS token extraction
│   ├── monochrome_stream_service_session.dart ← SharedPreferences HifiStateStore
│   ├── tidal_match_service.dart           ← YouTube→Monochrome match index
│   ├── provider_priority_service.dart
│   ├── fouca/                        ← Rust engine (fouca) Dart surface
│   │   ├── fouca_engine.dart            ← FRB facade (FoucaEngine) + DspSettings
│   │   ├── fouca_metadata_service.dart   ← lofty-based tag reader
│   │   └── frb_generated/                ← generated FRB bindings
│   └── streaming/                    ← streaming provider abstractions
│       ├── streaming_datasource.dart         ← abstract interface
│       ├── streaming_stream_service.dart     ← abstract interface
│       ├── provider_registry.dart           ← central singleton
│       ├── youtube_stream_service.dart      ← YTM stream service impl (native resolver)
├── screens/ …
├── widgets/ …
├── theme/ …
└── utils/ …
rust/
└── fouca/                           ← Rust audio engine crate
    ├── Cargo.toml
    ├── PHASE0.md                    ← Phase 0 build + bit-perfect matrix
    ├── src/
    │   ├── lib.rs                   ← crate root, re-exports
    │   ├── api.rs                   ← FRB boundary (FoucaBridge, DspSettings)
    │   ├── core.rs                  ← engine, DecodeSession, cpal output
    │   ├── dsp.rs                   ← EQ / reverb / gain chain
    │   ├── dsee.rs                  ← DSEE HX high-frequency restoration stage
    │   ├── wsola.rs                 ← WSOLA pitch shifter (independent pitch)
    │   ├── metadata.rs              ← lofty tag reader
    │   ├── android.rs               ← Android ndk_context init
    │   ├── stream.rs                ← growing stream buffer + handle registry
    │   ├── innertube.rs             ← native YouTube InnerTube client
    │   ├── innertube_auth.rs        ← auth modes (visitor/cookie/OAuth/MAC)
    │   ├── innertube_catalog.rs     ← catalog DTOs, parsers, continuations, endpoints
    │   ├── innertube_stream.rs      ← resilient stream extraction
    │   ├── download.rs              ← progressive downloader + cache write-through
    │   ├── crossfade.rs             ← equal-power crossfade curves
    │   ├── loudness.rs              ← BS.1770 loudness meter + per-track normalizer
    │   └── generated_io.rs          ← generated FRB Rust glue
    └── tests/
        └── decode.rs                ← integration tests (real audio files)
```

> **The integration tests need generated assets.** They decode real files
> from `/tmp/fouca_test/` and skip themselves when the files are absent, so
> a missing asset silently turns the suite green. The generation commands
> are in the file header of `rust/fouca/tests/decode.rs`.

> **There is no `packages/` directory.** The vendored `just_audio_media_kit`
> copy is gone — MPV is not part of the app any more.
>
> **The fouca engine is the only playback path.** A bundle without
> `libfouca.so` / `fouca.dll` cannot play anything; see `AGENTS.md` §11 for
> where the library has to land on each platform.
> **`material_ui`, not `flutter/material.dart`.** Every file under `lib/`
> imports `package:material_ui/material_ui.dart`. Flutter 3.50 deprecated
> `package:flutter/material.dart`; Material now lives in the standalone
> `material_ui` package, which is a direct dependency in `pubspec.yaml`.
> The two libraries define separate `Theme` / `ThemeData` /
> `ThemeExtension` types, so a file that mixes them breaks theme lookup:
> `Theme.of(context).extension<AppThemeExtension>()` returns null and
> `context.tokens` crashes on the `!`. `lib/theme/app_theme_extension.dart`
> and `lib/theme/app_theme_builder.dart` must therefore agree on
> `material_ui` — they are the pair that binds `AppThemeExtension` to the
> theme. `material_ui` re-exports `package:flutter/widgets.dart`, so
> `Widget`, `BuildContext`, `TextStyle` and the slivers need no extra
> import.

---

## 2. Models

### 2.1 `Song` (`lib/models/song.dart`)

```dart
class Song {
  final String path;           // local path OR streaming prefix: 'yt:<id>'
  final String title;
  final String artist;
  final String? album;
  final bool hasAlbumArt;
  final String? lyrics;
  final Duration? duration;
  final int? bitrate;        // kbps
  final int? size;             // bytes
  final DateTime? modifiedAt;
  final double gainDb;
  final double trackPeak;
  final double albumGainDb;
  final double albumPeak;
  final String? thumbnailUrl;   // streaming provider artwork URL
}
```

**Streaming helpers** (defined on the class, accessible as `song.isYt`, `song.isStreaming`, `song.streamingId`):

```dart
SongSource? get streamingSource   // null for local
bool get isStreaming              // streamingSource != null
bool get isYt                    // streamingSource == SongSource.youtubeMusic
String? get streamingId         // id after ':', e.g. 'dQw4w9WgXcQ'
```

### 2.2 `SongSource` enum

```dart
enum SongSource {
  local,           // filesystem file
  youtubeMusic,    // yt:<videoId>
}
```

### 2.3 `SongExt` extension (`lib/models/song_extensions.dart`)

```dart
extension SongExt on Song {
  bool get isYt => streamingSource == SongSource.youtubeMusic;
  bool get isStreamed => isStreaming;
}

extension StringExt on String {
  bool get isYt => startsWith('yt:');
  bool get isSc => startsWith('sc:');
  bool get isStreaming => isYt || isSc;
}
```

---

## 3. Signals

### 3.1 `audioSignal` key fields

| Field | Type | Notes |
|---|---|---|
| `allSongs` | `ListSignal<Song>` | Local library |
| `ytRadioSongs` | `ListSignal<Song>` | Cached YTM radio/queue songs. `playSong` retains the supplied streaming song before radio startup and queue resolution; `ingestRadioBatchForHandler` dedups against seed/queue, replaces stale entries, stages into `radioPrefetchBatch`, and persists metadata through `QueueService` (`yt_songs_cache.json`). |
| `streamingSongPaths` | `Computed<Set<String>>` | Union of all streaming paths |
| `playlists`, `albums`, `artists` | `ListSignal<T>` | Local library |
| `currentSong` | `Signal<Song?>` | Currently playing |
| `isPlaying` | `Signal<bool>` | |
| `queue` | `ListSignal<MediaItem>` | Playback queue |
| `headerArtCover` | `Signal<String?>` | Artwork path for header |
| `headerPageTitle` | `Signal<String?>` | |

`resolveSong(path)` checks: local map → streaming paths → `Song.fromPath` fallback.

### 3.2 `searchSignal` key fields

| Field | Type | Notes |
|---|---|---|
| `streamingSearchResults` | `Map<SongSource, ListSignal<Song>>` | Per-provider search results |
| `streamingBrowseResults` | `Map<SongSource, ListSignal<Song>>` | Per-provider browse results |
| `streamingRawResults` | `Map<SongSource, ListSignal<Map<String, dynamic>>` | Per-provider raw API maps |
| `currentExploreProvider` | `Signal<SongSource>` | Active provider for explore tab |
| `currentExploreData` | `Computed<Map<String, dynamic>>` | Explore data for current provider |
| `currentMoodCategories` | `Computed<Map<String, dynamic>>` | Mood categories for current provider |
| `isLoadingExplore` | `Signal<bool>` | |

`searchSignal` keeps bounded in-memory LRU caches for `(query, filter)` search
pages and suggestion queries, deduplicates concurrent identical searches, and
fires immediately on filter switches (~250 ms debounce while typing). With
`useRustYtCatalog` on, each cached page stores the continuation token from
`YtCatalogRust.searchPage`, so `loadMoreYtResults()` appends one
`searchContinuation` page instead of refetching from item zero.

### 3.3 `settingsSignal` streaming fields

| Field | Type | Persistence key |
|---|---|---|
| `enabledStreamingProviders` | `Signal<Set<SongSource>>` | `enabledStreamingProviders` (JSON list of names) |
| `defaultStreamingProvider` | `Signal<SongSource?>` | `defaultStreamingProvider` (name) |
| `ytAuthCookie` | `Signal<String?>` | `ytAuthCookie` |
| `ytUsername` | `Signal<String?>` | `ytUsername` |
| `useRustYtCatalog` | `Signal<bool>` | `useRustYtCatalog` (A/B flag for the native catalog; default `false`; when on, search/suggestions/detail/watch, radio (`getRadio`), plus `getExplore`/`getHomeSections` route through `YtCatalogRust`) |

> The SoundCloud credential fields (`scEnabled`, `scAccessToken`, …) were
> removed with the provider.

### 3.4 `settingsSignal` playback engine fields

| Field | Type | Persistence key |
|---|---|---|
| `crossfadeSeconds` | `Signal<double>` | `crossfadeSeconds` (0 = gapless) |
| `eqEnabled` | `Signal<bool>` | `eqEnabled` |
| `eqGainsDb` | `ListSignal<double>` (10 bands) | `eqGainsDb` (string list) |
| `eqPreampDb` | `Signal<double>` | `eqPreampDb` |
| `reverbEnabled` | `Signal<bool>` | `reverbEnabled` |
| `reverbMix` | `Signal<double>` | `reverbMix` |
| `reverbRoomSize` | `Signal<double>` | `reverbRoomSize` |
| `reverbDamping` | `Signal<double>` | `reverbDamping` |
| `playbackSpeed` | `Signal<double>` | `playbackSpeed` |
| `playbackPitch` | `Signal<double>` | `playbackPitch` |
| `syncPitchWithSpeed` | `Signal<bool>` | `syncPitchWithSpeed` |

The value is restored in `MyAudioHandler._init`, which pushes it into the
engine before the first track loads.

> There is **no `playbackEngine` setting** — the engine is not selectable.
> fouca is the only one, and every capability is always honoured.

> There is **no `preferHighQualityStream` setting** — it was retired. The
> native resolver always takes the highest-bitrate AAC the decoder can
> play, so there was nothing left to toggle. It defaulted to `false` and
> had no UI anywhere.

An `effect()` in `audio_signal.dart` pushes the crossfade and the
DSP settings into the handler whenever they change. There is no UI for
them yet — that is a later phase.

---

## 4. Services

### 4.1 Conductor/Monochrome services

`HifiClient` (`lib/services/streaming/providers/monochrome/hifi_client.dart`) speaks Mochy Music's Conductor v2 contract: `GET /catalog/search/tracks?q=<lead artist> <title>&limit=8`, `GET /v2/play/<opaqueId>?q=lossless[&failed=<rid>][&s=<session>]`, and `POST /v2/report/<rid>`. Track ids are opaque strings (`x:...`). Requests use `Accept: application/json` and a plain `Ecilaes/<version>` user agent; audio probes use `Range: bytes=0-41`. Servers are tried in order; 429s persist a clamped `Retry-After` (1–300 s) and connection failures mark a server down for 10 minutes. `HifiStateStore` defaults to memory; production uses SharedPreferences.

`MonochromeSessionResolver` opens `https://monochrome.st/challenge` through `webview_all`, reads `cf-turnstile-response` via `runJavaScriptReturningResult`, and `MonochromeSessionService` exchanges it at `POST /conductor.monochrome.st/session` with `{"token": ...}`. The session is stored as `monochrome.session` JSON (`value`, `expiresAt`) and renewed 30 minutes before expiry; a blank or missing session is treated as valid for 40 minutes.

`TidalMatchService` persists YouTube→Monochrome verdicts in `ecilaes_match_index.json` and stores opaque string ids. A one-shot load migration converts legacy numeric ids to strings so downloaded twins and verdicts survive the upgrade. `MonochromeStreamService` probes the signed URL for a `fLaC` header, retries up to three times with `failed=<rid>`, reports each outcome, and derives the quality badge from the play response and FLAC STREAMINFO bit depth.

### 4.2 `providerRegistry` (`lib/services/streaming/provider_registry.dart`)

```dart
final providerRegistry = ProviderRegistry();

class ProviderRegistry {
  void register(SongSource source, StreamingDatasource ds, StreamingStreamService ss);
  StreamingDatasource datasource(SongSource source);
  StreamingStreamService streamService(SongSource source);
  List<SongSource> get sources;
  bool has(SongSource source);
  String displayName(SongSource source);
}
```

Register at startup in `main.dart`:
```dart
providerRegistry.register(SongSource.youtubeMusic, youtubeDatasource, youtubeStreamService);
```

### 4.2 `StreamingDatasource` interface

```dart
abstract class StreamingDatasource {
  SongSource get source;
  String get displayName;
  String get iconName;  // FontAwesome icon name
  bool get isAuthenticated;

  Future<void> init({bool force = false});
  Future<String?> getAccountName();

  // Search
  Future<List<String>> getSearchSuggestions(String query);
  Future<List<Map<String, dynamic>>> search(String query, {SearchFilterType? filter, int limit = 20});
  Future<List<Song>> searchSongs(String query, {int limit = 20});
  Future<Song> getSongById(String id);

  // Home / Explore
  Future<List<Map<String, dynamic>>> getHomeSections();
  Future<List<Map<String, dynamic>>?> getCachedHomeSections();
  Future<Map<String, dynamic>> getExplore();
  Future<Map<String, dynamic>?> getCachedExplore();
  Future<Map<String, dynamic>> getMoodCategories();
  Future<Map<String, dynamic>?> getCachedMoodCategories();
  Future<List<Map<String, dynamic>>> getMoodPlaylists(String params);
  Future<List<Map<String, dynamic>>?> getCachedMoodPlaylists(String params);
  Future<Map<String, dynamic>> getCharts({String country = 'ZZ'});
  Future<Map<String, dynamic>?> getCachedCharts({String country = 'ZZ'});

  // Library
  Future<List<Map<String, dynamic>>> getLibraryPlaylists();
  Future<List<Map<String, dynamic>>?> getCachedLibraryPlaylists();
  Future<List<Map<String, dynamic>>> getLibraryAlbums();
  Future<List<Map<String, dynamic>>?> getCachedLibraryAlbums();
  Future<List<Map<String, dynamic>>> getLibraryArtists();
  Future<List<Map<String, dynamic>>?> getCachedLibraryArtists();

  // Detail screens
  Future<Map<String, dynamic>> getAlbumDetail(String browseId);
  Future<Map<String, dynamic>> getArtistDetail(String channelId);
  Future<Map<String, dynamic>> getPlaylistDetail(String playlistId);
  Future<List<Song>> getRadioSongs(String id, {int limit = 25});

  // Artwork
  String getArtworkUrl(String id);
  String getSongArtworkUrl(Song song);
  String getSongShareUrl(Song song);
}
```

### 4.3 `StreamingStreamService` interface

```dart
abstract class StreamingStreamService {
  SongSource get source;
  String? get lastStreamMimeType;
  int? get lastStreamBitrateKbps;
  Future<File?> downloadAudioToFile(String id, String outputPath);

  // The progressive path. Returns null when the provider has none, so the
  // caller falls back to the full download.
  Future<ProgressiveStream?> openStream(
    String id, {
    String cachePath = '',
  }) async => null;
}
```

`ProgressiveStream` carries the provider id and the engine handle that
plays it. `YoutubeStreamService` implements it through the native
InnerTube client.

> There is **no quality argument**. The provider always resolves its best
> *playable* format — for YouTube that is the highest-bitrate AAC, because
> the 48 kbps HE-AAC stream is decoded without SBR and loses everything
> above ~11 kHz.

### 4.4 `AudioCacheService` cache paths

```
<appSupport>/ecilaes_cache/songs/<SongSource.name>/<providerId>.audio
<appSupport>/ecilaes_cache/songs/<SongSource.name>/<providerId>.loudness
<platformCacheDir>/ecilaes/innertube_visitor
```

- `innertube_visitor` — the InnerTube visitor id, cached by the Rust resolver
  so it survives restarts. It lives under the platform cache directory
  (`$XDG_CACHE_HOME` or `~/.cache` on Linux, `Library/Caches` on macOS,
  `%LOCALAPPDATA%` on Windows), not the app-support root, and is deleted
  whenever the resolver resets it after a bot check.

- `songs/youtubeMusic/` — YouTube Music cached streams
- `songs/monochrome/` — Monochrome cached streams, keyed by opaque Conductor track id

`audioCacheService` gates radio batches and upcoming-track background
downloads on `settingsSignal.enablePreCaching`, including after async setup
and immediately before calling the provider. `MyAudioHandler` warms the next
two streaming queue entries through `providerPriorityService.firstForDownload`.
`enableStreamCaching` independently controls persistence during playback in
`MyAudioHandler`. Existing files remain usable with either toggle off. Native
downloads already started may finish; clearing the Dart download map does not
cancel them. The service uses path-provider platform calls during
initialization, so initialize it on the main isolate.

`MonochromeStreamService` keeps a process-local map of Conductor `/v2/play`
answers, keyed by opaque id and bounded by each answer's `exp` with a 30 s
safety margin. A cache hit restores the quality/loudness metadata and skips
both the play request and FLAC probe; a failed URL is invalidated and retried
once with a fresh answer. This cache is not persisted — the durable copy is
the `.audio` file under `songs/monochrome/`.

Desktop Discord presence uses `DiscordRpcService` from
`lib/services/discord_rpc_service.dart`, via `PlatformServiceDesktopImpl`.
It depends on main-isolate settings and Discord IPC and does not persist state.
Writes serialize the latest intent; initialization schedules replay without
awaiting its own queue. The connect handshake and each IPC write are bounded by
timeouts, so a hung Discord drops the client and reconnects instead of wedging
the write queue. Reconnects use exponential backoff, and queued writes cannot
bypass it. Reconnect resets deduplication and the failure window, so one
transient error cannot tear down a fresh connection. Disabling RPC clears the
activity; a lost connection tears the client down, which also removes the
activity on Discord's side.

Async errors log their code and invalidate deduplication without automatic
retry: `dart_discord_presence` 1.2.1 exposes neither command correlation nor
activity acknowledgment, and subscription errors share the same stream.
Successful socket writes log `sent activity` or `sent clear`; socket-send
completion does not prove server acceptance. The payload uses the current
track's artwork URL when one resolves and the bundled `app_icon` otherwise.
Both the official client and Equibop's arRPC rewrite a raw `large_image` URL
into an `mp:external/...` proxy path, so no bot token or external-asset upload
is needed. URLs are normalized before deduplication: a scheme-less `//host`
becomes `https:`, and anything that is not an `http(s)` URL with a host, or
that exceeds Discord's 313-character asset-key limit, falls back to
`app_icon`. `DiscordArtworkResolver` (`lib/services/discord_artwork_resolver.dart`)
owns the artwork lookup: it caches per song and metadata (not per album, so a
single-per-file library whose album tag is just the artist still gets one cover
per track), single-flights concurrent lookups, and caches misses for 15 minutes
so a flaky network cannot pin the app icon for the session. Streaming tracks
resolve synchronously through the provider datasource; local files spend up to
three seconds on iTunes → Deezer, then ask YouTube Music for a per-track
thumbnail, and only then fall back to MusicBrainz. Embedded-only artwork still
falls back to `app_icon`, because Discord accepts URLs rather than image
bytes. Presence is written in two phases: the text goes out immediately with
whatever artwork is already cached (or none), and the cover follows when the
lookup finishes if the track is still current — an artwork lookup never delays
the track title. Activity updates are rate-limited to Discord's five per twenty
seconds and coalesce into a trailing write; clears bypass the limiter.
`AudioSignal` collapses each song change's trigger burst (`playSong`,
`MediaItem`, duration, `playbackState`) into one write after a 200 ms debounce,
and refreshes presence on playback transitions, song/duration changes, RPC
settings changes, metadata refreshes, and seeks (debounced 400 ms). Position-only
playback-state ticks do not trigger RPC writes, and timestamps are quantized to
whole seconds so unchanged playback dedupes cleanly. When the queue runs out,
presence is cleared rather than left showing the last track as paused.

The progressive path writes to the same location. The Rust downloader
writes a `<providerId>.part` file first and renames it once the track is
complete, so a half-written file is never mistaken for a cached one.

The **`.loudness` sidecar** holds the boost YouTube applied to the encoded
audio (one number, in dB). A cached track arrives through the *file*
path, where the player answer is long gone, so the sidecar is what lets
the engine undo that boost — without it the same track would play ~6 dB
louder from the cache than it does while it is downloading. The sidecar is
written by the Rust `CacheWriter` on both the direct and the fragment
paths, carrying the value from the `StreamBuffer` so live and cached plays
agree. `clearAudioCache` removes the whole `songs` directory, so the
sidecars go with it.

> The `songs/soundcloud/` folder may still exist on users' disks from
> older versions. `clearAll` no longer touches it — a one-off cleanup is
> a follow-up, not part of the fouca-only change.

`shareIntentService` (`lib/services/share_intent_service.dart`) uses Flutter
platform channels on the main isolate and does not persist state. Incoming
shares subscribe to `ecilaes/share/updates` and fetch the cold-start payload
through `ecilaes/share` only on Android. On other platforms the incoming stream
completes without touching either channel. Outgoing shares use the Android
chooser, with clipboard fallback elsewhere or when the chooser is unavailable.

### 4.5 `FoucaEngine` (`lib/services/fouca/fouca_engine.dart`)

The Dart facade over the Rust engine, built on `flutter_rust_bridge`. It
is the **only** playback engine — `MyAudioHandler` talks to it directly.

```dart
class FoucaEngine {
  static Future<FoucaEngine?> create();          // null when the native lib is missing
  static Future<int> openStream({                // progressive stream handle
    required String videoId,
    String cachePath = '',
  });
  static Future<void> downloadToFile({           // straight to disk
    required String videoId,
    required String outputPath,
  });

  Stream<FoucaEngineState> get stateStream;
  Stream<Duration> get positionStream;
  Stream<Duration?> get durationStream;
  Stream<FoucaTrackInfo?> get metadataStream;
  Stream<void> get completedStream;
  Stream<String> get errorStream;                // the *native* reason

  Future<void> setFile(String path);
  Future<void> loadStream(int handle);            // progressive stream
  Future<void> queueNext(String path);            // crossfade target
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
  Future<void> setPlaybackParams({
    required double speed,
    required double pitchCents,
    required bool syncPitch,
  });
  Future<void> setCrossfade(Duration duration);   // 0 = gapless
  Future<void> setDspSettings(DspSettings settings);
  Future<void> dispose();
}
```

`setPlaybackParams` pushes the speed, the pitch and the sync flag as one
set: the engine decides how the speed and the pitch interact, so it needs
all three at once.

`DspSettings` lives here (it mirrors the engine's `DspParams`), so the
plain settings object and the bridge call need no translation step.

**There is no fallback engine.** When the native library is missing,
`FoucaEngine.create()` returns null, the handler reports
"the fouca native library is missing — run scripts/build_fouca.sh", and
playback fails loudly.

Streaming sources resolve to a cached file before reaching the engine, so
the engine receives a plain local path — **unless** the progressive path
applies. Then the handler prefers the progressive path: the native
InnerTube client downloads the track a chunk at a time and the decoder
reads from the growing buffer, so playback starts before the download
ends.

### 4.6 `FoucaEngine` internals

The Dart facade over the Rust engine, built on `flutter_rust_bridge`.

| Member | Purpose |
|---|---|
| `FoucaEngine.create()` | Loads the native library and builds the bridge. Returns null when unavailable. |
| `setFile(path, {knownLufs})` | Loads a local file and starts decoding, optionally seeding `Normalizer` with a cached full-track LUFS. |
| `setTrackLoudness(path, lufs)` | Upgrades a loaded/queued file's `Normalizer` to a trusted full-track LUFS after a background scan. |
| `measureFileLufs(path)` (static) | Decodes a local file without DSP and returns its full-track BS.1770 integrated LUFS. |
| `play()` / `pause()` / `stop()` / `seek(position)` | Transport control. |
| `setVolume` / `setSpeed` / `setPitch` | Live parameter updates. |
| `setPlaybackParams(speed, pitchCents, syncPitch)` | Pushes the speed, the pitch offset and the sync flag together. |
| `setDsp(...)` / `setDspSettings(settings)` | Pushes the EQ / reverb / gain chain settings. |
| `setCrossfade(duration)` | Sets the crossfade length. Zero means gapless. |
| `loadStream(handle)` | Plays a progressive stream by its handle. |
| `queueNext(path)` | Pre-loads the next track so the engine can crossfade into it. |
| `FoucaEngine.openStream(videoId, cachePath)` (static) | Opens a progressive stream and returns its handle. The resolution is awaited, so a refused track throws with the native reason. `cachePath` is where the finished file is written. |
| `FoucaEngine.downloadToFile(videoId, outputPath)` (static) | Downloads a track straight to disk. Replaces the old `yt-dlp` path. |
| `FoucaEngine.cancelStream(handle)` (static) | Cancels a progressive stream and removes its Rust handle. No-op when the bridge is not initialized. |
| `FoucaEngine.cancelAllDownloads()` (static) | Cancels all in-flight background file downloads. No-op when the bridge is not initialized. |
| `readTags(path)` (static) | Reads tags without loading the track. |
| `readCover(path)` (static) | Reads embedded cover art bytes. |
| `stateStream` / `positionStream` / `durationStream` / `completedStream` / `metadataStream` / `errorStream` | Native event streams. `errorStream` carries the native reason. |

`foucaNativeAvailable` is a module-level flag. It flips to false after a
failed native load so the app stops retrying and falls back to the Dart
metadata reader. It does **not** fall back to another playback engine —
there is none.

### 4.6a The Rust side (`rust/fouca/src/`)

| Module | Responsibility |
|---|---|
| `core.rs` | The engine worker, the decode session, the cpal output (multi-format: f32/i16/u16), the lock-free ring, the crossfade mixer, the device recovery. Also `resolve_channels` (asks the decoder when the container does not state the channel count), `remap_channels` (converts the track's layout to the device's), `resolve_sample_rate` (prefers the decoder's `SignalSpec` rate over the container's) and `ensure_resampler` (reads `rubato`'s real chunk size back instead of assuming it). Also `soft_clip` (the last stage before the device — it keeps the signal inside full scale without the hard edge a clamp would give it) and `track_gain_correction_db` (negates YouTube's `loudnessDb`, which is a boost that was *already applied* to the encoded audio). |
| `android.rs` | Android-only: captures the `JavaVM` in `JNI_OnLoad` and initializes `ndk_context` before the output is opened. |
| `stream.rs` | `StreamBuffer` (growing buffer, carries the failure reason and the track's loudness) + `StreamReader` (a blocking `MediaSource`) + the handle registry that carries a stream across the FFI boundary. |
| `innertube.rs` | The native YouTube InnerTube client: client fingerprints, visitor data, the `player` call, the stream picker. Also the process-wide singleton (`innertube::shared()`). The picker always takes the **highest-bitrate** `audio/mp4` — the 48 kbps HE-AAC stream is decoded without SBR and loses everything above ~11 kHz. |
| `innertube_auth.rs` | Auth modes matching `ytmusicapi_dart` (visitor, browser `SAPISIDHASH`, OAuth bearer, OAuth client with refresh, MAC), stored in `AuthState` on the shared client. |
| `innertube_catalog.rs` | Typed DTOs (`YtItem`, `YtSection`, `YtPage`, `SearchFilter`), null-safe `nav`/`nav_path` helpers, continuation handling, and the full catalog endpoint methods on `InnerTube`. `search_page` returns the first page with its continuation token so the UI paints without waiting for sequential continuation fills; `search_continuation` fetches one subsequent page at a time. |
| `innertube_stream.rs` | Multi-client stream extraction with cipher/SABR/PO-token handling and signed URL validation. |
| `download.rs` | The progressive downloader: range requests, link-expiry resume, the size-consistency guard, the stall guard, the cache write-through. Also the `.loudness` sidecar, which carries YouTube's boost next to the cached file so a cached track plays at the same level as a downloading one. |
| `crossfade.rs` | The equal-power crossfade curves and the two-track overlap mixer. |
| `loudness.rs` | Volume normalization. `LoudnessMeter` is a BS.1770 integrated meter (K-weighting, 400 ms / 100 ms-hop blocks, -70 LUFS absolute and -10 LU relative gates; mono counts as dual mono). `LoudnessHint` turns YouTube's `loudnessDb` (`Trusted`), a cached full-track scan (`known_lufs`, `Trusted`), a local ReplayGain tag (`Trusted`), a provider ReplayGain (`Estimate`) or nothing (`Unknown`) into the decoded signal's loudness. `Normalizer`, owned by each `DecodeSession`, applies `target_lufs - loudness` (clamped -24..+12 dB, slewed at 10 dB/s) when `DspParams::normalization_enabled` is on, or the provider correction alone when it is off. Live fallback metering integrates the first 30 s of audible audio; `set_trusted_lufs` upgrades an untrusted session when a background `core::measure_file_lufs` scan finishes. |
| `dsp.rs` | The 10-band EQ / reverb / gain chain. Also `sync_pitch_shifter`, which decides the offset the shifter applies (with or without the speed's own pitch shift). |
| `dsee.rs` | The high-frequency restoration stage modelled on DSEE HX, an independent pure-Rust implementation (no reference C code or tables are vendored). `DseeConfig::for_source` decides activity from the rate family (44.1 kHz → 176.4 kHz, 48 kHz → 192 kHz) and channel count. The HEQ lattice shapes the high band, then a windowed overlap-add spectral replica fills the band above `cutoff_hz` from mirrored low-band content, attenuating with distance and limiting against the low-band energy. It preserves the frame count exactly, so the playhead, resampler, seek and exact-frame crossfade see one rate. Preallocated state lives in `DspChain`, which owns it on the decode worker; the CPAL callback never touches it. |
| `wsola.rs` | The WSOLA pitch shifter. Time-stretches by the pitch ratio, then reads the stretched signal back at that ratio. The stretch belongs in the *analysis* hop, so consecutive windows always overlap by half and the crossfade has something to work with. The output is always exactly as long as the input. |
| `metadata.rs` | The `lofty` tag reader. |

### 4.7 `FoucaMetadataService` (`lib/services/fouca/fouca_metadata_service.dart`)

Reads local tags through fouca (Rust `lofty`) and falls back to
`audio_metadata_reader` when the native side cannot read a file. Used by
the library scan path in `audio_signal.dart`.

---

## 5. Routing

Provider routes are dynamic: `/<SongSource.name>`, e.g. `/youtubeMusic`.

```dart
AppRoutes.youtube         // → '/youtubeMusic'
AppRoutes.streamingHome   // → '/streaming'
```

The sidebar and mobile nav bar dynamically render tabs for all `settingsSignal.enabledStreamingProviders.value`.

---

## 6. State-flow for streaming playback

```
User taps song
  → audioSignal.playSong(song)
    → MyAudioHandler._resolveSource(mediaItem)
      → audioCacheService.getCachedPath(source, providerId)?
          YES → _ResolvedSource.file(cachedPath)
          NO  → providerRegistry.streamService(source).openStream(...)
                   → FoucaEngine.openStream(...) → native InnerTube resolve
                   → _ResolvedSource.stream(handle)
                   (falls back to a full download when the provider has no
                    progressive path)
    → MyAudioHandler._playCurrent()
      → engine.loadStream(handle)      ← progressive
      → engine.play()
```

The cache hit short-circuits everything. Otherwise the engine plays the
track straight from the download buffer, so the first samples come out
long before the whole track was fetched. The resolution is awaited, so a
track YouTube refuses surfaces as
`could not resolve stream: <reason>` instead of a silent skip.

### 6.1 Engine selection

**There is none.** `fouca` is the only engine — there is no dropdown, no
`settingsSignal.playbackEngine`, and no switching path. The handler
creates one engine for its whole lifetime.

When the fouca native library is missing, `FoucaEngine.create()` returns
null, the handler reports
"the fouca native library is missing — run scripts/build_fouca.sh", and
playback fails loudly. It never falls back to a second engine, because
there is none.

---

## 7. Cache directory table

| Subdirectory | Content | Clear method |
|---|---|---|
| `album_art/` | Embedded album art (JPEG) | `AlbumArtCache.clear()` |
| `artist_art/` | Deezer artist portraits (JPEG) | `ArtistArtCache.clear()` |
| `songs/youtubeMusic/` | YTM audio streams (`.audio`) | `AudioCacheService.getDownloadedIds(SongSource.youtubeMusic)` |
| `songs/monochrome/` | Monochrome audio streams (`.audio`, opaque Conductor ids) | `AudioCacheService.getDownloadedIds(SongSource.monochrome)` |
| `yt_cache/` | YTM API response caches (JSON) | `YtCacheHelper` |
| `lyrics/` | Fetched lyrics (LRC/TXT) | `LyricsService.clearCache()` |
| `song_cache.json` | Scanned song metadata | `SongCache.clearCache()` |
| `playlists/` | Playlist JSON files | `PlaylistService` |

> The `songs/soundcloud/` and `mpv/` folders may still exist on users'
> disks from older versions. `clearAll` no longer touches them — a one-off
> cleanup is a follow-up, not part of the fouca-only change.

## 8. Linux build requirements

### 8.1 The unwinder link order

`linux/runner/CMakeLists.txt` links `libgcc_s` explicitly so it lands
**first** in the executable's `DT_NEEDED` list:

```cmake
find_library(GCC_S_LIB NAMES gcc_s libgcc_s.so.1)
if(GCC_S_LIB)
  target_link_libraries(${BINARY_NAME} PRIVATE ${GCC_S_LIB})
endif()
```

**Why.** The Flutter Linux engine (`libflutter_linux_gtk.so`) statically
links LLVM's libunwind and exports its `_Unwind_*` symbols. Because the
engine is in `DT_NEEDED`, those symbols reach the global scope before
any other native library in the process loads. A library that then binds
`_Unwind_RaiseException` to the engine's copy instead of `libgcc_s`'s
unwinds through a foreign unwinder and segfaults with no Dart stack.

Linking `libgcc_s` first puts the canonical GCC unwinder in the global
scope ahead of the engine. Verify after any link-order change:

```sh
LD_DEBUG=bindings LD_DEBUG_OUTPUT=/tmp/bind ./ecilaes
grep -r _Unwind_RaiseException /tmp/bind.*
# must resolve to /usr/lib/libgcc_s.so.1
```

> Do not remove the link. MPV (and its LuaJIT) was the original reason,
> but the hazard applies to any native library the app loads, and the
> failure mode is a silent, intermittent segfault.

### 8.2 The fouca Rust library

`libfouca.so` is not part of the Flutter bundle — it is built separately by
`scripts/build_fouca.sh` and copied into `bundle/lib/`. The executable's
`RUNPATH` is `$ORIGIN/lib`, so the soname lookup finds it at runtime.
`scripts/build_all.sh` runs the Rust build after the Flutter build, because
the bundle directory has to exist first.

**Building it is mandatory** — it is the only playback engine, so a bundle
without it cannot play anything.

### 8.3 The Linux window transparency and the acrylic skip

The app's window is translucent on Linux. Two independent pieces make that
work, and neither is `flutter_acrylic`:

1. **The RGBA visual.** `bitsdojo_window`'s `setCustomFrame(true)` forces an
   RGBA visual and installs a screen-wide `window { background: none; }` CSS
   provider (`bitsdojo_window_linux-0.1.4/linux/window_impl.cpp`).
2. **The transparent FlView background.** `linux/runner/my_application.cc`
   sets `gtk_widget_set_app_paintable(window, TRUE)` and
   `fl_view_set_background_color(view, "#00000000")`.

On Wayland, Flutter does not draw into the GTK window at all — the engine
presents EGL frames into its own subsurface, whose EGL config requests
`EGL_ALPHA_SIZE = 8`. The Flutter-side translucency (the scaffold alpha from
`settingsSignal.enableWindowTransparency`, applied in
`lib/theme/app_theme_builder.dart`) therefore reaches the compositor
regardless of what the GTK window's cairo background does.

**`flutter_acrylic` is skipped on Linux on purpose.** Its Linux backend
(`flutter_acrylic-1.1.4/linux/flutter_acrylic_plugin.cc`) registers a `draw`
handler on the *window* that repaints the whole surface with
`CAIRO_OPERATOR_SOURCE` on every GTK redraw — a guaranteed visible flash on
every redraw, i.e. every frame of a window resize — and its `SetEffect`
handler hides and shows the toplevel on every call, which is a full
unmap/remap of an RGBA window. The tint is cosmetic on Linux, so
`lib/services/platform_service_desktop_impl.dart` only calls
`Window.initialize()` / `Window.setEffect()` on Windows and macOS.

Two more details of that plugin worth knowing:

- `WindowEffect.disabled` (index 0) is hard-coded to opaque **white** by the
  plugin and ignores the color argument. The opaque branch uses
  `WindowEffect.solid` (index 1), which honours it.
- The plugin registers with the registrar unconditionally, so it still
  installs the RGBA visual and the `draw` handler even when `SetEffect` is
  never called. That is harmless here: the `draw` handler clears the GTK
  window to transparent, which is what the app wants anyway.
- Its `register_with_registrar` also calls `gtk_widget_show()` on the
  toplevel and the view, which **maps the window before Flutter has painted
  anything**. `linux/runner/my_application.cc` hides the toplevel right
  after `fl_register_plugins()` and shows it again from `first_frame_cb`, so
  the window only appears once there is a frame to show. Keep that hide in
  place — without it the user stares at an empty GTK shell for the whole
  startup.

### 8.3a The startup pipeline and the first frame

Nothing may block between `WidgetsFlutterBinding.ensureInitialized()` and
`runApp()` — the first frame is painted when `runApp()` is reached. Two
things used to break that, and both are load-bearing:

1. **`CurlService` must drain the pipes before awaiting the exit code.**
   The desktop path shells out to `curl`, and a response larger than the
   64KB kernel pipe buffer (e.g. the ~600KB `music.youtube.com` session
   request) blocks `curl` in `write()`. If the Dart side awaits
   `proc.exitCode` first, the two deadlock until the 15s timeout fires.
   `lib/services/curl_service.dart` therefore awaits both
   `proc.stdout`/`proc.stderr` first, with the timeout wrapped around the
   read so a hung curl is still bounded. `test/curl_service_test.dart`
   covers this.
2. **`YoutubeDatasource.init()` is not awaited in `main()`.** It performs a
   network request, and every public method of the datasource already
   awaits `init()` itself. `main()` only calls it as `unawaited(...)`, so
   the first frame never waits on the network.

The Discord RPC connection and the system tray are optional integrations
that talk to an external process over IPC. `PlatformServiceDesktopImpl.init()`
fires both off with `unawaited(...)` rather than awaiting them.

Measured on the release bundle (Wayland/Hyprland), `runApp()` is reached in
roughly **0.9 s**, and the window becomes visible at roughly **0.85 s**
after launch.

### 8.4 The upstream Wayland subsurface bug behind the resize flicker

The resize flicker is **not** an app-level bug. Flutter 3.50's Linux embedder
renders into a Wayland subsurface, and `fl_view_renderer_subsurface.cc` blocks
the GTK thread in `wait_for_frame()` for up to 100 ms on every
`size_allocate`, waiting for the engine to present a frame at the new size.
When the engine does not deliver in time the log shows:

```
Timed out waiting for subsurface frame of size 1208x1996 (have 1264x1996)
```

and the user sees the stale, mis-sized surface — the flicker.

Flutter 3.50.1 (engine `4d35714800`) puts the subsurface into synchronized
mode (`wl_subsurface_set_sync`) for the whole life of the surface, so the
parent surface cannot commit while the GTK thread waits for the frame. Upstream
fixed this in **[stable] [Linux] Fix synchronization and locking with
subsurfaces (#197353)**, cherry-picked as engine commit `87209c93024` and
merged on 2026-12-02. It is in **Flutter 3.50.2** (engine
`243fd893673`, released 2026-12-05). The fix desynchronizes the subsurface
outside a resize and only synchronizes it for the duration of one.

**The fix is in the engine, not in the app.** `scripts/resize_probe.sh` and
`scripts/resize_drag_probe.sh` count these warnings; `scripts/flicker_capture.py`
and `scripts/flicker_edge_probe.py` measure the visible gap between the window
edge and the app content during a resize.

### 8.5 WebKitGTK for `webview_all`

`webview_all` uses WebKitGTK 4.1 on Linux. Both Linux CI jobs install
`libwebkit2gtk-4.1-dev` before `flutter pub get`/`flutter build linux`. The
runtime library must be present on the user's machine for the embedded
YouTube/Monochrome WebViews; the paste-cookie fallback covers machines without
it. No AppImage bundling of WebKitGTK is attempted.

### 8.6 The Android toolchain

Two constraints that are invisible in the Dart code but block the Gradle build.

**The fouca native library must be cross-compiled for Android.** The
engine is the only playback path, so the APK has to carry
`libfouca.so` for all three ABIs. `scripts/build_fouca.sh --android`
uses `cargo-ndk` to build `arm64-v8a`, `armeabi-v7a` and `x86_64` into
`android/app/src/main/jniLibs/<abi>/`, which Gradle packages into the APK
automatically. The directory is gitignored — it is a build artifact.

The NDK version must match `flutter.ndkVersion` (currently
`28.2.13676358`, read from `android/app/build.gradle.kts`). The CI job
installs that exact NDK.

`rust/fouca/src/android.rs` initializes `ndk_context` before the cpal
output is opened — `cpal`'s oboe backend panics otherwise. See
`AGENTS.md` §6.4.

**JDK ≤ 25.** The Kotlin compiler embedded in Gradle's Kotlin DSL cannot
read class files produced by JDK 27 (class file major version 71). The
build fails with:

```
BUG! exception in phase 'semantic analysis' in source unit '_BuildScript_'
Unsupported class file major version 71
```

Point `JAVA_HOME` at a JDK 25 or older for the Gradle build:

```sh
JAVA_HOME=/path/to/jdk-25 flutter build apk --release
```

**AGP 9.x DSL.** The project is on AGP 9.2.1, which removed the old
`android { }` extension and the `kotlinOptions { jvmTarget }` block.
`android/app/build.gradle.kts` therefore uses:

```kotlin
kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}
```

**`compileSdk = 37`.** `permission_handler_android` 14.x ships AAR metadata
that requires it. `compileSdk = 36` fails the build at
`:app:checkReleaseAarMetadata`:

```
Dependency ':permission_handler_android' requires libraries and applications
that depend on it to compile against version 37 or later of the Android APIs.
:app is currently compiled against android-36.
```

`targetSdk` stays at 34 — it controls the Android runtime contract
(MediaSession behavior, etc.), and 34 is what `audio_service` 0.18.18 was
built and tested against.

**`flutter_curl` must stay a direct dependency.** It lives in
`dependency_overrides` because 0.9.4 pins AGP 8.7.0 on its own buildscript
classpath, which collides with AGP 9.2.1. But `lib/services/curl_service.dart`
imports it directly, so `depend_on_referenced_packages` fires unless the
package is *also* listed under `dependencies:`.

The same override block pins `jni` 1.1.0 / `jni_flutter` 1.0.4+1 — `jni`
1.0.0 casts the JNI env via `(void**)`, which GCC 14+ rejects, and
`shared_preferences_android` 2.5.5 needs `jni ^1.1.1`.

> The Rust crate's own `jni` dependency is target-scoped to Android and
> pinned to the version `cpal` uses, so there is only one `jni` in the
> graph. It is unrelated to the Dart-side `jni` override above.

---

## 9. Build and packaging

### 9.1 The native library

`scripts/build_fouca.sh` builds the engine and puts it where the app
finds it:

```sh
scripts/build_fouca.sh                      # host, release
scripts/build_fouca.sh --debug              # host, debug
scripts/build_fouca.sh --target aarch64-apple-darwin
scripts/build_fouca.sh --android            # the three Android ABIs
```

| Platform | Destination | Loaded by |
|---|---|---|
| Linux | `build/linux/x64` or `build/linux/arm64` → `release/bundle/lib/libfouca.so` | `RUNPATH` = `$ORIGIN/lib` |
| macOS | `build/macos/.../bundle/lib/libfouca.dylib` | `@rpath` |
| Windows | `build/windows/x64/runner/Release/fouca.dll` | `LoadLibrary` — the executor's own directory |
| Android | `android/app/src/main/jniLibs/<abi>/libfouca.so` | `dlopen("libfouca.so")` |

**Windows is the odd one out.** The DLL must sit next to `ecilaes.exe`,
because that is the directory `LoadLibrary` searches. Copying it into
`runner/lib/` does not work — that was a latent bug in the old script.

### 9.2 `scripts/build_all.sh`

1. `scripts/build_fouca.sh --android --release` → `jniLibs/<abi>/` (x86_64 hosts only)
2. `flutter build apk --release` → universal APK
3. `flutter build apk --release --split-per-abi` → split APKs
4. `flutter build linux --release` → `build/linux/<x64|arm64>/release/bundle`
5. `scripts/build_fouca.sh --release` → `bundle/lib/libfouca.so`
6. Delete `bundle/lib/libcurl.so` (`flutter_curl` ships an x86_64 copy; Linux desktop shells out to `curl` instead)
7. Tar the bundle as `Ecilaes-<version>-<arch>.tar.gz`
8. Copy the bundle into the AppDir and package `Ecilaes-<version>-<arch>.AppImage` with `appimagetool`

`uname -m` decides the bundle directory and artifact architecture: `x86_64` → `build/linux/x64`, `aarch64` → `build/linux/arm64`. The Flutter tool refuses Linux cross-builds, so the host architecture *is* the target architecture. The Android phase is refused on a non-x86_64 host because the NDK only ships an x86_64 Linux toolchain.

`scripts/verify_linux_bundle.sh <arch> build/release` is the post-build check: it unpacks the tarball, asserts every bundled `.so` and the `ecilaes` executable match the expected arch, requires `libapp.so`, `libflutter_linux_gtk.so` and `libfouca.so`, rejects a lingering `libcurl.so`, and checks the `$ORIGIN/lib` runpath.

### 9.2.1 `scripts/build_arch_pkg.sh`

Builds an Arch Linux package from either a release tarball or a local bundle. It generates a `PKGBUILD` plus a `makepkg.conf` (`CARCH` from `--arch`, `PKGEXT=.pkg.tar.zst`, `OPTIONS=(!strip !debug !lto)`) and runs `makepkg --nodeps`. Only packaging happens — the bundle is already built, so there is no compiler and no source step.

The package installs under `/opt/ecilaes`, symlinks `/usr/bin/ecilaes`, and adds `usr/share/applications/ecilaes.desktop` plus a 1024×1024 hicolor icon. Dependencies are `gtk3`, `alsa-lib` and `hicolor-icon-theme`. `makepkg` refuses to run as root, so inside the CI rootfs the script runs as a `builder` user.

### 9.3 CI (`.github/workflows/build-release.yml`)

| Job | Toolchain | Native step |
|---|---|---|
| android | `dtolnay/rust-toolchain@stable` (3 android targets) + `cargo-ndk` | `bash scripts/build_fouca.sh --android --release` |
| linux-x64 | `subosito/flutter-action@v2` + `dtolnay/rust-toolchain@stable` + `appimagetool-x86_64` | `scripts/build_all.sh --skip-android` builds the host library |
| linux-aarch64 | `ubuntu-22.04-arm`; Flutter `3.50.2` cloned from the framework tag + `dtolnay/rust-toolchain@stable` + `appimagetool-aarch64` | same script; native arm64 |
| arch-pkg | `makepkg` inside an Arch rootfs (`archlinux-bootstrap-x86_64.tar.zst` or `ArchLinuxARM-aarch64-latest.tar.gz`) | `scripts/build_arch_pkg.sh` archives the uploaded tarball |
| windows | `dtolnay/rust-toolchain@stable` (`x86_64-pc-windows-msvc`) | `cargo build --release --target x86_64-pc-windows-msvc` → copy `fouca.dll` into `build/windows/x64/runner/Release/` |

The aarch64 job is needed because Flutter publishes no Linux arm64 SDK
tarball (the release manifest only lists x64). Cloning the framework at a tag
on an arm64 host makes `bin/internal/update_dart_sdk.sh` download
`dart-sdk-linux-arm64.zip`, and the tool then fetches `linux-arm64*` engine
artifacts for the pinned engine hash. The arm64 runner's glibc (Ubuntu 22.04,
2.35) is the floor for the resulting binaries.

The `arch-pkg` matrix job runs after both Linux jobs. It downloads the
matching tarball, then builds the package inside a throwaway Arch rootfs of
the same architecture — the x86_64 bootstrap tarball on `ubuntu-latest`, the
Arch Linux ARM rootfs on `ubuntu-22.04-arm`. The rootfs is prepared with
`SigLevel = Never` (its bundled keyring lags the mirrors), and `/proc`,
`/sys` and `/dev` are bind-mounted for the chroot.

The Android job runs `android-actions/setup-android@v3` with
`packages: platform-tools`, overriding its default `tools platform-tools`
request because the legacy `tools` package is unavailable. The action accepts
SDK licenses and puts `sdkmanager` on `PATH` before the separate installation
of NDK `28.2.13676358`, configuring the SDK environment for `cargo-ndk`.

The Windows job derives its installer version from the tag, manual input, or
`pubspec.yaml`. The file fallback uses a multiline regex because `version:`
is not the first line; an empty result fails before Inno Setup runs.

The linux jobs need `libasound2-dev` for `cpal`'s ALSA backend.

The `release` job is guarded with `if: startsWith(github.ref, 'refs/tags/v')`,
so a manual dispatch only leaves artifacts on the run. It attaches the APKs,
both AppImages, both tarballs, both Arch packages, and the Windows installer.

### 9.4 CI (`.github/workflows/ci.yml`)

Push to `master` and pull requests run `flutter pub get`, `flutter analyze`,
and `flutter test` on the stable channel. The suite skips the fouca bridge
tests when the native library is absent, so the job does not build Rust.

---

## 10. The fouca-only migration notes

What changed when MPV, `just_audio`, `yt-dlp` and SoundCloud were
removed, and what a reader needs to know about the current shape:

- **One engine.** `lib/services/playback_backend.dart` is gone. There is
  no `PlaybackBackend`, no `PlaybackEngine` enum, no capability flags —
  every capability is always true. `DspSettings` moved into
  `lib/services/fouca/fouca_engine.dart`.
- **One resolver.** `rust/fouca/src/innertube.rs` is the only thing that
  talks to YouTube. Both the progressive path and the cache-write path go
  through it. `yt-dlp` is gone; the native `download_to_file` replaced
  it. This also fixed the old bug where `yt-dlp` wrote
  `<id>.audio.webm` while every cache lookup looked for `<id>.audio`.
- **One provider.** SoundCloud is gone — services, OAuth coordinator,
  screen, routes, settings, the `sc:` path prefix, and the
  `SongSource.soundcloud` enum value. `isStreaming` is now `isYt`.
- **Errors are reported, not swallowed.** The reason travels from Rust
  to the user's toast. See `AGENTS.md` §6.7.
- **The output format is picked explicitly.** See `AGENTS.md` §6.3.
- **Android needs `ndk_context`.** See `AGENTS.md` §6.4.
- **YouTube's loudness is corrected, not applied.** `loudnessDb` is a gain
  that was already applied to the encoded audio, so the engine undoes it.
  The resolver also always takes the highest-bitrate AAC, and a soft clip
  guards the device edge. See `AGENTS.md` §6.6.
- **Leftover cache folders.** `songs/soundcloud/` and `mpv/` may still
  exist on users' disks. `clearAll` no longer touches them. A one-off
  cleanup is a follow-up.
