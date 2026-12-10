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

//! Prints the average spectrum of a file with DSEE HX off and on, so the
//! difference is visible as numbers instead of only audible.
//!
//! ```sh
//! cargo run --release --example dsee_spectrum -- path/to/song.mp3
//! ```
//!
//! Each row is one band, in dB relative to the loudest band of the dry
//! signal. The last column is the change DSEE made.

use fouca::core::DecodeSession;
use fouca::dsee::DseeHx;

/// The FFT size for the analysis window.
const N: usize = 1024;

/// A minimal radix-2 FFT, enough for this diagnostic.
fn fft(re: &mut [f64], im: &mut [f64], inverse: bool) {
    let n = re.len();
    let mut j = 0usize;
    for i in 1..n {
        let mut bit = n >> 1;
        while j & bit != 0 {
            j ^= bit;
            bit >>= 1;
        }
        j |= bit;
        if i < j {
            re.swap(i, j);
            im.swap(i, j);
        }
    }
    let sign = if inverse { 1.0 } else { -1.0 };
    let mut len = 2;
    while len <= n {
        let angle = sign * 2.0 * std::f64::consts::PI / len as f64;
        let (wr, wi) = (angle.cos(), angle.sin());
        let mut i = 0;
        while i < n {
            let (mut cr, mut ci) = (1.0f64, 0.0f64);
            for k in 0..len / 2 {
                let (ur, ui) = (re[i + k], im[i + k]);
                let (vr, vi) = (
                    re[i + k + len / 2] * cr - im[i + k + len / 2] * ci,
                    re[i + k + len / 2] * ci + im[i + k + len / 2] * cr,
                );
                re[i + k] = ur + vr;
                im[i + k] = ui + vi;
                re[i + k + len / 2] = ur - vr;
                im[i + k + len / 2] = ui - vi;
                let next = cr * wr - ci * wi;
                ci = cr * wi + ci * wr;
                cr = next;
            }
            i += len;
        }
        len <<= 1;
    }
    if inverse {
        for v in re.iter_mut() {
            *v /= n as f64;
        }
        for v in im.iter_mut() {
            *v /= n as f64;
        }
    }
}

/// The mean magnitude spectrum of `mono`, one value per band.
fn spectrum(mono: &[f32], sample_rate: u32) -> Vec<f64> {
    let bins = N / 2;
    let mut acc = vec![0.0f64; bins];
    let mut frames = 0usize;
    let mut re = vec![0.0f64; N];
    let mut im = vec![0.0f64; N];
    let mut pos = 0;
    while pos + N <= mono.len() {
        for k in 0..N {
            // Hann window.
            let w = 0.5 - 0.5 * (2.0 * std::f64::consts::PI * k as f64 / N as f64).cos();
            re[k] = mono[pos + k] as f64 * w;
            im[k] = 0.0;
        }
        fft(&mut re, &mut im, false);
        for k in 0..bins {
            acc[k] += (re[k] * re[k] + im[k] * im[k]).sqrt();
        }
        frames += 1;
        pos += N;
    }
    if frames > 0 {
        for v in acc.iter_mut() {
            *v /= frames as f64;
        }
    }
    let _ = sample_rate;
    acc
}

fn main() {
    let path = match std::env::args().nth(1) {
        Some(p) => p,
        None => {
            eprintln!("usage: dsee_spectrum <file>");
            std::process::exit(2);
        }
    };

    let mut session = match DecodeSession::open(&path) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("could not open {path}: {e}");
            std::process::exit(1);
        }
    };
    let sample_rate = session.sample_rate;
    let channels = session.channels.max(1) as usize;

    // Decode a few seconds, downmixed to mono.
    let want = (sample_rate as usize * 4).max(N * 8);
    let mut mono: Vec<f32> = Vec::with_capacity(want);
    let mut buf = vec![0.0f32; 4096 * channels];
    while mono.len() < want {
        let n = match session.decode_next(&mut buf) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) => {
                eprintln!("decode failed: {e}");
                break;
            }
        };
        for frame in buf[..n].chunks_exact(channels) {
            mono.push(frame.iter().sum::<f32>() / channels as f32);
        }
    }
    if mono.is_empty() {
        eprintln!("nothing decoded");
        std::process::exit(1);
    }

    let dry = spectrum(&mono, sample_rate);

    let mut dsee = DseeHx::new(sample_rate, 1);
    let mut wet = mono.clone();
    dsee.process_interleaved(&mut wet);
    let wet = spectrum(&wet, sample_rate);

    let peak = dry.iter().cloned().fold(0.0f64, f64::max).max(1e-12);
    println!(
        "{} Hz, {} ch, {:.2} s analysed",
        sample_rate,
        channels,
        mono.len() as f64 / sample_rate as f64
    );
    println!(
        "{:>8} {:>9} {:>9} {:>9}  {}",
        "Hz", "dry dB", "dsee dB", "delta", "dsee level"
    );
    let bins = dry.len();
    let mut last_print = 0.0f64;
    for k in 1..bins {
        let hz = k as f64 * sample_rate as f64 / N as f64;
        let step = if hz < 2000.0 { 500.0 } else { 1000.0 };
        if hz - last_print < step {
            continue;
        }
        last_print = hz;
        let d = 20.0 * (dry[k] / peak).max(1e-12).log10();
        let w = 20.0 * (wet[k] / peak).max(1e-12).log10();
        // 40 columns over the 100 dB below full scale.
        let bar = ((w + 100.0) / 100.0 * 40.0).clamp(0.0, 40.0) as usize;
        println!(
            "{hz:>8.0} {d:>9.1} {w:>9.1} {:>+9.1}  {}",
            w - d,
            "#".repeat(bar)
        );
    }
}
