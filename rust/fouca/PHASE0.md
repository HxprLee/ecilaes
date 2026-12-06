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
| Linux (x86_64-unknown-linux-gnu) | builds | `cargo build` clean, 10/10 tests pass |
| Android (aarch64, armv7, x86_64) | targets added | `rustup target add` done; NDK build pending Phase 1 |
| Windows | target not installed | toolchain unavailable on this Linux host |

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

`innertube.rs` replaces the `yt-dlp` dependency for *resolution* (the Dart
side keeps yt-dlp as a fallback).

- `YouTubeClient` holds every value that rots when YouTube changes its
  API: the client name, the version, the id, the user agent and the device
  details. `WEB_REMIX`, `WEB`, `VISION_OS` and `IPAD_OS` live there.
- `ensure_visitor_data` scrapes the visitor token out of
  `music.youtube.com/sw.js_data` (the answer starts with a five byte XSSI
  prefix, which is stripped).
- `post` builds the `context` block and the `X-Goog-*` headers.
- `pick_stream` prefers AAC in an MP4 over Opus in a WebM, and reads the
  bitrate, the loudness and the content length.
- `stream` tries `VISION_OS` then `IPAD_OS`, resetting the visitor data
  once when a bot check comes back.

The `loudnessDb` from the player answer feeds the engine's gain, so a
streaming track is evened out against the others.

**Keeping it alive:** the fingerprints rot. That is why they all live in
one struct and why the Dart side keeps the yt-dlp path — a breakage
degrades rather than bricks streaming.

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
cache behaves exactly as it does for the MPV path. The bytes land in a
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

`PlaybackBackend` gained the engine capabilities:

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
`reverbRoomSize`, `reverbDamping`, `preferHighQualityStream`), all with the
standard setter + `shared_preferences` persistence. An `effect()` in
`audio_signal.dart` pushes them into the handler.

## Test coverage

| Test | What it proves |
|---|---|
| `ring_keeps_every_sample_in_order` | The ring never drops or reorders a sample. |
| `ring_capacity_covers_one_decode_chunk` | The ring is big enough for one decode chunk. |
| `reads_wait_for_bytes_still_on_their_way` | The reader blocks until the bytes arrive. |
| `a_failed_download_reports_the_failure` | A failed download surfaces as a read error. |
| `the_client_context_has_the_shape_youtube_expects` | The InnerTube context JSON has the right shape (no network). |
| `the_stream_picker_prefers_aac` | AAC wins over Opus. |
| `a_changed_total_stops_the_download` | The size guard stops a swapped file. |
| `the_overlap_keeps_the_power_constant` | The equal-power overlap never dips. |
| `a_gapless_transition_adds_up` | Gapless produces the sum of both tracks. |
| `a_changed_device_is_noticed` | The device comparison the recovery relies on. |
| `the_position_survives_a_rebuild` | The playhead survives the output being rebuilt. |
| `decodes_while_the_stream_is_still_arriving` | The decoder produces samples before the download ends. |
| `the_track_loudness_is_applied` | The reported loudness reaches the output. |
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

