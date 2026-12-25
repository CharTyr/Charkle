//! High-DPI moodboard image compositor (`board_image.rs`), pure-Rust vector & alpha PDF
//! exporter (`board_pdf.rs`), and offline lossless `.charkleboard` Figma / FigJam Bridge ZIP exporter.

pub mod board_image;
pub mod board_pdf;
pub mod figma_bridge;

pub use board_image::{
    BoardExportBackground, BoardImageExporter, BoardImageFormat, MoodboardExportOptions,
    MoodboardExportOutput, MoodboardExportReport,
};
pub use figma_bridge::{FigmaBridgeExportReport, FigmaBridgeExporter};
