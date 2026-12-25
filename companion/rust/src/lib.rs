// SPDX-License-Identifier: GPL-3.0-or-later
//! Rust core for the Blissid companion.
//!
//! The crate owns the pieces that are awkward in Dart: spawning and parsing
//! external tools (yt-dlp, ffprobe, ffmpeg), writing audio tags, and hashing
//! files. Filesystem policy, matching heuristics and UI state live in Dart.

pub mod analysis;
pub mod error;
pub mod hashing;
pub mod media;
pub mod tagging;
pub mod youtube;

pub use error::{CoreError, CoreResult};

pub mod api;

mod frb_generated;
