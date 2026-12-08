# Fouca — Phase 0 findings

## Toolchain

| Item | Version |
|---|---|
| Rust | 1.99.1 (stable) |
| Flutter | 3.47.9 (stable) |
| flutter_rust_bridge | 2.13.0 (codegen + Dart runtime) |
| cargo-expand | 1.0.127 (required by FRB codegen) |

## Build status

| Target | Status | Notes |
|---|---|---|
| Linux (x86_64-unknown-linux-gnu) | builds | `cargo build` clean, tests pass |
| Android (aarch64, armv7, x86_64) | builds | `cargo ndk` via `scripts/build_fouca.sh --android`; `ndk_context` initialized from `src/android.rs` |
| Windows | target not installed | toolchain unavailable on this Linux host; CI builds `x86_64-pc-windows-msvc` |

`cpal` 0.15.3 pulls `alsa` on Linux, `oboe`/AAudio on Android, and WASAPI on
Windows. All three resolve from the same pure-Rust crate, so the cross-platform
surface is one code path.

## Exclusive-mode / bit-perfect feasibility matrix

| Platform | API | Status in fouca v1 | Upgrade path |
|---|---|---|---|
| Linux | ALSA `hw:<card>` direct | not implemented | `cpal` exposes the device path; open `hw:0` instead of `default` and disable `plug`/`dmix` |
| Linux | ALSA `dmix` | default | bypassed by opening the `hw` device |
| Windows | WASAPI shared | default | WASAPI exclusive needs `IAudioClient3` — not exposed by `cpal` |
| Windows | ASIO | not supported | would need a separate `AsioLib` binding |
| macOS | CoreAudio | default | exclusive (`hog` mode) needs a CoreAudio HAL client, not exposed by `cpal` |
| Android | AAudio | default | low-latency mode available via `cpal`; exclusive/MMAP not exposed |

### Consequences for the plan

- Bit-perfect passthrough is **not** reachable through `cpal` on Windows,
  macOS, or Android. Phase 3 therefore needs a platform-specific backend for
  the DAC path, not a `cpal` feature flag.
- Linux is the one platform where bit-perfect is reachable cheaply (open the
  `hw:` device and skip the resampler). That is the right first target for the
  Phase 3 DAC work.
- `cpal` gives 16/24/32-bit integer output only through per-platform
  conversion; fouca renders `f32` internally and cpal converts. True
  bit-perfect therefore also requires bypassing the `f32` intermediate on the
  platforms that support integer output natively.

### Known v1 limitations (accepted, documented)

- `cpal` Android low-latency/exclusive is weaker than raw Oboe. v1 accepts
  shared mode; the Phase 0 spike confirmed AAudio resolves and builds.
- Background playback and MPRIS remain on `audio_service`. fouca touches no
  system integration, so background-kill behaviour is unchanged.
- `symphonia` with `features = ["all"]` adds roughly 8-12 MB per ABI. No
  FFmpeg shared library is linked, keeping the GPL surface unchanged.

## Dependency notes

- `freezed` 3.x is required by FRB codegen. `flutter_single_instance` already
  pulls `freezed_annotation ^3.0.0`, so both are pinned to the 3.x line to
  keep the resolver happy.
- FRB's generated Dart is excluded from `flutter analyze` via
  `analysis_options.yaml`, matching the project's existing exclusion pattern
  for build output.
- `rust_output` in `flutter_rust_bridge.yaml` resolves relative to the project
  root, while `rust_root` points at the crate directory. The crate lives at
  `rust/fouca`, not `rust/`.

---

# Phase 1 — Mochy parity (engine internals)

This phase brought the engine up to Mochy-Desktop parity on four axes:
real-time buffer safety, progressive streaming, crossfade/gapless, and
device-loss recovery. It also added a native InnerTube client, so the
engine no longer needs `yt-dlp` to resolve a YouTube stream.

No UI landed in this phase. The new capabilities are reachable through the
`PlaybackBackend` seam and the new `settingsSignal` fields; the Audio Lab
/ EQ screen comes later.

## 1. Real-time buffer safety

The output used to be a `Mutex<VecDeque<f32>>` that the cpal callback
popped one sample at a time. That put a lock and a `VecDeque` allocation
path in the audio thread.

It is now a lock-free SPSC ring (`rtrb`, half a second of lookahead):

- The decoder pushes interleaved samples into the ring.
- The callback takes them out in chunks (`read_chunk` → `as_slices` →
  `commit_all`).
- The backpressure cap is expressed against the ring's slot count instead
  of `VecDeque::len()`.

The pause/resume fade lives inside the callback as a `level` that ramps
480 frames per step toward 0 (paused) or 1 (playing). The cpal stream keeps
running; pausing only changes the ramp, so pausing never clicks.

The authoritative playhead stayed `played_frames` — the frames the *device*
consumed, not the frames the decoder produced. That is unchanged.

## 2. Progressive streaming

`SourceKind` gained a `Stream(u64)` variant. The handle points into a
crate-level registry of `Arc<StreamBuffer>`, because `Arc` is not
FFI-safe.

- `StreamBuffer` — `Mutex<Bytes>` + `Condvar`. The download pushes chunks
  in; the decoder blocks on the condvar (200 ms timeout) until bytes
  arrive, so the decoder paces itself to the network.
- `StreamReader` — implements `Read` + `Seek` + `symphonia::MediaSource`.

`DecodeSession::open_source` picks the file or the stream. A track that is
still downloading therefore plays long before it is fully fetched.

## 3. The native InnerTube client

`innertube.rs` replaces the `yt-dlp` dependency for *resolution* (in
Phase 1 the Dart side still kept yt-dlp as a fallback; Phase 2 removed
that fallback too).

- `YouTubeClient` holds every value that rots when YouTube changes its
  API: the client name, the version, the id, the user agent and the device
  details. `WEB_REMIX`, `WEB`, `VISION_OS` and `IPAD_OS` live there.
- `ensure_visitor_data` scrapes the visitor token out of
  `music.youtube.com/sw.js_data` (the answer starts with a five byte XSSI
  prefix, which is stripped).
- `post` builds the `context` block and the `X-Goog-*` headers.
- `pick_stream` always takes the **highest-bitrate** AAC in an MP4 over
  Opus in a WebM, and reads the bitrate, the loudness and the content
  length. The lowest AAC is the 48 kbps HE-AAC stream, which `symphonia`
  decodes without SBR — everything above ~11 kHz is thrown away — so
  picking it was the "low quality" the user heard.
- `stream` tries `VISION_OS` then `IPAD_OS`, resetting the visitor data
  once when a bot check comes back.

The `loudnessDb` from the player answer describes the boost YouTube
*already applied* to the encoded audio, so the engine **undoes** it
rather than applying it again. The relation is exact:
`loudnessDb == perceptualLoudnessDb - loudnessTargetLkfs`. Applying it
a second time drove the peak of a loud bass track to +8.7 dBFS, and the
device clamp flattened those samples into a shelf — the distortion.

**Keeping it alive:** the fingerprints rot. That is why they all live in
one struct — and, since Phase 2, why a breakage surfaces as a clear
error message (see "The error-reporting contract" below) instead of a
silent skip.

## 4. The progressive downloader

`download.rs` pulls the track a megabyte at a time with
`Range: bytes=<at>-<at+1MB-1>`.

- **Link expiry:** a failed request invalidates the cached link, resolves a
  fresh one, and only resumes if the *codec* matches — two different files
  are never spliced together.
- **Size consistency:** if the reported total changes between requests, the
  download stops rather than producing a corrupted track.
- **Stall detection:** after a few requests that make no forward progress
  the download gives up.

The finished file is written to the disk cache as the bytes arrive, so the
cache behaves exactly as it does for a local file. The bytes land in a
`.part` file that is renamed when the track is complete.

## 5. Crossfade and gapless

The old "crossfade" was a repeated packet, which sounded like a stutter.
It is now a real dual-track mixer in `crossfade.rs`:

- The outgoing track is faded out with `cos`, the incoming one with `sin`,
  so the summed power stays constant across the overlap. A linear fade
  would dip in the middle.
- The switch happens at an **exact output frame** (`switch_at`), and the
  playhead restarts at that same frame, which is what fixes the
  UI-progress-vs-audio drift.
- The crossfade length is configurable (0 = gapless, otherwise 1–12 s)
  through `Command::SetCrossfade`.

`ponytail:` the fade is linear in time, not time-stretched. A tempo change
during the overlap shifts the two tracks against each other, so the
transition can drift. Upgrade path: stretch the outgoing tail with the
WSOLA time-stretcher to match the incoming track's tempo.

## 6. Device-loss recovery

The worker polls `cpal::default_host().default_output_device()` every two
seconds and compares it with the device the output was opened on. The cpal
error callback sets an atomic `lost` flag when the device goes away
(headphones unplugged, speaker switched off).

Either way the output is rebuilt: a fresh ring, a reopened device, the
current track reloaded and the playhead rebased onto the saved position.

## 7. The Dart seams

`PlaybackBackend` gained the engine capabilities (this seam was removed
in Phase 2 — fouca is the only engine now):

| Member | MPV | fouca |
|---|---|---|
| `setCrossfade(Duration)` | no-op | forwards to the engine |
| `setDsp(DspSettings)` | no-op | forwards to the DSP chain |
| `loadStream(int handle)` | throws | plays a progressive stream |
| `queueNext(String path)` | no-op | pre-loads the crossfade target |
| `supportsDsp` | `false` | `true` |
| `supportsProgressiveStreaming` | `false` | `true` |

`settingsSignal` gained the matching fields (`crossfadeSeconds`,
`eqEnabled`, `eqGainsDb`, `eqPreampDb`, `reverbEnabled`, `reverbMix`,
`reverbRoomSize`, `reverbDamping`), all with the
standard setter + `shared_preferences` persistence. An `effect()` in
`audio_signal.dart` pushes them into the handler.

> `preferHighQualityStream` was later retired. It defaulted to `false`,
> had no UI, and the resolver now always takes the highest-bitrate AAC.

## Test coverage

| Test | What it proves |
|---|---|
| `ring_keeps_every_sample_in_order` | The ring never drops or reorders a sample. |
| `ring_capacity_covers_one_decode_chunk` | The ring is big enough for one decode chunk. |
| `reads_wait_for_bytes_still_on_their_way` | The reader blocks until the bytes arrive. |
| `a_failed_download_reports_the_failure` | A failed download surfaces as a read error. |
| `the_client_context_has_the_shape_youtube_expects` | The InnerTube context JSON has the right shape (no network). |
| `the_stream_picker_prefers_aac` | AAC wins over Opus. |
| `the_stream_picker_takes_the_highest_aac_bitrate` | The 48 kbps HE-AAC stream is never picked. |
| `a_changed_total_stops_the_download` | The size guard stops a swapped file. |
| `the_overlap_keeps_the_power_constant` | The equal-power overlap never dips. |
| `a_gapless_transition_adds_up` | Gapless produces the sum of both tracks. |
| `a_changed_device_is_noticed` | The device comparison the recovery relies on. |
| `the_position_survives_a_rebuild` | The playhead survives the output being rebuilt. |
| `decodes_while_the_stream_is_still_arriving` | The decoder produces samples before the download ends. |
| `the_track_loudness_boost_is_undone` | YouTube's boost is turned down, not repeated. |
| `a_reported_loudness_never_boosts_the_signal` | A reported loudness can never raise the peak. |
| `a_cached_track_gets_the_same_correction_as_a_downloading_one` | The `.loudness` sidecar carries the boost to the cached file. |
| `the_soft_clip_keeps_the_signal_inside_full_scale` | The soft clip never lets a sample past full scale. |
| `the_soft_clip_removes_the_shelf_a_hard_clamp_creates` | The soft clip does not flatten the peak the way a clamp does. |
| `a_dsp_push_keeps_the_volume` | A DSP push does not reset the master volume. |

## Known limitations after Phase 1

- The crossfade is equal-power but linear in time (see the `ponytail:`
  note above).
- The speed change still shifts the pitch by frame repetition. The WSOLA
  shifter undoes it when "sync pitch with speed" is off, but a true WSOLA
  *tempo* stretch is still the upgrade.
- The InnerTube fingerprints will rot.
- Bit-perfect output is still out of reach through `cpal` — see the matrix
  above.

## Appendix: the Linux unwinder link order

This is not a fouca concern, but it bit this project hard, so it is
recorded here next to the engine notes.

The Flutter Linux engine statically links LLVM's libunwind and exports its
`_Unwind_*` symbols. The engine is in the executable's `DT_NEEDED` list, so
those symbols reach the global scope before `libmpv` (and LuaJIT, which mpv
uses for its Lua scripts) load. LuaJIT then binds `_Unwind_RaiseException`
to the engine's copy rather than `libgcc_s`'s, and a Lua error inside mpv
unwinds through a foreign unwinder:

```
#0  libluajit-5.1.so.2 + 0x1069b
#1  libluajit-5.1.so.2 + 0x10a01
#2  _Unwind_RaiseException (libflutter_linux_gtk.so + 0x10366c6)   <-- wrong unwinder
#3  libluajit-5.1.so.2 + 0xb873
```

The process dies with `SIGSEGV` and no Dart stack. The trigger is
ordinary — mpv's `Failed to create file cache` demuxer error is enough.

`linux/runner/CMakeLists.txt` links `libgcc_s` explicitly so it lands first
in `DT_NEEDED`, putting the canonical GCC unwinder in the global scope
ahead of the engine. Verify with:

```sh
LD_DEBUG=bindings LD_DEBUG_OUTPUT=/tmp/bind ./ecilaes
grep luajit /tmp/bind.* | grep _Unwind_RaiseException
# -> /usr/lib/libgcc_s.so.1
```

> MPV is gone as of Phase 2, so this specific LuaJIT crash can no longer
> happen. The link stays anyway: the hazard is a property of the Flutter
> engine's exported `_Unwind_*` symbols, not of MPV, and the failure mode
> is a silent, intermittent segfault.


---

# Phase 2 — engine only

`fouca` is now the **only** playback engine. `just_audio` / MPV, `yt-dlp`
and SoundCloud were removed from the project. This phase records the
engine-side work that made that possible — the four things that broke the
moment the second engine was gone.

## 1. Multi-format cpal output

`OutputStream::open` used to hard-error on anything but `f32`:

```
unsupported output sample format (only f32 is supported)
```

That was fine while MPV was the default decoder and fouca was an
alternative. It is fatal when fouca is the *only* decoder, because
**Linux ALSA hardware devices commonly expose S16 only**. `cpal`'s
default-config heuristic prefers F32 but falls back to I16, so the engine
had to be able to use it.

The ring still holds `f32` samples; the conversion happens at the edge,
inside the callback:

| Device format | Conversion |
|---|---|
| `F32` | passthrough |
| `I16` | `clamp(-1.0, 1.0) * i16::MAX` |
| `U16` | `clamp(-1.0, 1.0) * u16::MAX` (biased by `i16::MAX`) |

The scratch buffer is hoisted **out** of the callback closure and only
re-allocated when the device's buffer size changes, so the callback stays
allocation-free.

`played_frames` and `switch_at` are counted in **frames**, not samples,
so the conversion does not disturb the exact-frame crossfade.

`ponytail:` only F32/I16/U16 are converted; anything else still errors
out. Upgrade path: a `SampleFormat` trait if a device ever needs I24.

## 2. The explicit output config

`cpal`'s default output config picks the **maximum** sample rate
(`with_max_sample_rate()`), which on the oboe host enumerates 192 kHz
regardless of what the device supports.

`pick_output_config` walks `supported_output_configs()` and picks
explicitly:

| Preference | Format | Rate | Channels |
|---|---|---|---|
| 1 | `F32` | 48 000 Hz | 2 |
| 2 | `F32` | 44 100 Hz | 2 |
| 3 | `F32` | any | 2 |
| 4 | `I16` | any | 2 |
| 5 | `U16` | any | 2 |
| 6 | the device default | | |

## 3. The Android `ndk_context` init

`cpal`'s oboe backend calls `ndk_context::android_context()` and **panics**
if it was never initialized. `ndk-glue` does that for a native-activity
app; Flutter does not use `ndk-glue`, so the crate does it itself.

`rust/fouca/src/android.rs` (cfg `target_os = "android"`):

- `JNI_OnLoad` captures the `JavaVM` — the system calls it when FRB
  `dlopen`s `libfouca.so`.
- `init_android_context()` attaches the current thread with `jni`, calls
  `android.app.ActivityThread.currentApplication()`, takes a global JNI
  reference, and hands both to `ndk_context::initialize_android_context`.
- It is called lazily from `FoucaEngine::new()`, **before** the output is
  opened. A late call panics *inside the audio thread*.

The `jni` and `ndk-context` dependencies are target-scoped to Android and
match `cpal`'s own versions, so there is only one `jni` in the graph.

## 4. The shared InnerTube client

Every `open_progressive_stream` used to build a fresh `InnerTube`, so
every track re-scraped the visitor id. The client is now a process-wide
singleton:

```rust
pub fn shared() -> Arc<InnerTube>
```

so the visitor-data scrape and the stream cache survive across tracks.

## 5. The native download-to-file API

`yt-dlp` is gone. `download_to_file` (Rust) resolves the track through
the same InnerTube client and downloads it straight to disk through the
existing `CacheWriter` (`.part` → atomic rename), so it lands exactly at
the path `AudioCacheService` expects (`<id>.audio`).

This also fixed an old bug: `yt-dlp` wrote `<id>.audio.webm` or
`<id>.audio.mp4` while every cache lookup looked for `<id>.audio`, so
**every cache lookup missed**.

## 6. The error-reporting contract

A failure now carries its **reason** all the way to the user:

1. `innertube.rs` returns the resolver's own error string.
2. `StreamBuffer` carries an `error: Option<String>`, so a mid-flight
   download failure ("the server started sending a different file", "the
   download stopped making progress") reaches the decoder's read error
   instead of a generic "the download failed".
3. `FoucaEvent::Error` carries the string into Dart's
   `FoucaEngine.errorStream`.
4. `MyAudioHandler` sets `audioSignal.lastPlaybackError` and toasts
   `could not resolve stream: <reason>`.

The FRB surface changed accordingly:

| Rust | Dart | Change |
|---|---|---|
| `open_progressive_stream(video_id, cache_path) -> anyhow::Result<u64>` | `Future<BigInt> openProgressiveStream(...)` | The resolution is **awaited** — a refused track is an error, not a handle that never plays. The download still runs on its own task, so playback still starts before the track is fully fetched. |
| `download_to_file(video_id, output_path) -> anyhow::Result<()>` | `Future<void> downloadToFile(...)` | New. Replaces `yt-dlp`. |

> The `prefer_high_quality` parameter was removed from both: the picker
> now always takes the highest-bitrate AAC, so there was nothing left to
> toggle. The setting was retired at the same time.

`FoucaBridge::open_stream` also forwards `cache_path` now (it used to
pass `String::new()`, silently dropping the cache write-through).

## Test coverage added in this phase

| Test | What it proves |
|---|---|
| `the_conversion_saturates_instead_of_wrapping` | The I16/U16 conversion clamps instead of wrapping. |
| `the_conversion_round_trips_the_sign` | The conversion preserves the sign of a sample. |
| `the_output_config_picks_a_preferred_rate` | The config pick follows the documented order. |
| `the_output_config_prefers_f32_over_i16` | F32 wins when the device offers both. |
| `the_output_config_falls_back_to_i16` | An S16-only device is usable. |
| `the_output_config_reports_an_unsupported_device` | A device with no usable format errors out clearly. |
| `a refused track reports the reason instead of failing silently` (Dart) | The native resolver's reason reaches the Dart side as an exception message. |

## Known limitations after Phase 2

- The output-format conversion covers F32/I16/U16 only (see the
  `ponytail:` note above).
- The crossfade is still equal-power but linear in time (see Phase 1).
- The speed change still shifts the pitch by frame repetition.
- The InnerTube fingerprints will rot. There is no second resolver behind
  them any more, so a fingerprint break shows up as a clear error
  message rather than a silent skip.
- Bit-perfect output is still out of reach through `cpal` — see the
  matrix at the top of this document.
