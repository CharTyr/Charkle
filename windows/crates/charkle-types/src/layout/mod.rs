//! Deterministic Auto Editorial layout solver, BoardGeometry, BoardCommands,
//! Tidy v2, and Smart Auto-Layout GroupFrame reflow.

pub mod board_commands;
pub mod board_geometry;
pub mod editorial;

pub use board_commands::{
    BoardAlignEdge, BoardCommands, BoardDistributeAxis, BoardFragment, BoardLayerAction,
    BOARD_FRAGMENT_CLIPBOARD_FORMAT,
};
pub use board_geometry::BoardGeometry;
pub use editorial::{EditorialLayoutResult, EditorialLayoutSolver};
