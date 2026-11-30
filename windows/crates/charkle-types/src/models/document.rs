//! Structured document inspection, version stack mutation, multi-modal diff,
//! and Scheme B 2-Way merge contracts matching `Sources/CharkleCore/Contracts/DocumentAndVersionModels.swift` 1:1.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::models::core::{AssetRecord, DocumentDiffSummary};
use crate::wire::swift_codec::{upper_uuid, upper_uuid_opt, upper_uuid_vec};

fn default_true() -> bool {
    true
}

/// Canonical document format family matching Swift `DocumentFormatFamily`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DocumentFormatFamily {
    Docx,
    Xlsx,
    Pptx,
    Pdf,
    Markdown,
    PlainText,
    LegacyOffice,
    Epub,
    Ofd,
    #[default]
    Other,
}

impl DocumentFormatFamily {
    pub fn raw_value(self) -> &'static str {
        match self {
            Self::Docx => "docx",
            Self::Xlsx => "xlsx",
            Self::Pptx => "pptx",
            Self::Pdf => "pdf",
            Self::Markdown => "markdown",
            Self::PlainText => "plainText",
            Self::LegacyOffice => "legacyOffice",
            Self::Epub => "epub",
            Self::Ofd => "ofd",
            Self::Other => "other",
        }
    }

    pub fn from_raw_str(raw: &str) -> Self {
        match raw.trim() {
            "docx" => Self::Docx,
            "xlsx" => Self::Xlsx,
            "pptx" => Self::Pptx,
            "pdf" => Self::Pdf,
            "markdown" => Self::Markdown,
            "plainText" => Self::PlainText,
            "legacyOffice" => Self::LegacyOffice,
            "epub" => Self::Epub,
            "ofd" => Self::Ofd,
            _ => Self::Other,
        }
    }

    pub fn badge_label(self) -> &'static str {
        match self {
            Self::Docx => "DOCX",
            Self::Xlsx => "XLSX",
            Self::Pptx => "PPTX",
            Self::Pdf => "PDF",
            Self::Markdown => "MD",
            Self::PlainText => "TXT",
            Self::LegacyOffice => "DOC",
            Self::Epub => "EPUB",
            Self::Ofd => "OFD",
            Self::Other => "DOC",
        }
    }

    pub fn detect(file_extension: &str) -> Self {
        match file_extension
            .trim()
            .trim_start_matches('.')
            .to_ascii_lowercase()
            .as_str()
        {
            "docx" | "docm" | "odt" => Self::Docx,
            "xlsx" | "xlsm" | "ods" | "csv" | "tsv" => Self::Xlsx,
            "pptx" | "pptm" | "ppsx" | "ppt" | "pps" | "odp" | "dps" | "key" => Self::Pptx,
            "pdf" => Self::Pdf,
            "md" | "markdown" | "mdx" => Self::Markdown,
            "txt" | "json" | "yaml" | "yml" | "toml" | "rtf" | "log" | "xml" | "ini" => {
                Self::PlainText
            }
            "doc" | "wps" | "xls" | "xlsb" | "et" | "pages" | "numbers" => Self::LegacyOffice,
            "epub" => Self::Epub,
            "ofd" => Self::Ofd,
            _ => Self::Other,
        }
    }
}

// =============================================================================
// Structured Document Inspection Payload
// =============================================================================

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DocumentBlockKind {
    Heading,
    #[default]
    Paragraph,
    ListItem,
    Table,
    CodeBlock,
    Quote,
    Slide,
    PageBreak,
}

impl DocumentBlockKind {
    pub fn raw_value(self) -> &'static str {
        match self {
            Self::Heading => "heading",
            Self::Paragraph => "paragraph",
            Self::ListItem => "listItem",
            Self::Table => "table",
            Self::CodeBlock => "codeBlock",
            Self::Quote => "quote",
            Self::Slide => "slide",
            Self::PageBreak => "pageBreak",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DocumentTrackRevisionKind {
    Inserted,
    Deleted,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentTrackRevisionSpan {
    pub id: String,
    pub kind: DocumentTrackRevisionKind,
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub author: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub date_text: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentBlock {
    pub id: String,
    pub index: usize,
    #[serde(default)]
    pub kind: DocumentBlockKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub heading_level: Option<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub section_title: Option<String>,
    pub text: String,
    #[serde(default)]
    pub table_rows: Vec<Vec<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub page_number: Option<i32>,
    #[serde(default)]
    pub native_revisions: Vec<DocumentTrackRevisionSpan>,
    #[serde(rename = "commentIDs", default)]
    pub comment_ids: Vec<String>,
    #[serde(default)]
    pub is_protected_complex: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub protection_reason: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub xml_paragraph_index: Option<usize>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SpreadsheetRow {
    pub id: String,
    pub row_number: usize,
    pub values: Vec<String>,
    #[serde(default)]
    pub formulas_by_col: BTreeMap<usize, String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SpreadsheetSheet {
    pub name: String,
    #[serde(default)]
    pub sheet_index: usize,
    #[serde(default)]
    pub headers: Vec<String>,
    #[serde(default)]
    pub rows: Vec<SpreadsheetRow>,
    #[serde(default)]
    pub column_count: usize,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub suggested_primary_key_col: Option<usize>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentComment {
    pub id: String,
    pub author: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub date_text: Option<String>,
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub anchor_block_index: Option<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub anchor_excerpt: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StructuredDocumentPayload {
    #[serde(rename = "assetID", with = "upper_uuid")]
    pub asset_id: Uuid,
    pub format_family: String,
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub author_or_editor: Option<String>,
    #[serde(default)]
    pub word_count: i32,
    #[serde(default)]
    pub page_count: i32,
    #[serde(default = "default_true")]
    pub has_text_layer: bool,
    #[serde(default)]
    pub has_native_revisions: bool,
    #[serde(default)]
    pub is_red_header_style: bool,
    #[serde(default)]
    pub blocks: Vec<DocumentBlock>,
    #[serde(default)]
    pub sheets: Vec<SpreadsheetSheet>,
    #[serde(default)]
    pub comments: Vec<DocumentComment>,
    #[serde(default)]
    pub plain_text: String,
}

// =============================================================================
// Version Stack Detection & Mutation Contracts
// =============================================================================

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VersionStackMatchReason {
    ExactStem,
    ContentSimHash,
    StemAndSimHash,
}

impl VersionStackMatchReason {
    pub fn localized_label(self) -> &'static str {
        match self {
            Self::ExactStem => "文件名同源匹配",
            Self::ContentSimHash => "正文段落同源匹配",
            Self::StemAndSimHash => "标题与正文双重匹配",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VersionStackCandidate {
    #[serde(rename = "targetGroupID", with = "upper_uuid")]
    pub target_group_id: Uuid,
    #[serde(rename = "targetAssetID", with = "upper_uuid")]
    pub target_asset_id: Uuid,
    pub target_title: String,
    #[serde(
        rename = "targetFolderID",
        default,
        skip_serializing_if = "Option::is_none",
        with = "upper_uuid_opt"
    )]
    pub target_folder_id: Option<Uuid>,
    pub next_version_number: i32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub suggested_editor_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub suggested_version_label: Option<String>,
    #[serde(default)]
    pub normalized_stem: String,
    pub similarity_score: f64,
    pub match_reason: VersionStackMatchReason,
    #[serde(default)]
    pub existing_stack_exists: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VersionStackAction {
    Join,
    Create,
    SetPrimary,
    Unstack,
    UpdateMeta,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VersionStackMutation {
    pub action: VersionStackAction,
    #[serde(rename = "assetIDs", with = "upper_uuid_vec")]
    pub asset_ids: Vec<Uuid>,
    #[serde(
        rename = "targetAssetOrGroupID",
        default,
        skip_serializing_if = "Option::is_none",
        with = "upper_uuid_opt"
    )]
    pub target_asset_or_group_id: Option<Uuid>,
    #[serde(
        rename = "primaryAssetID",
        default,
        skip_serializing_if = "Option::is_none",
        with = "upper_uuid_opt"
    )]
    pub primary_asset_id: Option<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub editor_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub change_note: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub version_label: Option<String>,
    #[serde(default)]
    pub pin_as_primary: bool,
    #[serde(default = "default_true")]
    pub adopt_target_folder: bool,
}

impl VersionStackMutation {
    pub fn join(
        asset_id: Uuid,
        target_asset_or_group_id: Uuid,
        editor_name: Option<String>,
        change_note: Option<String>,
        version_label: Option<String>,
        pin_as_primary: bool,
        adopt_target_folder: bool,
    ) -> Self {
        Self {
            action: VersionStackAction::Join,
            asset_ids: vec![asset_id],
            target_asset_or_group_id: Some(target_asset_or_group_id),
            primary_asset_id: None,
            editor_name,
            change_note,
            version_label,
            pin_as_primary,
            adopt_target_folder,
        }
    }

    pub fn create(
        asset_ids: Vec<Uuid>,
        primary_asset_id: Option<Uuid>,
        editor_name: Option<String>,
        change_note: Option<String>,
    ) -> Self {
        Self {
            action: VersionStackAction::Create,
            asset_ids,
            target_asset_or_group_id: None,
            primary_asset_id,
            editor_name,
            change_note,
            version_label: None,
            pin_as_primary: false,
            adopt_target_folder: true,
        }
    }

    pub fn set_primary(asset_id: Uuid) -> Self {
        Self {
            action: VersionStackAction::SetPrimary,
            asset_ids: vec![asset_id],
            target_asset_or_group_id: None,
            primary_asset_id: Some(asset_id),
            editor_name: None,
            change_note: None,
            version_label: None,
            pin_as_primary: true,
            adopt_target_folder: true,
        }
    }

    pub fn unstack(asset_id: Uuid) -> Self {
        Self {
            action: VersionStackAction::Unstack,
            asset_ids: vec![asset_id],
            target_asset_or_group_id: None,
            primary_asset_id: None,
            editor_name: None,
            change_note: None,
            version_label: None,
            pin_as_primary: false,
            adopt_target_folder: true,
        }
    }

    pub fn update_meta(
        asset_id: Uuid,
        version_label: Option<String>,
        editor_name: Option<String>,
        change_note: Option<String>,
    ) -> Self {
        Self {
            action: VersionStackAction::UpdateMeta,
            asset_ids: vec![asset_id],
            target_asset_or_group_id: None,
            primary_asset_id: None,
            editor_name,
            change_note,
            version_label,
            pin_as_primary: false,
            adopt_target_folder: true,
        }
    }
}

// =============================================================================
// Multi-Modal Diff & Scheme B 2-Way Synthesis Contracts
// =============================================================================

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DocumentDiffRiskFlag {
    NumberOrCurrency,
    DateOrDeadline,
    TableMutation,
    NativeRevisionOrComment,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DocumentDiffChangeKind {
    Unchanged,
    Added,
    Removed,
    Modified,
    Moved,
}

impl DocumentDiffChangeKind {
    pub fn is_changed(self) -> bool {
        self != Self::Unchanged
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DocumentInlineDiffTokenKind {
    Equal,
    Inserted,
    Deleted,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentInlineDiffToken {
    pub id: String,
    pub kind: DocumentInlineDiffTokenKind,
    pub text: String,
    #[serde(default)]
    pub is_high_risk_number: bool,
    #[serde(default)]
    pub is_high_risk_date: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentHighRiskValuePair {
    pub id: String,
    pub flag: DocumentDiffRiskFlag,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub old_value: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub new_value: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentTableCellDiff {
    pub id: String,
    pub row_index: usize,
    pub col_index: usize,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub row_key: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub column_header: Option<String>,
    pub change_kind: DocumentDiffChangeKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub old_value: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub new_value: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub old_formula: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub new_formula: Option<String>,
    #[serde(default)]
    pub risk_flags: Vec<DocumentDiffRiskFlag>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentDiffHunk {
    pub id: String,
    pub hunk_index: usize,
    pub change_kind: DocumentDiffChangeKind,
    #[serde(default)]
    pub block_kind: DocumentBlockKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub section_title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub base_block_index: Option<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub target_block_index: Option<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub moved_from_index: Option<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub moved_to_index: Option<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub page_number: Option<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub base_text: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub target_text: Option<String>,
    #[serde(default)]
    pub base_table_rows: Vec<Vec<String>>,
    #[serde(default)]
    pub target_table_rows: Vec<Vec<String>>,
    #[serde(default)]
    pub inline_tokens: Vec<DocumentInlineDiffToken>,
    #[serde(default)]
    pub table_cell_diffs: Vec<DocumentTableCellDiff>,
    #[serde(default)]
    pub high_risk_pairs: Vec<DocumentHighRiskValuePair>,
    #[serde(default)]
    pub risk_flags: Vec<DocumentDiffRiskFlag>,
    #[serde(default)]
    pub is_protected_complex: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub protection_reason: Option<String>,
    #[serde(
        rename = "baseXMLParagraphIndex",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub base_xml_paragraph_index: Option<usize>,
    #[serde(
        rename = "targetXMLParagraphIndex",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub target_xml_paragraph_index: Option<usize>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SpreadsheetRowDiff {
    pub id: String,
    pub change_kind: DocumentDiffChangeKind,
    pub primary_key_value: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub base_row_number: Option<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub target_row_number: Option<usize>,
    #[serde(default)]
    pub base_values: Vec<String>,
    #[serde(default)]
    pub target_values: Vec<String>,
    #[serde(default)]
    pub cell_diffs: Vec<DocumentTableCellDiff>,
    #[serde(default)]
    pub risk_flags: Vec<DocumentDiffRiskFlag>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SpreadsheetSheetDiff {
    pub sheet_name: String,
    pub change_kind: DocumentDiffChangeKind,
    #[serde(default)]
    pub headers: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub primary_key_col: Option<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub primary_key_header: Option<String>,
    #[serde(default)]
    pub candidate_primary_key_cols: Vec<usize>,
    #[serde(default)]
    pub added_row_count: i32,
    #[serde(default)]
    pub removed_row_count: i32,
    #[serde(default)]
    pub modified_row_count: i32,
    #[serde(default)]
    pub high_risk_cell_count: i32,
    #[serde(default)]
    pub row_diffs: Vec<SpreadsheetRowDiff>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentCommentDiff {
    pub id: String,
    pub change_kind: DocumentDiffChangeKind,
    pub comment: DocumentComment,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DocumentMergeChoice {
    KeepBase,
    AcceptTarget,
    CustomText,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentMergeDecision {
    #[serde(rename = "hunkID")]
    pub hunk_id: String,
    pub choice: DocumentMergeChoice,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub custom_text: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentComparisonReport {
    #[serde(rename = "baseAssetID", with = "upper_uuid")]
    pub base_asset_id: Uuid,
    #[serde(rename = "targetAssetID", with = "upper_uuid")]
    pub target_asset_id: Uuid,
    #[serde(default)]
    pub base_title: String,
    #[serde(default)]
    pub target_title: String,
    pub format_family: String,
    pub summary: DocumentDiffSummary,
    #[serde(default)]
    pub hunks: Vec<DocumentDiffHunk>,
    #[serde(default)]
    pub sheet_diffs: Vec<SpreadsheetSheetDiff>,
    #[serde(default)]
    pub comment_diffs: Vec<DocumentCommentDiff>,
    #[serde(default)]
    pub used_ocr: bool,
    #[serde(default)]
    pub supports_visual_page_overlay: bool,
    #[serde(default)]
    pub can_synthesize_two_way: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub synthesis_unavailable_reason: Option<String>,
}

impl DocumentComparisonReport {
    /// Generates an instant clean preview string for Scheme B 2-Way merge decisions.
    pub fn preview_merged_text(
        &self,
        prefer_target_as_template: bool,
        decisions: &[DocumentMergeDecision],
    ) -> String {
        let by_hunk: BTreeMap<&str, &DocumentMergeDecision> =
            decisions.iter().map(|d| (d.hunk_id.as_str(), d)).collect();
        let default_choice = if prefer_target_as_template {
            DocumentMergeChoice::AcceptTarget
        } else {
            DocumentMergeChoice::KeepBase
        };
        let mut lines = Vec::new();
        for hunk in &self.hunks {
            if hunk.is_protected_complex {
                let fallback = if prefer_target_as_template {
                    hunk.target_text.as_deref().or(hunk.base_text.as_deref())
                } else {
                    hunk.base_text.as_deref().or(hunk.target_text.as_deref())
                };
                if let Some(text) = fallback {
                    lines.push(text.to_string());
                }
                continue;
            }
            let decision = by_hunk.get(hunk.id.as_str()).copied();
            let choice = decision.map_or(default_choice, |d| d.choice);
            match choice {
                DocumentMergeChoice::KeepBase => {
                    if let Some(ref text) = hunk.base_text {
                        lines.push(text.clone());
                    }
                }
                DocumentMergeChoice::AcceptTarget => {
                    if let Some(ref text) = hunk.target_text {
                        lines.push(text.clone());
                    }
                }
                DocumentMergeChoice::CustomText => {
                    if let Some(ref custom) = decision.and_then(|d| d.custom_text.clone()) {
                        lines.push(custom.clone());
                    }
                }
            }
        }
        lines.join("\n\n")
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SynthesizeDocumentResult {
    pub created_asset: AssetRecord,
    pub updated_stack_assets: Vec<AssetRecord>,
}
