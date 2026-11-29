//! Shared OS-agnostic data models, wire codecs, error hierarchy, traits, layout solver,
//! network safety helpers, and Chinese/English search tokenization for `charkle-core`.

pub mod error;
pub mod layout;
pub mod models;
pub mod net_safety;
pub mod release_helpers;
pub mod search_text;
pub mod traits;
pub mod wire;
