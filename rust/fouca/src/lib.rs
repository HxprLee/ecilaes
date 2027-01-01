mod generated_io; /* AUTO INJECTED BY flutter_rust_bridge. This line may not be accurate, and you can change it according to your needs. */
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

// Fouca — the Ecilaes audio engine core.
// Layering (each stage consumes the previous one):
// ```text
// source -> decoder -> resampler -> dsp chain -> sink
// ```
// Every stage except the decoder is format-agnostic and works on
// interleaved `f32` frames.

pub mod api;
#[cfg(target_os = "android")]
pub mod android;
pub mod core;
pub mod crossfade;
pub mod dsee;
pub mod dsp;
pub mod download;
pub mod innertube;
pub mod innertube_auth;
pub mod innertube_catalog;
pub mod innertube_stream;
pub mod loudness;
pub mod metadata;
pub mod stream;
pub mod wsola;

pub use api::{DspSettings, EngineStatus, FoucaBridge, FoucaEvent, YtCatalogBridge};
pub use core::{AudioConfig, AudioEvent, DecodeSession, EngineState, FoucaEngine, SourceKind, Stats};
pub use dsee::{DseeConfig, DseeHx};
pub use dsp::{DspChain, DspParams, EQ_BAND_FREQUENCIES};
pub use metadata::{read_tags, TagInfo};
pub use wsola::{cents_to_ratio, ratio_to_cents, Wsola};

/// Crate-wide result alias.
pub type Result<T> = anyhow::Result<T>;

/// The debug log level, read once from `FOUCA_LOG`.
///
/// `FOUCA_LOG=1` (or any non-empty value) prints the info lines,
/// `FOUCA_LOG=2` also prints the per-chunk debug lines, and unset or `0`
/// keeps the engine quiet. A plain env lookup keeps the engine free of a
/// logging dependency.
fn log_level() -> u8 {
    use std::sync::OnceLock;
    static LEVEL: OnceLock<u8> = OnceLock::new();
    *LEVEL.get_or_init(|| match std::env::var("FOUCA_LOG").ok().as_deref() {
        None | Some("") | Some("0") => 0,
        Some("2") | Some("debug") | Some("trace") => 2,
        Some(_) => 1,
    })
}

/// Prints a debug line when `FOUCA_LOG` enables the given level.
///
/// Never call this from the real-time output callback: it formats,
/// allocates and locks stderr. The worker thread is the right place.
#[macro_export]
macro_rules! flog {
    ($level:expr, $($arg:tt)*) => {
        if $crate::log_level() >= $level {
            eprintln!("fouca[{}] {}", $level, format_args!($($arg)*));
        }
    };
}
