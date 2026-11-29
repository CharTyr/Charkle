//! SQLite WAL + FTS5 + Chinese pinyin + CIELAB + vector database layer.

pub use charkle_types::search_text;

pub mod library_db;

pub use library_db::{stable_uuid, LibraryDatabase, MigrationRequeueCounts};
