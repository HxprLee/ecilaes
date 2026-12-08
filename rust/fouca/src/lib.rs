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
pub mod dsp;
pub mod download;
pub mod innertube;
pub mod metadata;
pub mod stream;
pub mod wsola;

pub use api::{DspSettings, EngineStatus, FoucaBridge, FoucaEvent};
pub use core::{AudioConfig, AudioEvent, DecodeSession, EngineState, FoucaEngine, SourceKind};
pub use dsp::{DspChain, DspParams, EQ_BAND_FREQUENCIES};
pub use metadata::{read_tags, TagInfo};
pub use wsola::{cents_to_ratio, ratio_to_cents, Wsola};

/// Crate-wide result alias.
pub type Result<T> = anyhow::Result<T>;
