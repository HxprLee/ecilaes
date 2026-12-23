![](assets/icons/foreground.png)

# Ecilaes

**A local-first, cross-platform music player.**

![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)
![Platform: Android | Linux | Windows](https://img.shields.io/badge/Platform-Android%20%7C%20Linux%20%7C%20Windows-green.svg)
![Built with Flutter](https://img.shields.io/badge/Built%20with-Flutter-02569B.svg?logo=flutter)



![Preview](/.previews/image.png)

Ecilaes is a music player built with Flutter that seamlessly unifies your local music library and YouTube Music.

## Features

* **Synced lyrics**: fetched from LRClib, BetterLyrics and KuGou with optional Romanization for international tracks.
* **Dynamic Theming:** Extracts a primary color palette from the currently playing album art to dynamically theme the entire application using `palette_generator` (when using Material 3 Color Style).
* **Color Style:** Choose between Material 3 or "eclipx" color.
* **YouTube Music integration**: Integrate with YouTube Music as an online music provider, with sign-in support.
* **Last.fm integration**: scrobbling for the nerds out there
* **Highly Configurable:** Drag-and-drop to reorder player bar actions, context menu items, and sidebar navigation links. Customize text scales, background blur, and more.
* And more...

### Platform Integrations

* **Android:** Comes with a custom-built Kotlin Home Screen Widget, showing the current playing track.
* **Desktop (Linux/Windows):** Custom Windows controls (CSD), system tray integration, single-instance locking, translucent window backgrounds (acrylic blur), and Discord Rich Presence.
* **Scrobbling:** Integrated Last.fm scrobbling support.

### Playback engine

Audio is now decoded and played by `fouca`, a pure-Rust engine (`symphonia` + `cpal` + `rubato` + `lofty`) that lives in [`rust/fouca/`](rust/fouca) and is exposed to Dart through `flutter_rust_bridge`, in favor of `just_audio`. It is the **only** playback engine now.
`fouca` also resolves YouTube streams with its native InnerTube client now, replacing `yt-dlp`.

> **The native library must be built before the app can play anything.** A bundle without `libfouca.so` / `fouca.dll` starts fine and then fails on the first track. See [Building from source](#building-from-source).

## Getting Started

### Prerequisites

| Requirement | Version | Notes |
|---|---|---|
| [Flutter SDK](https://docs.flutter.dev/get-started/install) | **3.47.0+** stable | Hard floor: `material_ui` requires it.|
| [Rust](https://rustup.rs) | 1.99+ stable | Needed to build the `fouca` engine. |
| [cargo-ndk](https://github.com/rust-lang/cargo-ndk) | 4.x | Android cross-compilation only. `cargo install cargo-ndk --locked` |
| **Android:** Android SDK | NDK `28.2.13676358` | Must match `flutter.ndkVersion` in `android/app/build.gradle.kts`. |
| **Android:** JDK | **≤ 25** | JDK 27 breaks the Gradle Kotlin DSL (`Unsupported class file major version 71`). |
| **Linux:** Clang, CMake, Ninja, `pkg-config`, `libgtk-3-dev`, `libasound2-dev` | — | `libasound2-dev` is required by `cpal`'s ALSA backend. |
| **Linux:** `appimagetool` | — | Only needed to package the AppImage. |
| **Linux:** `makepkg` (pacman) | — | Only needed to build the Arch package with `scripts/build_arch_pkg.sh`. |
| **Windows:** Visual Studio Build Tools (C++), Inno Setup | — | The MSVC toolchain builds `fouca.dll`; Inno Setup packages the installer. |

> **Use Flutter 3.50.2 or newer on Linux/Wayland.** Flutter 3.50.1 keeps the Wayland subsurface synchronized, so the window shows a stale, mis-sized surface during a resize (a visible flicker). The fix landed in upstream Flutter [#197353](https://github.com/flutter/flutter/pull/197353) and ships in **3.50.2**.

### Building from source

```bash
git clone https://github.com/hxprlee/ecilaes.git
cd ecilaes
flutter pub get
```

#### 1. Build the native engine

This step is **mandatory** — the engine is the only playback path.

```bash
# Linux / macOS host build (also copies the library into an existing bundle)
bash scripts/build_fouca.sh --release

# Android (all three ABIs → android/app/src/main/jniLibs/<abi>/)
bash scripts/build_fouca.sh --android --release
```

The library lands where the app looks for it:

| Platform | Destination |
|---|---|
| Linux | `build/linux/x64` / `build/linux/arm64` → `release/bundle/lib/libfouca.so` |
| macOS | `build/macos/.../bundle/lib/libfouca.dylib` |
| Windows | `build/windows/x64/runner/Release/fouca.dll` |
| Android | `android/app/src/main/jniLibs/<abi>/libfouca.so` |

> On **Windows** the DLL must sit next to `ecilaes.exe` — that is the directory `LoadLibrary` searches. Copying it into `runner/lib/` does not work.

#### 2. Build the app

```bash
# Android — universal APK
flutter build apk --release

# Android — split APKs (arm64-v8a, armeabi-v7a, x86_64)
flutter build apk --release --split-per-abi

# Linux — release bundle
flutter build linux --release
bash scripts/build_fouca.sh --release   # copy the engine into the bundle

# Windows — release bundle + installer
flutter build windows --release
bash scripts/build_fouca.sh --release   # copy fouca.dll next to ecilaes.exe
iscc windows/setup.iss /DMyAppVersion=<version> /DSourceDir="<repo>\build\windows\x64\runner\Release"
```

`scripts/build_fouca.sh` copies the library into whatever bundle it finds, so the only manual step on Windows is building the Rust target with the MSVC toolchain:

```powershell
cargo build --release --manifest-path rust/fouca/Cargo.toml --target x86_64-pc-windows-msvc
copy rust\fouca\target\x86_64-pc-windows-msvc\release\fouca.dll build\windows\x64\runner\Release\
```

#### 3. Run it

```bash
flutter run
```

### One-shot release build

`scripts/build_all.sh` does the whole Android + Linux pipeline — the engine, the APKs, the AppImage, and a release tarball:

```bash
bash scripts/build_all.sh                  # APK + AppImage + tarball (x86_64 host)
bash scripts/build_all.sh --skip-android   # AppImage + tarball only
```

Output lands in `build/release/`, named for the **host** architecture
(`x86_64` or `aarch64`) — the Flutter tool cannot cross-build Linux, so an
aarch64 release has to run on an aarch64 machine.

`scripts/build_arch_pkg.sh` turns either the release tarball or a local bundle
into an Arch Linux package (installs under `/opt/ecilaes`, adds
`/usr/bin/ecilaes`, a desktop entry, and an icon):

```bash
bash scripts/build_arch_pkg.sh --tarball build/release/Ecilaes-<ver>-x86_64.tar.gz
bash scripts/build_arch_pkg.sh --bundle build/linux/arm64/release/bundle --arch aarch64
```

CI produces both architectures: `ubuntu-latest` for x86_64 and
`ubuntu-22.04-arm` for aarch64 (glibc 2.35 floor), plus an Arch package for
each.

### Troubleshooting

| Symptom | Cause |
|---|---|
| *"the fouca native library is missing — run scripts/build_fouca.sh"* | The engine was not built, or it was not copied next to the executable. |
| Playback is silent on Linux | The engine picked a config the device cannot actually play. Check that `libasound2-dev` is installed and that the ALSA device is not busy — `aplay -l` lists the usable devices. |
| Gradle fails with `Unsupported class file major version 71` | JDK 27. Point `JAVA_HOME` at a JDK 25 or older. |
| `requires libraries and applications ... compile against version 37` | `compileSdk` must be 37. |
| Android build cannot find the NDK | Install NDK `28.2.13676358` and export `ANDROID_NDK_HOME`. |
| Window flickers during a resize (Linux/Wayland) | Flutter < 3.50.2. Upgrade. |

## 📄 License

This project is licensed under the GNU General Public License v3.0 - see [LICENSE](LICENSE) for details.

## Credits

- [Mochy Desktop](https://github.com/ryukeicii/Mochy-Desktop): for the rust audio engine and innertube as references and as a base for `fouca` audio engine
- [Mochy Music](https://github.com/realidkroo/Mochy-Music): for features inspiration and references for rust reimplementations
`(These are my goat)`
- [Symphony](https://github.com/pdeljanov/Symphonia), [Rubato](https://github.com/HEnquist/rubato/) and [cpal](https://github.com/RustAudio/cpal): audio decoding, resampling and playback
- [lofty](https://github.com/Serial-ATA/lofty-rs): read song's metadata
- [DSEE HX RE](https://github.com/x1aoqv/DSEE_HX_RE): the original reverse-engineered DSEE HX implementation 
