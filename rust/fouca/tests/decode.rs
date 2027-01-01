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

//! Integration tests that decode real audio files.
//!
//! These tests need sample files. Generate them with:
//!
//! ```sh
//! mkdir -p /tmp/fouca_test
//! ffmpeg -y -f lavfi -i "sine=frequency=440:duration=2:sample_rate=48000" \
//!     -ac 2 -c:a flac /tmp/fouca_test/test.flac
//! ffmpeg -y -f lavfi -i "sine=frequency=440:duration=3:sample_rate=44100" \
//!     -ac 2 -c:a libmp3lame /tmp/fouca_test/test.mp3
//! ffmpeg -y -f lavfi -i "sine=frequency=440:duration=2:sample_rate=44100" \
//!     -ac 2 -c:a aac /tmp/fouca_test/test_stereo.m4a
//! ```
//!
//! The tests skip themselves when the files are absent so the suite still
//! passes on a machine without ffmpeg.

use fouca::core::DecodeSession;
use fouca::dsp::DspParams;

/// Returns the path to a test asset, or `None` when it is missing.
fn asset(name: &str) -> Option<String> {
    let path = format!("/tmp/fouca_test/{name}");
    if std::path::Path::new(&path).exists() {
        Some(path)
    } else {
        None
    }
}

/// Estimates the fundamental frequency of a mono signal by counting the
/// zero crossings.
fn estimate_freq(data: &[f32], sample_rate: u32) -> f32 {
    let mut crossings = 0usize;
    for i in 1..data.len() {
        if (data[i - 1] < 0.0) != (data[i] < 0.0) {
            crossings += 1;
        }
    }
    if crossings < 2 {
        return 0.0;
    }
    (crossings as f32 - 1.0) * sample_rate as f32 / 2.0 / (data.len() as f32 - 1.0)
}

/// Decodes a whole file and returns the mono-mixed samples.
fn decode_mono(path: &str, speed: f32, sync_pitch: bool, pitch_cents: f32) -> (Vec<f32>, u32) {
    let mut session = DecodeSession::open(path).expect("mp3 should open");
    let channels = session.channels as usize;
    let sample_rate = session.sample_rate;

    session.set_speed(speed);
    let mut params = DspParams::default();
    params.speed = speed;
    params.pitch_cents = pitch_cents;
    params.sync_pitch = sync_pitch;
    session.set_dsp_params(params);

    let mut buffer = vec![0.0f32; 4096 * channels];
    let mut mono = Vec::new();
    loop {
        let written = session.decode_next(&mut buffer).expect("decode should work");
        if written == 0 {
            break;
        }
        for f in 0..written / channels {
            let mut sum = 0.0f32;
            for c in 0..channels {
                sum += buffer[f * channels + c];
            }
            mono.push(sum / channels as f32);
        }
    }

    (mono, sample_rate)
}

/// Counts the blocks that are played again right after they were played.
///
/// The blocks are content-addressed, so two blocks with the same hash are
/// the same audio. A decoder that replays a spent packet produces a real
/// duplicate, which is what the stutter was.
///
/// A pure sine wave is genuinely periodic, so its blocks repeat
/// themselves — a 440 Hz wave at 48 kHz has a period of 109.09 frames,
/// and the 1024-frame blocks come back every 75 blocks. Those are in the
/// source, not in the output, so they are not a replay. A replay is a
/// block that comes back *immediately*, which is what a decoder that
/// resumes on a spent packet produces.
fn count_replayed_blocks(samples: &[f32], block: usize) -> (usize, usize) {
    let blocks = samples.len() / block;
    let mut last_seen: std::collections::HashMap<u64, usize> = std::collections::HashMap::new();
    let mut replays = 0usize;

    for b in 0..blocks {
        let slice = &samples[b * block..(b + 1) * block];
        // A cheap content hash: the sum of the samples and their squares
        // is enough to tell two different blocks apart.
        let mut hash = 0u64;
        for v in slice {
            hash = hash.wrapping_mul(31).wrapping_add(u64::from(v.to_bits()));
        }
        if let Some(&previous) = last_seen.get(&hash) {
            if b - previous <= 4 {
                replays += 1;
            }
        }
        last_seen.insert(hash, b);
    }

    (replays, blocks)
}
#[test]
fn decodes_mp3_and_reports_duration() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    let session = DecodeSession::open(&path).expect("mp3 should open");

    assert_eq!(session.sample_rate, 44100);
    assert_eq!(session.channels, 2);
    // 3 seconds, allow a small container-level tolerance.
    assert!(
        (2900..=3100).contains(&session.duration_ms),
        "unexpected duration: {}",
        session.duration_ms
    );
}

#[test]
fn decodes_flac() {
    let Some(path) = asset("test.flac") else {
        eprintln!("skipping: /tmp/fouca_test/test.flac not generated");
        return;
    };

    let session = DecodeSession::open(&path).expect("flac should open");

    assert_eq!(session.sample_rate, 48000);
    assert_eq!(session.channels, 2);
    assert!(
        (1900..=2100).contains(&session.duration_ms),
        "unexpected duration: {}",
        session.duration_ms
    );
}

/// An M4A track has to open and decode.
///
/// The MP4 demuxer never states the channel count for AAC — the count
/// lives in the AudioSpecificConfig, which only the decoder parses. So the
/// engine has to ask the decoder, or the track is rejected with "track has
/// no channel count".
#[test]
fn decodes_m4a() {
    let Some(path) = asset("test.m4a") else {
        eprintln!("skipping: /tmp/fouca_test/test.m4a not generated");
        return;
    };

    let mut session = DecodeSession::open(&path).expect("m4a should open");

    assert_eq!(session.sample_rate, 44100);
    assert_eq!(session.channels, 1);

    let channels = session.channels as usize;
    let mut buffer = vec![0.0f32; 4096 * channels];
    let written = session.decode_next(&mut buffer).expect("m4a should decode");

    assert!(written > 0, "the m4a should produce samples");
    assert!(
        buffer[..written].iter().any(|v| *v != 0.0),
        "the decoded m4a should not be silent"
    );
}

/// A stereo M4A track has to report two channels.
#[test]
fn decodes_a_stereo_m4a() {
    let Some(path) = asset("test_stereo.m4a") else {
        eprintln!("skipping: /tmp/fouca_test/test_stereo.m4a not generated");
        return;
    };

    let session = DecodeSession::open(&path).expect("m4a should open");

    assert_eq!(session.channels, 2);
}

#[test]
fn decode_next_fills_the_buffer() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    let mut session = DecodeSession::open(&path).expect("mp3 should open");
    let channels = session.channels as usize;
    let mut buffer = vec![0.0f32; 8192 * channels];

    let written = session.decode_next(&mut buffer).expect("decode should work");

    assert_eq!(written, buffer.len(), "buffer should be filled completely");
    assert!(
        buffer.iter().any(|v| *v != 0.0),
        "decoded audio should not be silent"
    );
}

#[test]
fn decode_next_reaches_the_end_of_the_file() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    let mut session = DecodeSession::open(&path).expect("mp3 should open");
    let channels = session.channels as usize;
    let mut buffer = vec![0.0f32; 4096 * channels];

    let mut total_frames = 0u64;
    loop {
        let written = session.decode_next(&mut buffer).expect("decode should work");
        if written == 0 {
            break;
        }
        total_frames += (written / channels) as u64;
        if total_frames > 44100 * 10 {
            panic!("decode did not terminate");
        }
    }

    // 3 seconds at 44.1 kHz. Gapless trimming removes the MP3 encoder
    // delay and padding, so the result lands slightly under the nominal
    // length.
    let expected = 44100 * 3;
    let ratio = total_frames as f64 / expected as f64;
    assert!(
        (0.85..=1.0).contains(&ratio),
        "decoded {total_frames} frames, expected about {expected}"
    );
}

#[test]
fn speed_changes_the_total_frame_count() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    // Decodes the whole file and returns the total number of output frames.
    fn decode_all(path: &str, speed: f32) -> u64 {
        let mut session = DecodeSession::open(path).expect("mp3 should open");
        session.set_speed(speed);
        let channels = session.channels as usize;
        let mut buffer = vec![0.0f32; 4096 * channels];
        let mut total = 0u64;
        loop {
            let written = session.decode_next(&mut buffer).expect("decode should work");
            if written == 0 {
                break;
            }
            total += (written / channels) as u64;
        }
        total
    }

    let normal = decode_all(&path, 1.0);
    let fast = decode_all(&path, 2.0);
    let slow = decode_all(&path, 0.5);

    // Twice as fast emits about half the frames, half speed about twice.
    assert!(
        fast < normal && normal < slow,
        "unexpected frame counts: fast={fast} normal={normal} slow={slow}"
    );

    let fast_ratio = fast as f64 / normal as f64;
    let slow_ratio = slow as f64 / normal as f64;
    assert!(
        (0.45..=0.55).contains(&fast_ratio),
        "fast ratio out of range: {fast_ratio}"
    );
    assert!(
        (1.9..=2.1).contains(&slow_ratio),
        "slow ratio out of range: {slow_ratio}"
    );
}

#[test]
fn decode_next_preserves_packet_tails_across_calls() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    // A packet holds ~1152 frames, so a 1000-frame chunk always ends
    // mid-packet. The next call must resume inside that packet instead of
    // decoding a fresh one, otherwise the leftover tail is dropped and the
    // track plays too fast with audible skipping.
    let mut session = DecodeSession::open(&path).expect("mp3 should open");
    let channels = session.channels as usize;

    let mut chunk = vec![0.0f32; 1000 * channels];
    let mut total_frames = 0u64;
    loop {
        let written = session.decode_next(&mut chunk).expect("decode should work");
        if written == 0 {
            break;
        }
        total_frames += (written / channels) as u64;
        if total_frames > 44100 * 10 {
            panic!("decode did not terminate");
        }
    }

    // Dropping every packet tail would shorten the track by roughly the
    // per-packet remainder, so the decoded length must stay close to the
    // nominal 3 seconds.
    let expected = 44100 * 3;
    let ratio = total_frames as f64 / expected as f64;
    assert!(
        (0.95..=1.0).contains(&ratio),
        "decoded {total_frames} frames, expected about {expected} (ratio {ratio})"
    );
}

#[test]
fn seek_moves_the_playhead() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    let mut session = DecodeSession::open(&path).expect("mp3 should open");
    session.seek(2000);

    assert_eq!(session.position_ms, 2000);
}

#[test]
fn speed_shifts_the_pitch_when_sync_is_on() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    // The source is a 440 Hz sine. Reading it at twice the rate doubles
    // the pitch, which is the "sync" behaviour of a turntable.
    // `pitch_cents = 0` is exactly what the app sends with sync on: the
    // speed's own shift is the whole pitch change.
    let (mono, rate) = decode_mono(&path, 2.0, true, 0.0);

    // The measurement window skips the algorithm's startup latency.
    let measured = estimate_freq(&mono[8192..], rate);
    assert!(
        (820.0..=940.0).contains(&measured),
        "expected ~880 Hz, measured {measured}"
    );
}

#[test]
fn speed_keeps_the_pitch_when_sync_is_off() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    // With sync off, the pitch is independent of the speed, so the
    // shifter has to undo the pitch the speed produced.
    let (mono, rate) = decode_mono(&path, 2.0, false, 0.0);

    let measured = estimate_freq(&mono[8192..], rate);
    assert!(
        (400.0..=480.0).contains(&measured),
        "the pitch must stay at 440 Hz, measured {measured}"
    );
}

/// With sync off, `pitch_cents` is the absolute target pitch, even at a
/// non-unity speed: the shifter cancels the speed's shift and applies
/// the request. This combination was previously untested (the absolute
/// pitch test only ran at speed 1.0).
#[test]
fn independent_pitch_is_absolute_at_a_non_unity_speed() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    // 1.5x absolute pitch (1200 * log2(1.5) cents) at 2x speed, sync off.
    let cents = (1200.0f64 * 1.5f64.log2()) as f32;
    let (mono, rate) = decode_mono(&path, 2.0, false, cents);

    let measured = estimate_freq(&mono[8192..], rate);
    assert!(
        (620.0..=700.0).contains(&measured),
        "expected ~660 Hz (absolute 1.5x), measured {measured}"
    );
}

/// With sync on, `pitch_cents` composes on top of the speed's own shift:
/// 2x speed plus an octave of extra offset is 4x pitch overall. Locks
/// the contract so a future "always absolute" change is deliberate.
#[test]
fn sync_on_composes_the_pitch_request_with_the_speed() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    let (mono, rate) = decode_mono(&path, 2.0, true, 1200.0);

    let measured = estimate_freq(&mono[8192..], rate);
    assert!(
        (1650.0..=1870.0).contains(&measured),
        "expected ~1760 Hz (2x speed, +1 octave), measured {measured}"
    );
}

#[test]
fn independent_pitch_shifts_the_pitch_on_its_own() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    // One octave up, at the normal speed.
    let (mono, rate) = decode_mono(&path, 1.0, false, 1200.0);

    let measured = estimate_freq(&mono[8192..], rate);
    assert!(
        (820.0..=940.0).contains(&measured),
        "expected ~880 Hz, measured {measured}"
    );
}

/// A track that is still downloading must play before the download ends.
///
/// This is the whole point of the streaming source: the decoder reads from
/// a growing buffer, so the first samples come out long before the last
/// byte arrives.
#[test]
fn decodes_while_the_stream_is_still_arriving() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    let bytes = std::fs::read(&path).expect("the test file should read");

    let buffer = fouca::stream::StreamBuffer::new();
    buffer.set_total(bytes.len() as u64);

    // Feed the file in small pieces, with a pause in the middle so the
    // decoder has to wait.
    let feeder = buffer.clone();
    let feeder_bytes = bytes.clone();
    let t = std::thread::spawn(move || {
        let half = feeder_bytes.len() / 2;
        feeder.push(&feeder_bytes[..half]);
        std::thread::sleep(std::time::Duration::from_millis(300));
        feeder.push(&feeder_bytes[half..]);
        feeder.finish(true);
    });

    let handle = fouca::stream::register(buffer.clone());
    let mut session = fouca::core::DecodeSession::open_source(&fouca::core::SourceKind::Stream(handle))
        .expect("the stream should open");

    let channels = session.channels as usize;
    let mut out = vec![0.0f32; 4096 * channels];
    let decoded = session.decode_next(&mut out).expect("the stream should decode");
    assert!(decoded > 0, "the decoder should produce samples before the download ends");

    // The download is still running at this point.
    assert!(!t.is_finished(), "the download should still be in flight");

    t.join().unwrap();

    // Draining the rest must not fail once the download is done.
    let mut total = decoded;
    loop {
        let decoded = session.decode_next(&mut out).expect("the stream should decode");
        if decoded == 0 {
            break;
        }
        total += decoded;
    }
    assert!(total > 0);
}

/// A fragment stream has no total, so the decoder must not wait for one.
///
/// This is the DASH shape: many small files, no single Content-Length. If
/// `byte_len()` blocked for a total that never arrives, opening the track
/// would hang until the whole download finished, which is the opposite of
/// progressive playback.
#[test]
fn a_fragment_stream_opens_without_a_total() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    let bytes = std::fs::read(&path).expect("the test file should read");

    // No set_total: exactly what the segment fetcher does.
    let buffer = fouca::stream::StreamBuffer::new();
    buffer.push(&bytes);
    buffer.finish(true);

    let handle = fouca::stream::register(buffer.clone());
    let mut session =
        fouca::core::DecodeSession::open_source(&fouca::core::SourceKind::Stream(handle))
            .expect("the stream should open");

    let channels = session.channels as usize;
    let mut out = vec![0.0f32; 4096 * channels];
    let decoded = session.decode_next(&mut out).expect("the stream should decode");
    assert!(decoded > 0, "a stream without a total still decodes");
}

/// A track that reports its loudness has to be turned down.
///
/// YouTube's `loudnessDb` is the boost it *already applied* to the encoded
/// audio, so the stream arrives louder than the target and the engine has
/// to undo that boost. Applying it the other way round added the boost a
/// second time, which drove the signal past full scale and hard-clipped
/// it — the distortion on bass-heavy tracks.
#[test]
fn the_track_loudness_boost_is_undone() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    let bytes = std::fs::read(&path).expect("the test file should read");

    // The same file, once without a loudness report and once with a
    // 6 dB boost, decoded through the streaming path.
    let decode_with_loudness = |loudness: Option<f64>| -> f32 {
        let buffer = fouca::stream::StreamBuffer::new();
        buffer.set_total(bytes.len() as u64);
        buffer.set_loudness(
            loudness.map(|db| (db, fouca::stream::LoudnessMode::UndoAppliedBoost)),
        );
        buffer.push(&bytes);
        buffer.finish(true);

        let handle = fouca::stream::register(buffer.clone());
        let mut session =
            fouca::core::DecodeSession::open_source(&fouca::core::SourceKind::Stream(handle))
                .expect("the stream should open");

        let channels = session.channels as usize;
        let mut out = vec![0.0f32; 4096 * channels];
        let decoded = session.decode_next(&mut out).expect("the stream should decode");
        out[..decoded].iter().fold(0.0f32, |acc, v| acc.max(v.abs()))
    };

    let flat = decode_with_loudness(None);
    let corrected = decode_with_loudness(Some(6.0));

    // 6 dB is half the amplitude: the boost is undone, not repeated.
    let ratio = corrected / flat;
    assert!(
        (0.45..=0.55).contains(&ratio),
        "a 6 dB boost must be undone to half the amplitude, got {ratio}"
    );
}

/// A stream that reports its loudness must not be turned up.
///
/// This is the regression test for the clipping: the engine used to add
/// YouTube's `loudnessDb` on top of audio that already carried it, so a
/// track reported at +6.69 dB came out 2.7x over full scale and every
/// sample past 1.0 was hard-clipped by the device conversion.
#[test]
fn a_reported_loudness_never_boosts_the_signal() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    let bytes = std::fs::read(&path).expect("the test file should read");

    let peak_with = |loudness: Option<f64>| -> f32 {
        let buffer = fouca::stream::StreamBuffer::new();
        buffer.set_total(bytes.len() as u64);
        buffer.set_loudness(
            loudness.map(|db| (db, fouca::stream::LoudnessMode::UndoAppliedBoost)),
        );
        buffer.push(&bytes);
        buffer.finish(true);

        let handle = fouca::stream::register(buffer.clone());
        let mut session =
            fouca::core::DecodeSession::open_source(&fouca::core::SourceKind::Stream(handle))
                .expect("the stream should open");

        let channels = session.channels as usize;
        let mut out = vec![0.0f32; 4096 * channels];
        let decoded = session.decode_next(&mut out).expect("the stream should decode");
        out[..decoded].iter().fold(0.0f32, |acc, v| acc.max(v.abs()))
    };

    let flat = peak_with(None);
    let boosted = peak_with(Some(12.0));

    assert!(
        boosted <= flat,
        "a reported loudness must never raise the peak: {boosted} > {flat}"
    );
}

/// A cached track has to play at the same level as the downloaded one.
///
/// The cached file arrives through the file path, where the player answer
/// is long gone, so the boost YouTube applied travels next to the file in
/// a sidecar. Without it the same track would play 6 dB louder from the
/// cache than it does while it is downloading — the loudness would jump
/// between the first and the second play of a song.
#[test]
fn a_cached_track_gets_the_same_correction_as_a_downloading_one() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    // The peak of the first decoded block, decoded through a path.
    let peak_through = |source: fouca::core::SourceKind| -> f32 {
        let mut session = fouca::core::DecodeSession::open_source(&source)
            .expect("the source should open");
        let channels = session.channels as usize;
        let mut out = vec![0.0f32; 4096 * channels];
        let decoded = session.decode_next(&mut out).expect("the source should decode");
        out[..decoded].iter().fold(0.0f32, |acc, v| acc.max(v.abs()))
    };

    // The progressive path: the loudness travels with the stream.
    let bytes = std::fs::read(&path).expect("the test file should read");
    let buffer = fouca::stream::StreamBuffer::new();
    buffer.set_total(bytes.len() as u64);
    buffer.set_loudness(Some((6.0, fouca::stream::LoudnessMode::UndoAppliedBoost)));
    buffer.push(&bytes);
    buffer.finish(true);
    let handle = fouca::stream::register(buffer.clone());
    let streaming = peak_through(fouca::core::SourceKind::Stream(handle));

    // The cached path: the same file, with the loudness in the sidecar.
    let dir = std::env::temp_dir().join("fouca_cached_loudness_test");
    std::fs::create_dir_all(&dir).expect("the temp dir should be writable");
    let cached = dir.join("track.audio");
    std::fs::copy(&path, &cached).expect("the file should copy");
    std::fs::write(
        fouca::download::loudness_sidecar_path(&cached),
        "6.0\n",
    )
    .expect("the sidecar should write");
    let from_cache = peak_through(fouca::core::SourceKind::File(
        cached.to_string_lossy().into_owned(),
    ));

    assert!(
        (streaming - from_cache).abs() < 1e-4,
        "the cached track plays at {from_cache}, the downloading one at {streaming}"
    );

    let _ = std::fs::remove_dir_all(&dir);
}

/// The decoded audio must not repeat itself.
///
/// The decoder used to leave the frame count of a spent packet behind,
/// so the next call resumed on a packet that had already been played and
/// re-emitted it from the start. A quarter of every FLAC and AAC track
/// was a repeat of audio that had already been heard — the stutter.
#[test]
fn the_decoded_audio_does_not_repeat_itself() {
    for name in ["test.flac", "test_stereo.m4a", "test.mp3"] {
        let Some(path) = asset(name) else {
            eprintln!("skipping: /tmp/fouca_test/{name} not generated");
            continue;
        };

        let (mono, rate) = decode_mono(&path, 1.0, true, 0.0);

        // The blocks are 1024 frames, which is the packet size of FLAC
        // and AAC. A replay is a block that comes back right after it
        // was played — see `count_replayed_blocks`.
        let (replays, blocks) = count_replayed_blocks(&mono, 1024);

        assert_eq!(
            replays, 0,
            "{name}: {replays} of {blocks} blocks were replayed right after they were played"
        );

        // The duration must match the file too: the replay made the track
        // a third longer.
        let seconds = mono.len() as f32 / rate as f32;
        let expected = if name.ends_with(".mp3") { 3.0 } else { 2.0 };
        assert!(
            (seconds - expected).abs() < 0.1,
            "{name}: decoded {seconds:.3}s, expected about {expected}s"
        );
    }
}

/// The decoded length must match the file, frame for frame.
///
/// This is the ratio check that catches a replay: the emitted frames
/// divided by the frames the file holds has to be 1.0.
#[test]
fn the_decoded_length_matches_the_file() {
    for (name, rate, expected) in [
        ("test.flac", 48000u32, 96000usize),
        // The AAC track holds 88 packets of 1024 frames. ffmpeg trims the
        // encoder's 1024-frame priming delay through the MP4 edit list
        // (`elst`), so its own output is 88200 frames — but the media
        // data in the file is 90112 frames, which is what a decoder has
        // to produce. Symphonia parses the edit list and does not apply
        // it, so the priming delay stays in the output.
        ("test_stereo.m4a", 44100, 90112),
    ] {
        let Some(path) = asset(name) else {
            eprintln!("skipping: /tmp/fouca_test/{name} not generated");
            continue;
        };

        let (mono, actual_rate) = decode_mono(&path, 1.0, true, 0.0);
        assert_eq!(actual_rate, rate, "{name}: unexpected sample rate");

        let actual_frames = mono.len();
        let ratio = actual_frames as f64 / expected as f64;

        assert!(
            (0.995..=1.005).contains(&ratio),
            "{name}: decoded {actual_frames} frames, expected about {expected} (ratio {ratio})"
        );
    }
}

/// The session's sample rate has to be the decoder's rate.
///
/// HE-AAC (`mp4a.40.5`) declares 44100 Hz in the container but carries a
/// 22050 Hz core, and `symphonia-codec-aac` has no SBR, so it decodes the
/// core only. Trusting the container made the track play at twice its
/// speed.
#[test]
fn the_session_rate_is_the_decoder_rate() {
    let Some(path) = asset("test_stereo.m4a") else {
        eprintln!("skipping: /tmp/fouca_test/test_stereo.m4a not generated");
        return;
    };

    let mut session = DecodeSession::open(&path).expect("m4a should open");

    // Decode enough for the decoder to have published its spec.
    let channels = session.channels as usize;
    let mut buffer = vec![0.0f32; 4096 * channels];
    session.decode_next(&mut buffer).expect("m4a should decode");

    // The AAC decoder reads the rate out of the AudioSpecificConfig, so
    // the session has to agree with it.
    assert_eq!(
        session.sample_rate, 44100,
        "the session rate must be the decoder's rate"
    );
}

/// The pitch has to land on the requested value, for both sync settings.
///
/// The engine used to discard the pitch request when sync was on — and
/// sync is on by default — so the slider did nothing. With sync off the
/// shifter has to undo the speed's own pitch shift and apply the
/// request on top.
#[test]
fn the_pitch_lands_on_the_requested_value() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    // The slider's divisions: 0.5x to 2.0x in 7 steps.
    for (pitch, expected_hz) in [(0.5f64, 220.0), (0.75, 330.0), (1.5, 660.0), (2.0, 880.0)] {
        // Cents, not octaves: 1200 * log2(ratio). The formula used to
        // compute octaves, so a "half an octave down" request was 12
        // cents and the slider did nothing.
        let cents = (1200.0 * pitch.log2()) as f32;

        for sync in [true, false] {
            let (mono, rate) = decode_mono(&path, 1.0, sync, cents);
            let measured = estimate_freq(&mono[8192..], rate);

            // The zero-crossing count is coarse at low frequencies: at
            // 220 Hz one period spans 200 samples, so the measurement
            // carries a few percent of error.
            let tolerance = expected_hz * 0.08;
            assert!(
                (measured - expected_hz).abs() <= tolerance,
                "pitch {pitch} (sync={sync}): expected ~{expected_hz} Hz, measured {measured} Hz"
            );
        }
    }
}

/// A pause has to be resumable.
///
/// The engine only moved from `Ready` to `Playing`, so a `Paused` engine
/// never became `Playing` again: the sound came back but the state did
/// not, and every control the user pressed looked like it did nothing.
#[test]
fn a_pause_can_be_resumed() {
    use fouca::core::EngineState;

    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    let engine = fouca::core::FoucaEngine::new().expect("the engine should start");

    engine.load(&path);

    // The commands travel over a channel, so the worker has not seen
    // them yet when `play()` returns. The state is waited for instead
    // of being read immediately — a race here would make the test
    // flaky rather than the engine wrong.
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    while engine.state() != EngineState::Playing && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    assert_eq!(
        engine.state(),
        EngineState::Playing,
        "the engine never started playing"
    );

    engine.pause();

    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    while engine.state() != EngineState::Paused && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    assert_eq!(engine.state(), EngineState::Paused, "the engine never paused");

    // The resume is the whole point: a `Paused` engine has to be able to
    // become `Playing` again.
    engine.play();

    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    while engine.state() != EngineState::Playing && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    assert_eq!(
        engine.state(),
        EngineState::Playing,
        "the engine never resumed: the resume was dropped"
    );

    // The state is also observable through the events.
    let events = engine.drain_events();
    let states: Vec<EngineState> = events
        .iter()
        .filter_map(|e| match e {
            fouca::core::AudioEvent::State(s) => Some(*s),
            _ => None,
        })
        .collect();

    assert!(
        states.contains(&EngineState::Paused) && states.contains(&EngineState::Playing),
        "the engine never reported the pause/resume: {states:?}"
    );
}

/// Writes a 16-bit stereo WAV holding a 1 kHz sine at `amplitude`.
fn write_sine_wav(path: &std::path::Path, sample_rate: u32, secs: f32, amplitude: f32) {
    let frames = (sample_rate as f32 * secs) as u32;
    let data_len = frames * 4;
    let mut bytes = Vec::with_capacity(44 + data_len as usize);
    bytes.extend_from_slice(b"RIFF");
    bytes.extend_from_slice(&(36 + data_len).to_le_bytes());
    bytes.extend_from_slice(b"WAVEfmt ");
    bytes.extend_from_slice(&16u32.to_le_bytes());
    bytes.extend_from_slice(&1u16.to_le_bytes()); // PCM
    bytes.extend_from_slice(&2u16.to_le_bytes());
    bytes.extend_from_slice(&sample_rate.to_le_bytes());
    bytes.extend_from_slice(&(sample_rate * 4).to_le_bytes());
    bytes.extend_from_slice(&4u16.to_le_bytes());
    bytes.extend_from_slice(&16u16.to_le_bytes());
    bytes.extend_from_slice(b"data");
    bytes.extend_from_slice(&data_len.to_le_bytes());
    for i in 0..frames {
        let v = amplitude
            * (2.0 * std::f32::consts::PI * 1000.0 * i as f32 / sample_rate as f32).sin();
        let s = (v * i16::MAX as f32) as i16;
        bytes.extend_from_slice(&s.to_le_bytes());
        bytes.extend_from_slice(&s.to_le_bytes());
    }
    std::fs::write(path, bytes).unwrap();
}

/// Decodes a file with normalization set as given and returns the RMS of
/// its last second.
fn tail_rms(path: &str, normalization: bool, target_lufs: f32) -> f32 {
    let mut session = DecodeSession::open(path).expect("wav should open");
    let channels = session.channels as usize;
    let sample_rate = session.sample_rate as usize;
    let mut params = DspParams::default();
    params.normalization_enabled = normalization;
    params.target_lufs = target_lufs;
    session.set_dsp_params(params);

    let mut buffer = vec![0.0f32; 4096 * channels];
    let mut all = Vec::new();
    loop {
        let written = session.decode_next(&mut buffer).expect("decode should work");
        if written == 0 {
            break;
        }
        all.extend_from_slice(&buffer[..written]);
    }
    let tail = &all[all.len().saturating_sub(sample_rate * channels)..];
    (tail.iter().map(|s| s * s).sum::<f32>() / tail.len() as f32).sqrt()
}

/// An untagged local file is measured and brought to the target loudness,
/// and switching normalization off restores the original level.
///
/// This is the regression for the toggle that had no audible effect: the
/// gain used to stay at 0 dB for every track without ReplayGain tags.
#[test]
fn normalization_changes_an_untagged_track() {
    let dir = std::env::temp_dir().join(format!("fouca_norm_{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("loud.wav");
    // A 1 kHz stereo sine at -8 dBFS reads about -8 LUFS.
    write_sine_wav(&path, 48_000, 5.0, 10f32.powf(-8.0 / 20.0));
    let path = path.to_str().unwrap();

    let off = tail_rms(path, false, -20.0);
    let on = tail_rms(path, true, -20.0);
    let delta_db = 20.0 * (on / off).log10();
    assert!(
        (delta_db + 12.0).abs() < 0.5,
        "normalization moved the level by {delta_db:.2} dB, expected about -12"
    );

    let _ = std::fs::remove_dir_all(&dir);
}

/// Writes a 16-bit stereo WAV holding sequential 1 kHz sine segments.
fn write_segmented_sine_wav(
    path: &std::path::Path,
    sample_rate: u32,
    segments: &[(f32, f32)], // (secs, amplitude)
) {
    let total_frames: u32 = segments
        .iter()
        .map(|(secs, _)| (sample_rate as f32 * secs) as u32)
        .sum();
    let data_len = total_frames * 4;
    let mut bytes = Vec::with_capacity(44 + data_len as usize);
    bytes.extend_from_slice(b"RIFF");
    bytes.extend_from_slice(&(36 + data_len).to_le_bytes());
    bytes.extend_from_slice(b"WAVEfmt ");
    bytes.extend_from_slice(&16u32.to_le_bytes());
    bytes.extend_from_slice(&1u16.to_le_bytes());
    bytes.extend_from_slice(&2u16.to_le_bytes());
    bytes.extend_from_slice(&sample_rate.to_le_bytes());
    bytes.extend_from_slice(&(sample_rate * 4).to_le_bytes());
    bytes.extend_from_slice(&4u16.to_le_bytes());
    bytes.extend_from_slice(&16u16.to_le_bytes());
    bytes.extend_from_slice(b"data");
    bytes.extend_from_slice(&data_len.to_le_bytes());
    let mut frame_idx = 0u32;
    for (secs, amplitude) in segments {
        let frames = (sample_rate as f32 * secs) as u32;
        for _ in 0..frames {
            let v = amplitude
                * (2.0 * std::f32::consts::PI * 1000.0 * frame_idx as f32 / sample_rate as f32)
                    .sin();
            let s = (v * i16::MAX as f32) as i16;
            bytes.extend_from_slice(&s.to_le_bytes());
            bytes.extend_from_slice(&s.to_le_bytes());
            frame_idx += 1;
        }
    }
    std::fs::write(path, bytes).unwrap();
}

/// Full-track pre-scan integrates past the 30 s live window, and opening
/// a session with that cached LUFS applies the full-track gain from the
/// very first decoded chunk.
#[test]
fn measure_file_lufs_integrates_past_30_seconds() {
    let dir = std::env::temp_dir().join(format!("fouca_prescan_{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("dynamic.wav");
    write_segmented_sine_wav(
        &path,
        48_000,
        &[
            (30.0, 10f32.powf(-26.0 / 20.0)),
            (10.0, 10f32.powf(-6.0 / 20.0)),
        ],
    );
    let path_str = path.to_str().unwrap();

    let lufs = fouca::core::measure_file_lufs(path_str)
        .expect("scan should succeed")
        .expect("signal is audible");
    // The -26 dBFS opening falls below the -10 LU relative gate once the
    // loud final 10 s is included, so integrated loudness lands near -6 LUFS.
    assert!(
        lufs > -10.0 && lufs < -5.0,
        "expected full-track LUFS near -6 dB, got {lufs:.2}"
    );

    let mut session =
        DecodeSession::open_with_loudness(path_str, Some(lufs)).expect("wav should open");
    let mut params = DspParams::default();
    params.normalization_enabled = true;
    params.target_lufs = -14.0;
    session.set_dsp_params(params);

    let mut buf = vec![0.0f32; 4096 * session.channels as usize];
    let n = session.decode_next(&mut buf).expect("decode should work");
    assert!(n > 0);
    let expected_gain = -14.0 - lufs;
    assert!(
        (session.track_gain_db() - expected_gain).abs() < 0.1,
        "expected immediate gain {expected_gain:.2} dB, got {:.2} dB",
        session.track_gain_db()
    );

    let _ = std::fs::remove_dir_all(&dir);
}

/// Upgrading an active untagged session with a trusted full-track LUFS
/// drops the live meter and smoothly slews to the target gain.
#[test]
fn set_trusted_lufs_upgrades_playing_session() {
    let dir = std::env::temp_dir().join(format!("fouca_upgrade_{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("tone.wav");
    write_sine_wav(&path, 48_000, 3.0, 10f32.powf(-10.0 / 20.0));
    let path_str = path.to_str().unwrap();

    let mut session = DecodeSession::open(path_str).expect("wav should open");
    let mut params = DspParams::default();
    params.normalization_enabled = true;
    params.target_lufs = -14.0;
    session.set_dsp_params(params);

    // Initial chunk starts at 0 dB (before 1 s of audible audio is metered).
    let mut buf = vec![0.0f32; 4096 * session.channels as usize];
    assert!(session.decode_next(&mut buf).unwrap() > 0);
    assert!(session.track_gain_db().abs() < 0.01);

    // Mid-stream upgrade to trusted -20 LUFS -> target +6 dB, slewed at 10 dB/s.
    session.set_trusted_lufs(-20.0);
    assert!(session.decode_next(&mut buf).unwrap() > 0);
    let after_one_chunk = session.track_gain_db();
    assert!(
        after_one_chunk > 0.5 && after_one_chunk < 2.0,
        "expected slewed gain near +0.85 dB after one 4096-frame chunk, got {after_one_chunk:.2}"
    );

    // Remaining audio completes the ramp to +6 dB.
    while session.decode_next(&mut buf).unwrap() > 0 {}
    assert!(
        (session.track_gain_db() - 6.0).abs() < 0.1,
        "expected settled gain +6.0 dB, got {:.2}",
        session.track_gain_db()
    );

    let _ = std::fs::remove_dir_all(&dir);
}
