# Vendored `just_audio_media_kit`

This is a copy of [`just_audio_media_kit` 2.1.0](https://pub.dev/packages/just_audio_media_kit),
vendored so the app can point mpv's demuxer cache at a writable directory.

## Why

`media_kit` hardcodes `cache-on-disk: yes` for the native backend. mpv's
`demuxer-cache-dir` then defaults to an empty path, and the FFmpeg `cache:`
protocol fails on every file load:

```
MPV: [error] lavf: Failed to create file cache.
```

Playback is unaffected — only the log is spammed — but upstream exposes no
hook for the option: `PlayerConfiguration` has no cache-directory field, and
`NativePlayer` builds its pre-init option map privately.

## The patch

`JustAudioMediaKit.demuxerCacheDir` is a new `static String?`. When set,
`MediaKitPlayer` passes it to mpv through `setProperty(_player,
'demuxer-cache-dir', ...)`, mirroring how the package already handles
`prefetchPlaylist`.

```dart
final cacheDir = JustAudioMediaKit.demuxerCacheDir;
if (cacheDir != null && cacheDir.isNotEmpty) {
  setProperty(_player, 'demuxer-cache-dir', cacheDir);
}
```

The app sets it in `lib/main.dart` before `JustAudioMediaKit.ensureInitialized()`.

## Removing this

If upstream adds a cache-directory option to `PlayerConfiguration`, drop the
`dependency_overrides` entry in `pubspec.yaml`, delete this directory, and
switch to the upstream API.
