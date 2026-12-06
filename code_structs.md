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
│   ├── playback_backend.dart        ← engine abstraction (just_audio | fouca)
│   ├── audio_cache_service.dart     ← provider-keyed audio cache
│   ├── album_art_cache.dart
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
│   ├── discord_rpc_service_io.dart
│   ├── fouca/                        ← Rust engine (fouca) Dart surface
│   │   ├── fouca_engine.dart            ← FRB facade (FoucaEngine)
│   │   ├── fouca_metadata_service.dart   ← lofty-based tag reader
│   │   └── frb_generated/                ← generated FRB bindings
│   └── streaming/                    ← streaming provider abstractions
│       ├── streaming_datasource.dart         ← abstract interface
│       ├── streaming_stream_service.dart     ← abstract interface
│       ├── provider_registry.dart           ← central singleton
│       ├── youtube_stream_service.dart      ← YTM stream service impl
│       └── soundcloud_service.dart         ← SC datasource + stream service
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
    │   ├── wsola.rs                 ← WSOLA pitch shifter (independent pitch)
    │   ├── metadata.rs              ← lofty tag reader
    │   └── generated_io.rs          ← generated FRB Rust glue
    └── tests/
        └── decode.rs                ← integration tests (real audio files)
packages/
└── just_audio_media_kit/            ← vendored copy of upstream 2.1.0
    └── PATCH.md                     ← why it is vendored + how to remove it
```

> `packages/just_audio_media_kit/` is a vendored copy of the upstream
> package, wired in through `dependency_overrides` in `pubspec.yaml`. It
> exists so the app can set mpv's `demuxer-cache-dir`; upstream exposes no
> hook for that option, and without it mpv logs
> `lavf: Failed to create file cache.` on every file load. The app sets
> `JustAudioMediaKit.demuxerCacheDir` in `lib/main.dart` to
> `<documents>/ecilaes_cache/mpv` before `JustAudioMediaKit.ensureInitialized()`.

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
  final String path;           // local path OR streaming prefix: 'yt:<id>', 'sc:<id>'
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

**Streaming helpers** (defined on the class, accessible as `song.isYt`, `song.isSc`, `song.isStreaming`, `song.streamingId`):

```dart
SongSource? get streamingSource   // null for local
bool get isStreaming              // streamingSource != null
bool get isYt                    // streamingSource == SongSource.youtubeMusic
bool get isSc                    // streamingSource == SongSource.soundcloud
String? get streamingId         // id after ':', e.g. 'dQw4w9WgXcQ'
```

### 2.2 `SongSource` enum

```dart
enum SongSource {
  local,           // filesystem file
  youtubeMusic,    // yt:<videoId>
  soundcloud,      // sc:<trackId>
}
```

### 2.3 `SongExt` extension (`lib/models/song_extensions.dart`)

```dart
extension SongExt on Song {
  bool get isYt => streamingSource == SongSource.youtubeMusic;
  bool get isSc => streamingSource == SongSource.soundcloud;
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
| `ytRadioSongs` | `ListSignal<Song>` | Cached YTM radio songs |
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

### 3.3 `settingsSignal` streaming fields

| Field | Type | Persistence key |
|---|---|---|
| `enabledStreamingProviders` | `Signal<Set<SongSource>>` | `enabledStreamingProviders` (JSON list of names) |
| `defaultStreamingProvider` | `Signal<SongSource?>` | `defaultStreamingProvider` (name) |
| `scEnabled` | `Signal<bool>` | `scEnabled` |
| `scAccessToken` | `Signal<String?>` | `scAccessToken` |
| `scRefreshToken` | `Signal<String?>` | `scRefreshToken` |
| `scTokenExpiry` | `Signal<int?>` | `scTokenExpiry` |
| `scUsername` | `Signal<String?>` | `scUsername` |
| `scUserId` | `Signal<String?>` | `scUserId` |

### 3.4 `settingsSignal` playback engine fields

| Field | Type | Persistence key |
|---|---|---|
| `playbackEngine` | `Signal<String>` | `playbackEngine` (`justAudio` \| `fouca`) |
| `crossfadeSeconds` | `Signal<double>` | `crossfadeSeconds` (0 = gapless) |
| `eqEnabled` | `Signal<bool>` | `eqEnabled` |
| `eqGainsDb` | `ListSignal<double>` (10 bands) | `eqGainsDb` (string list) |
| `eqPreampDb` | `Signal<double>` | `eqPreampDb` |
| `reverbEnabled` | `Signal<bool>` | `reverbEnabled` |
| `reverbMix` | `Signal<double>` | `reverbMix` |
| `reverbRoomSize` | `Signal<double>` | `reverbRoomSize` |
| `reverbDamping` | `Signal<double>` | `reverbDamping` |
| `preferHighQualityStream` | `Signal<bool>` | `preferHighQualityStream` |

The value is restored in `MyAudioHandler._init`, which switches the active
`PlaybackBackend` before the first track loads.

The engine-capability fields are only honoured by the fouca engine; the
MPV build ignores them. An `effect()` in `audio_signal.dart` pushes the
crossfade and the DSP settings into the handler whenever they change.
There is no UI for them yet — that is a later phase.

---

## 4. Services

### 4.1 `providerRegistry` (`lib/services/streaming/provider_registry.dart`)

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
providerRegistry.register(SongSource.soundcloud, soundcloudDatasource, soundcloudStreamService);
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
    required bool preferHighQuality,
    String cachePath = '',
  }) async => null;
}
```

`ProgressiveStream` carries the provider id and the engine handle that
plays it. `YoutubeStreamService` implements it through the native
InnerTube client; `SoundcloudStreamService` returns null.

### 4.4 `AudioCacheService` cache paths

```
<appSupport>/ecilaes_cache/songs/<SongSource.name>/<providerId>.audio
```

- `songs/youtubeMusic/` — YouTube Music cached streams
- `songs/soundcloud/` — SoundCloud cached streams

The progressive path writes to the same location. The Rust downloader
writes a `<providerId>.part` file first and renames it once the track is
complete, so a half-written file is never mistaken for a cached one.

### 4.5 `PlaybackBackend` (`lib/services/playback_backend.dart`)

The engine abstraction. `MyAudioHandler` talks to this, never to
`just_audio` directly, so the queue, media session, and UI layers are
engine-agnostic.

```dart
enum PlaybackEngine { justAudio, fouca }

abstract class PlaybackBackend {
  Duration get position;
  Duration? get duration;
  bool get isPlaying;
  EnginePlaybackState get state;
  Stream<EnginePlaybackState> get stateStream;
  Stream<Duration> get positionStream;
  Stream<Duration?> get durationStream;
  Stream<void> get completedStream;

  Future<void> setFile(String path);   // local file path only
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
  Future<void> setSpeed(double speed);
  Future<void> setPitch(double pitchCents);
  Future<void> setPlaybackParams({
    required double speed,
    required double pitch,      // multiplier, 1.0 = original pitch
    required bool syncPitch,
  });

  // Engine capabilities. The MPV build exposes none of these.
  bool get supportsDsp => false;
  bool get supportsProgressiveStreaming => false;
  Future<void> setCrossfade(Duration duration) async {};   // 0 = gapless
  Future<void> setDsp(DspSettings settings) async {};
  Future<void> loadStream(int handle) async {};             // progressive stream
  Future<void> queueNext(String path) async {};             // crossfade target

  Future<void> dispose();
}
```

`setPlaybackParams` pushes the speed, the pitch and the sync flag as one
set: the engine decides how the speed and the pitch interact, so it needs
all three at once. The default implementation falls back to the two
separate setters.

| Impl | Backing | Notes |
|---|---|---|
| `JustAudioBackend` | `just_audio` (MPV) | Default. Wraps the shared `AudioPlayer`, which is owned by `MyAudioHandler` and outlives the backend — `dispose()` stops it so the MPV output does not overlap the incoming engine. |
| `FoucaBackend` | Rust `fouca` crate | Experimental. Falls back to `just_audio` when the native library is missing. |

Streaming sources resolve to a cached file before reaching the backend, so
both engines receive a plain local path — **unless** the fouca engine is
active. Then the handler prefers the progressive path: the native
InnerTube client downloads the track a chunk at a time and the decoder
reads from the growing buffer, so playback starts before the download
ends. `supportsProgressiveStreaming` gates that choice.

### 4.6 `FoucaEngine` (`lib/services/fouca/fouca_engine.dart`)

The Dart facade over the Rust engine, built on `flutter_rust_bridge`.

| Member | Purpose |
|---|---|
| `FoucaEngine.create()` | Loads the native library and builds the bridge. Returns null when unavailable. |
| `setFile(path)` | Loads a local file and starts decoding. |
| `play()` / `pause()` / `stop()` / `seek(position)` | Transport control. |
| `setVolume` / `setSpeed` / `setPitch` | Live parameter updates. |
| `setPlaybackParams(speed, pitchCents, syncPitch)` | Pushes the speed, the pitch offset and the sync flag together. |
| `setDsp(...)` / `setDspSettings(settings)` | Pushes the EQ / reverb / gain chain settings. |
| `setCrossfade(duration)` | Sets the crossfade length. Zero means gapless. |
| `loadStream(handle)` | Plays a progressive stream by its handle. |
| `queueNext(path)` | Pre-loads the next track so the engine can crossfade into it. |
| `FoucaEngine.openStream(videoId, preferHighQuality, cachePath)` (static) | Opens a progressive stream and returns its handle. `cachePath` is where the finished file is written. |
| `readTags(path)` (static) | Reads tags without loading the track. |
| `readCover(path)` (static) | Reads embedded cover art bytes. |
| `stateStream` / `positionStream` / `durationStream` / `completedStream` / `metadataStream` | Native event streams. |

`foucaNativeAvailable` is a module-level flag. It flips to false after a
failed native load so the app stops retrying and falls back to the Dart
metadata reader.

### 4.6a The Rust side (`rust/fouca/src/`)

| Module | Responsibility |
|---|---|
| `core.rs` | The engine worker, the decode session, the cpal output, the lock-free ring, the crossfade mixer, the device recovery. |
| `stream.rs` | `StreamBuffer` (growing buffer) + `StreamReader` (a blocking `MediaSource`) + the handle registry that carries a stream across the FFI boundary. |
| `innertube.rs` | The native YouTube InnerTube client: client fingerprints, visitor data, the `player` call, the stream picker. |
| `download.rs` | The progressive downloader: range requests, link-expiry resume, the size-consistency guard, the stall guard, the cache write-through. |
| `crossfade.rs` | The equal-power crossfade curves and the two-track overlap mixer. |
| `dsp.rs` | The 10-band EQ / reverb / gain chain. |
| `wsola.rs` | The WSOLA pitch shifter. |
| `metadata.rs` | The `lofty` tag reader. |

### 4.7 `FoucaMetadataService` (`lib/services/fouca/fouca_metadata_service.dart`)

Reads local tags through fouca (Rust `lofty`) and falls back to
`audio_metadata_reader` when the native side cannot read a file. Used by
the library scan path in `audio_signal.dart`.

---

## 5. Routing

Provider routes are dynamic: `/<SongSource.name>`, e.g. `/youtubeMusic`, `/soundcloud`.

```dart
AppRoutes.youtube         // → '/youtubeMusic'
AppRoutes.soundcloud      // → '/soundcloud'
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
          YES → AudioSource.file(cachedPath)
          NO  → audioCacheService.cacheStream(source, providerId)
                   → providerRegistry.streamService(source)
                     → downloadAudioToFile(providerId, basePath)
                   → AudioSource.file(downloadedFile)
    → MyAudioHandler._playCurrent()
      → backend.setFile(localPath)     ← JustAudioBackend | FoucaBackend
      → backend.play()
```

Both engines receive a plain local path: streaming content is always
resolved to a cached file first, so no engine needs URL streaming.

### 6.1 Engine selection

```
Settings → Playback → Audio Engine → dropdown
  → settingsSignal.updatePlaybackEngine(value)
  → audioSignal.audioHandler.setPlaybackEngine(value)
    → capture wasPlaying / position / currentPath
    → stop the outgoing backend
    → dispose the outgoing backend
    → build the new backend
    → reload the current track and resume playback
```

The outgoing engine is silenced *before* it is torn down. The `AudioPlayer`
is owned by `MyAudioHandler` and reused when switching back to `just_audio`,
so it outlives the backend that wraps it — `JustAudioBackend.dispose()`
stops it, otherwise MPV keeps playing next to the incoming engine and both
engines produce audio at the same time.

When the fouca native library is missing, `FoucaEngine.create()` returns
null and the handler keeps `just_audio`. The setting still persists, so
the switch happens on the next launch when the library is present.

---

## 7. Cache directory table

| Subdirectory | Content | Clear method |
|---|---|---|
| `album_art/` | Embedded album art (JPEG) | `AlbumArtCache.clear()` |
| `artist_art/` | Deezer artist portraits (JPEG) | `ArtistArtCache.clear()` |
| `songs/youtubeMusic/` | YTM audio streams (`.audio`) | `AudioCacheService.getDownloadedIds(SongSource.youtubeMusic)` |
| `songs/soundcloud/` | SC audio streams (`.audio`) | `AudioCacheService.getDownloadedIds(SongSource.soundcloud)` |
| `yt_cache/` | YTM API response caches (JSON) | `YtCacheHelper` |
| `lyrics/` | Fetched lyrics (LRC/TXT) | `LyricsService.clearCache()` |
| `song_cache.json` | Scanned song metadata | `SongCache.clearCache()` |
| `playlists/` | Playlist JSON files | `PlaylistService` |
| `mpv/` | MPV demuxer temporary files | `CacheService.clearMpvCache()` |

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
`libmpv` — and LuaJIT, which mpv uses for its Lua scripts — load. LuaJIT
then binds `_Unwind_RaiseException` to the engine's copy instead of
`libgcc_s`'s, and any Lua error inside mpv unwinds through a foreign
unwinder and segfaults with no Dart stack.

Linking `libgcc_s` first puts the canonical GCC unwinder in the global
scope ahead of the engine. Verify after any link-order change:

```sh
LD_DEBUG=bindings LD_DEBUG_OUTPUT=/tmp/bind ./ecilaes
grep luajit /tmp/bind.* | grep _Unwind_RaiseException
# must resolve to /usr/lib/libgcc_s.so.1
```

### 8.2 The fouca Rust library

`libfouca.so` is not part of the Flutter bundle — it is built separately by
`scripts/build_fouca.sh` and copied into `bundle/lib/`. The executable's
`RUNPATH` is `$ORIGIN/lib`, so the soname lookup finds it at runtime.
`scripts/build_all.sh` runs the Rust build after the Flutter build, because
the bundle directory has to exist first.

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

### 8.5 The Android toolchain

Two constraints that are invisible in the Dart code but block the Gradle build.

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
