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
//! ffmpeg -f lavfi -i "sine=frequency=440:duration=3:sample_rate=44100" \
//!     -c:a libmp3lame /tmp/fouca_test/test.mp3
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

/// A track that reports its loudness has to be turned up or down.
///
/// This is the loudness evening the InnerTube client makes possible: the
/// player answer says how loud the track is, and the engine applies the
/// difference so a quiet track is not quieter than a loud one.
#[test]
fn the_track_loudness_is_applied() {
    let Some(path) = asset("test.mp3") else {
        eprintln!("skipping: /tmp/fouca_test/test.mp3 not generated");
        return;
    };

    let bytes = std::fs::read(&path).expect("the test file should read");

    // The same file, once without a loudness report and once with a
    // 6 dB gain, decoded through the streaming path.
    let decode_with_loudness = |loudness: Option<f64>| -> f32 {
        let buffer = fouca::stream::StreamBuffer::new();
        buffer.set_total(bytes.len() as u64);
        buffer.set_loudness_db(loudness);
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
    let loud = decode_with_loudness(Some(6.0));

    // 6 dB is twice the amplitude.
    let ratio = loud / flat;
    assert!(
        (1.8..=2.2).contains(&ratio),
        "a 6 dB gain should double the amplitude, got {ratio}"
    );
}
