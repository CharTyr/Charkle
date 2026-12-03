//! Unified integration test binary for `charkle-core`.
//!
//! Consolidating all suites under a single Cargo integration target avoids linking
//! 12 separate multi-hundred-MB test executables in parallel during `cargo test`.

#[path = "integration/batch_original_export_tests.rs"]
mod batch_original_export_tests;
#[path = "integration/database_tests.rs"]
mod database_tests;
#[path = "integration/document_and_version_stack_tests.rs"]
mod document_and_version_stack_tests;
#[path = "integration/douyin_sync_tests.rs"]
mod douyin_sync_tests;
#[path = "integration/engine_deletion_board_tests.rs"]
mod engine_deletion_board_tests;
#[path = "integration/media_pipeline_tests.rs"]
mod media_pipeline_tests;
#[path = "integration/pinterest_integration_tests.rs"]
mod pinterest_integration_tests;
#[path = "integration/pureref_codec_tests.rs"]
mod pureref_codec_tests;
#[path = "integration/readable_originals_edit_sync_import_tests.rs"]
mod readable_originals_edit_sync_import_tests;
#[path = "integration/sync_engine_tests.rs"]
mod sync_engine_tests;
#[path = "integration/v150_video_web_parser_tests.rs"]
mod v150_video_web_parser_tests;
#[path = "integration/v151_video_streaming_cover_tests.rs"]
mod v151_video_streaming_cover_tests;
#[path = "integration/video_clip_annotations_tests.rs"]
mod video_clip_annotations_tests;
#[path = "integration/video_resolution_auth_tests.rs"]
mod video_resolution_auth_tests;
#[path = "integration/wire_codec_tests.rs"]
mod wire_codec_tests;
