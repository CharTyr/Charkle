//! Pure OS-agnostic Charkle core library for Windows.
//!
//! Mirrors macOS `Sources/CharkleCore` with lossless `/.charkle/` sync parity.

pub use charkle_types::{error, layout, models, net_safety, traits, wire};

pub mod agent;
pub mod bridge;
pub mod db;
pub mod engine;
pub mod engine_documents;
pub mod export;
pub mod import;
pub mod intelligence;
pub mod media;
pub mod pinterest;
pub mod sync;
pub mod updater;
