//! Bounded native offline structured document parsers for `.docx`, `.xlsx`, `.pptx`,
//! `.odt`, `.epub`, `.pdf`, `.md`/`.txt`/`.csv`, and legacy Office files (via `LegacyDocumentTextProvider`
//! + OLE UTF-16LE fallback).

use std::collections::{BTreeMap, HashMap};
use std::fs::File;
use std::io::Read;
use std::path::Path;

use encoding_rs::{Encoding, GB18030, UTF_16BE, UTF_16LE, UTF_8};
use flate2::read::{DeflateDecoder, ZlibDecoder};
use pulldown_cmark::{
    Event as MdEvent, HeadingLevel, Options as MdOptions, Parser as MdParser, Tag, TagEnd,
};
use roxmltree::{Document as XmlDoc, Node, ParsingOptions};
use uuid::Uuid;
use zip::ZipArchive;

use crate::error::{CoreError, CoreResult};
use crate::models::core::DocumentRichMetadata;
use crate::models::document::{
    DocumentBlock, DocumentBlockKind, DocumentComment, DocumentFormatFamily,
    DocumentTrackRevisionKind, DocumentTrackRevisionSpan, SpreadsheetRow, SpreadsheetSheet,
    StructuredDocumentPayload,
};
use crate::traits::LegacyDocumentTextProvider;
use crate::version_stack::DocumentSimHash;

const MAX_PACKAGE_BYTES: u64 = 256 * 1024 * 1024;
const MAX_XML_ENTRY_BYTES: u64 = 32 * 1024 * 1024;
const MAX_ZIP_ENTRIES: usize = 4_096;
const MAX_PLAIN_TEXT_BYTES: u64 = 16 * 1024 * 1024;
const MAX_SHEET_ROWS: usize = 10_000;

#[derive(Debug, Clone)]
pub struct ParsedDocumentBundle {
    pub payload: StructuredDocumentPayload,
    pub rich_metadata: DocumentRichMetadata,
    pub simhash64: i64,
}

pub fn count_document_words(text: &str) -> i32 {
    let mut count = 0i32;
    let mut in_ascii_word = false;
    for ch in text.chars() {
        let code = ch as u32;
        let is_cjk = matches!(
            code,
            0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xF900..=0xFAFF | 0x3040..=0x30FF | 0xAC00..=0xD7AF
        );
        if is_cjk {
            count += 1;
            in_ascii_word = false;
        } else if ch.is_ascii_alphanumeric() {
            if !in_ascii_word {
                count += 1;
                in_ascii_word = true;
            }
        } else {
            in_ascii_word = false;
        }
    }
    count
}

pub fn split_plain_paragraphs(text: &str) -> Vec<String> {
    let normalized = text.replace("\r\n", "\n").replace('\r', "\n");
    let mut out = Vec::new();
    for line in normalized.split('\n') {
        let trimmed = line.trim();
        if !trimmed.is_empty() {
            out.push(trimmed.to_string());
        }
    }
    out
}

pub fn decode_multi_encoding_text(bytes: &[u8]) -> String {
    if bytes.is_empty() {
        return String::new();
    }
    if bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
        if let Ok(s) = std::str::from_utf8(&bytes[3..]) {
            return s.to_string();
        }
    } else if bytes.starts_with(&[0xFF, 0xFE]) {
        let (cow, _, _) = UTF_16LE.decode(&bytes[2..]);
        return cow.into_owned();
    } else if bytes.starts_with(&[0xFE, 0xFF]) {
        let (cow, _, _) = UTF_16BE.decode(&bytes[2..]);
        return cow.into_owned();
    }
    if let Ok(s) = std::str::from_utf8(bytes) {
        return s.to_string();
    }
    // Heuristic for BOM-less UTF-16LE / UTF-16BE
    if bytes.len() >= 4 && bytes.len() % 2 == 0 {
        let sample_len = bytes.len().min(2048);
        let mut even_zeros = 0usize;
        let mut odd_zeros = 0usize;
        for (idx, &b) in bytes[..sample_len].iter().enumerate() {
            if b == 0 {
                if idx % 2 == 0 {
                    even_zeros += 1;
                } else {
                    odd_zeros += 1;
                }
            }
        }
        let pairs = sample_len / 2;
        if odd_zeros * 5 > pairs {
            let (cow, _, _) = UTF_16LE.decode(bytes);
            return cow.into_owned();
        }
        if even_zeros * 5 > pairs {
            let (cow, _, _) = UTF_16BE.decode(bytes);
            return cow.into_owned();
        }
    }
    let (cow, _, _) = GB18030.decode(bytes);
    cow.into_owned()
}

fn read_bounded_zip_entry(archive: &mut ZipArchive<File>, name: &str) -> Option<String> {
    let entry = archive.by_name(name).ok()?;
    if entry.size() > MAX_XML_ENTRY_BYTES {
        return None;
    }
    let mut bytes = Vec::new();
    entry
        .take(MAX_XML_ENTRY_BYTES + 1)
        .read_to_end(&mut bytes)
        .ok()?;
    if bytes.len() as u64 > MAX_XML_ENTRY_BYTES {
        return None;
    }
    let (encoding, bom_len) = Encoding::for_bom(&bytes).unwrap_or((UTF_8, 0));
    let (cow, _, _) = encoding.decode(&bytes[bom_len..]);
    Some(cow.into_owned())
}

fn parse_safe_xml(xml: &str) -> Option<XmlDoc<'_>> {
    XmlDoc::parse_with_options(
        xml,
        ParsingOptions {
            allow_dtd: false,
            nodes_limit: 500_000,
        },
    )
    .ok()
}

fn open_bounded_zip(path: &Path) -> CoreResult<ZipArchive<File>> {
    let file = File::open(path)?;
    let meta = file.metadata()?;
    if meta.len() > MAX_PACKAGE_BYTES {
        return Err(CoreError::Media("文档体积超过安全解析上限".to_string()));
    }
    let archive =
        ZipArchive::new(file).map_err(|e| CoreError::Media(format!("无法读取文档归档：{e}")))?;
    if archive.len() > MAX_ZIP_ENTRIES {
        return Err(CoreError::Media("文档归档条目数超出安全限制".to_string()));
    }
    Ok(archive)
}

/// Parses a document file into structured blocks, sheets, comments, plain text, metadata, and SimHash64.
pub async fn parse_document_file(
    file_path: &Path,
    asset_id: Uuid,
    preferred_title: Option<&str>,
    legacy_provider: Option<&dyn LegacyDocumentTextProvider>,
) -> CoreResult<ParsedDocumentBundle> {
    let ext = file_path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    let fallback_title = preferred_title
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(String::from)
        .unwrap_or_else(|| {
            file_path
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("文档")
                .to_string()
        });
    let family = DocumentFormatFamily::detect(&ext);

    let payload = match ext.as_str() {
        "docx" | "docm" => parse_docx(file_path, asset_id, &fallback_title)?,
        "xlsx" | "xlsm" => parse_xlsx(file_path, asset_id, &fallback_title)?,
        "pptx" | "pptm" | "ppsx" => parse_pptx(file_path, asset_id, &fallback_title)?,
        "odt" | "ods" | "odp" => parse_opendocument(file_path, asset_id, &fallback_title, family)?,
        "epub" => parse_epub(file_path, asset_id, &fallback_title)?,
        "pdf" => parse_pdf(file_path, asset_id, &fallback_title)?,
        "md" | "markdown" | "mdx" => parse_markdown(file_path, asset_id, &fallback_title)?,
        "csv" | "tsv" => parse_delimited(file_path, asset_id, &fallback_title, ext == "tsv")?,
        "txt" | "json" | "yaml" | "yml" | "toml" | "log" | "xml" | "ini" => {
            parse_plain_text_doc(file_path, asset_id, &fallback_title, family)?
        }
        "doc" | "wps" | "xls" | "xlsb" | "et" | "ppt" | "pps" | "dps" | "rtf" => {
            parse_legacy_office(
                file_path,
                asset_id,
                &fallback_title,
                family,
                legacy_provider,
            )
            .await?
        }
        _ => {
            // Try plain text fallback if file looks textual
            parse_plain_text_doc(file_path, asset_id, &fallback_title, family).unwrap_or_else(
                |_| StructuredDocumentPayload {
                    asset_id,
                    format_family: family.raw_value().to_string(),
                    title: fallback_title.clone(),
                    author_or_editor: None,
                    word_count: 0,
                    page_count: 1,
                    has_text_layer: false,
                    has_native_revisions: false,
                    is_red_header_style: false,
                    blocks: Vec::new(),
                    sheets: Vec::new(),
                    comments: Vec::new(),
                    plain_text: String::new(),
                },
            )
        }
    };

    let simhash64 = DocumentSimHash::compute64_for_payload(&payload);
    let rich_metadata = DocumentRichMetadata {
        format_family: payload.format_family.clone(),
        word_count: payload.word_count,
        page_count: payload.page_count,
        sheet_names: payload.sheets.iter().map(|s| s.name.clone()).collect(),
        has_native_revisions: payload.has_native_revisions,
        has_text_layer: payload.has_text_layer,
        diff_summary: None,
    };

    Ok(ParsedDocumentBundle {
        payload,
        rich_metadata,
        simhash64,
    })
}

// =============================================================================
// 1. DOCX Parser
// =============================================================================

fn parse_docx_heading_level(p_node: Node<'_, '_>) -> Option<i32> {
    let p_pr = p_node.children().find(|n| n.has_tag_name("pPr"))?;
    if let Some(style) = p_pr.children().find(|n| n.has_tag_name("pStyle")) {
        if let Some(val) = style
            .attributes()
            .find(|a| a.name() == "val")
            .map(|a| a.value())
        {
            let lower = val.to_ascii_lowercase();
            if let Some(rest) = lower.strip_prefix("heading") {
                if let Ok(lvl) = rest.trim().parse::<i32>() {
                    if (1..=6).contains(&lvl) {
                        return Some(lvl);
                    }
                }
            }
            if let Some(rest) = val.strip_prefix("标题") {
                if let Ok(lvl) = rest.trim().parse::<i32>() {
                    if (1..=6).contains(&lvl) {
                        return Some(lvl);
                    }
                }
            }
            if let Ok(lvl) = val.trim().parse::<i32>() {
                if (1..=6).contains(&lvl) {
                    return Some(lvl);
                }
            }
        }
    }
    if let Some(outline) = p_pr.children().find(|n| n.has_tag_name("outlineLvl")) {
        if let Some(val) = outline
            .attributes()
            .find(|a| a.name() == "val")
            .and_then(|a| a.value().parse::<i32>().ok())
        {
            if (0..=5).contains(&val) {
                return Some(val + 1);
            }
        }
    }
    None
}

fn is_red_hex_color(val: &str) -> bool {
    let clean = val.trim().trim_start_matches('#').to_ascii_uppercase();
    matches!(
        clean.as_str(),
        "FF0000" | "C00000" | "D93B30" | "E02020" | "CC0000" | "B91C1C" | "E60000"
    )
}

fn has_red_header_signal(p_node: Node<'_, '_>, text: &str, index: usize) -> bool {
    if index >= 5 {
        return false;
    }
    let has_red_color = p_node.descendants().any(|n| {
        (n.has_tag_name("color") || n.has_tag_name("bottom"))
            && n.attributes()
                .find(|a| a.name() == "val" || a.name() == "color")
                .is_some_and(|a| is_red_hex_color(a.value()))
    });
    if has_red_color {
        return true;
    }
    let trimmed = text.trim();
    if trimmed.chars().count() <= 36 {
        return ["文件", "通知", "通报", "决定", "批复", "请示", "报告", "函"]
            .iter()
            .any(|kw| trimmed.ends_with(kw));
    }
    false
}

fn collect_run_text(node: Node<'_, '_>, out: &mut String, include_del: bool) {
    for child in node.children() {
        match child.tag_name().name() {
            "t" if !include_del => {
                if let Some(txt) = child.text() {
                    out.push_str(txt);
                }
            }
            "delText" if include_del => {
                if let Some(txt) = child.text() {
                    out.push_str(txt);
                }
            }
            "tab" => out.push('\t'),
            "br" | "cr" => out.push('\n'),
            "r" => collect_run_text(child, out, include_del),
            _ => {}
        }
    }
}

pub fn parse_docx(
    path: &Path,
    asset_id: Uuid,
    fallback_title: &str,
) -> CoreResult<StructuredDocumentPayload> {
    let mut archive = open_bounded_zip(path)?;

    // 1. Core properties (`docProps/core.xml`)
    let mut author_or_editor: Option<String> = None;
    let mut core_title: Option<String> = None;
    if let Some(core_xml) = read_bounded_zip_entry(&mut archive, "docProps/core.xml") {
        if let Some(doc) = parse_safe_xml(&core_xml) {
            let last_mod = doc
                .descendants()
                .find(|n| n.has_tag_name("lastModifiedBy"))
                .and_then(|n| n.text())
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(String::from);
            let creator = doc
                .descendants()
                .find(|n| n.has_tag_name("creator"))
                .and_then(|n| n.text())
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(String::from);
            author_or_editor = last_mod.or(creator);
            core_title = doc
                .descendants()
                .find(|n| n.has_tag_name("title"))
                .and_then(|n| n.text())
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(String::from);
        }
    }

    // 2. Comments (`word/comments.xml`)
    let mut comments_by_id: HashMap<String, DocumentComment> = HashMap::new();
    let mut comment_order: Vec<String> = Vec::new();
    if let Some(comments_xml) = read_bounded_zip_entry(&mut archive, "word/comments.xml") {
        if let Some(doc) = parse_safe_xml(&comments_xml) {
            for cnode in doc
                .root_element()
                .children()
                .filter(|n| n.has_tag_name("comment"))
            {
                let Some(cid) = cnode
                    .attributes()
                    .find(|a| a.name() == "id")
                    .map(|a| a.value().to_string())
                else {
                    continue;
                };
                let author = cnode
                    .attributes()
                    .find(|a| a.name() == "author")
                    .map(|a| a.value().trim().to_string())
                    .filter(|s| !s.is_empty())
                    .unwrap_or_else(|| "批注人".to_string());
                let date_text = cnode
                    .attributes()
                    .find(|a| a.name() == "date")
                    .map(|a| a.value().to_string());
                let mut text = String::new();
                for p in cnode.children().filter(|n| n.has_tag_name("p")) {
                    if !text.is_empty() {
                        text.push('\n');
                    }
                    for desc in p.descendants() {
                        if desc.has_tag_name("t") {
                            if let Some(t) = desc.text() {
                                text.push_str(t);
                            }
                        } else if desc.has_tag_name("br") {
                            text.push('\n');
                        }
                    }
                }
                let trimmed = text.trim().to_string();
                if !trimmed.is_empty() {
                    comment_order.push(cid.clone());
                    comments_by_id.insert(
                        cid.clone(),
                        DocumentComment {
                            id: cid,
                            author,
                            date_text,
                            text: trimmed,
                            anchor_block_index: None,
                            anchor_excerpt: None,
                        },
                    );
                }
            }
        }
    }

    // 3. Body (`word/document.xml`)
    let doc_xml = read_bounded_zip_entry(&mut archive, "word/document.xml")
        .ok_or_else(|| CoreError::Media("DOCX 缺少 word/document.xml".to_string()))?;
    let xml_doc = parse_safe_xml(&doc_xml)
        .ok_or_else(|| CoreError::Media("DOCX XML 格式异常".to_string()))?;
    let body = xml_doc
        .root_element()
        .children()
        .find(|n| n.has_tag_name("body"))
        .ok_or_else(|| CoreError::Media("DOCX 缺少正文节点".to_string()))?;

    let mut blocks: Vec<DocumentBlock> = Vec::new();
    let mut xml_paragraph_index = 0usize;
    let mut current_section: Option<String> = None;
    let mut has_native_revisions = false;
    let mut is_red_header_style = false;
    let mut page_breaks = 0i32;

    for child in body.children().filter(|n| n.is_element()) {
        if child.has_tag_name("p") {
            let cur_xml_idx = xml_paragraph_index;
            xml_paragraph_index += 1;

            let heading_level = parse_docx_heading_level(child);
            let mut text = String::new();
            let mut native_revisions = Vec::new();
            let mut comment_ids = Vec::new();
            let mut is_protected_complex = false;
            let mut protection_reason: Option<String> = None;

            for desc in child.descendants() {
                if desc.has_tag_name("lastRenderedPageBreak")
                    || (desc.has_tag_name("br")
                        && desc
                            .attributes()
                            .find(|a| a.name() == "type")
                            .is_some_and(|a| a.value() == "page"))
                {
                    page_breaks += 1;
                } else if desc.has_tag_name("commentRangeStart")
                    || desc.has_tag_name("commentReference")
                {
                    if let Some(cid) = desc
                        .attributes()
                        .find(|a| a.name() == "id")
                        .map(|a| a.value().to_string())
                    {
                        if !comment_ids.contains(&cid) {
                            comment_ids.push(cid);
                        }
                    }
                } else if matches!(
                    desc.tag_name().name(),
                    "fldChar"
                        | "instrText"
                        | "fldSimple"
                        | "drawing"
                        | "pict"
                        | "AlternateContent"
                        | "OLEObject"
                        | "oMath"
                ) {
                    is_protected_complex = true;
                    if protection_reason.is_none() {
                        protection_reason =
                            Some("包含域代码、图片、公式或复杂排版对象".to_string());
                    }
                }
            }

            // Walk direct children of `<w:p>` to preserve clean text and `<w:ins>`/`<w:del>` revisions
            for p_child in child.children().filter(|n| n.is_element()) {
                match p_child.tag_name().name() {
                    "r" => collect_run_text(p_child, &mut text, false),
                    "hyperlink" => {
                        for r in p_child.children().filter(|n| n.has_tag_name("r")) {
                            collect_run_text(r, &mut text, false);
                        }
                    }
                    "ins" => {
                        has_native_revisions = true;
                        is_protected_complex = true;
                        if protection_reason.is_none() {
                            protection_reason = Some("包含 Word 原生修订痕迹".to_string());
                        }
                        let mut ins_text = String::new();
                        collect_run_text(p_child, &mut ins_text, false);
                        if !ins_text.is_empty() {
                            text.push_str(&ins_text);
                            native_revisions.push(DocumentTrackRevisionSpan {
                                id: format!("ins-{cur_xml_idx}-{}", native_revisions.len()),
                                kind: DocumentTrackRevisionKind::Inserted,
                                text: ins_text,
                                author: p_child
                                    .attributes()
                                    .find(|a| a.name() == "author")
                                    .map(|a| a.value().to_string()),
                                date_text: p_child
                                    .attributes()
                                    .find(|a| a.name() == "date")
                                    .map(|a| a.value().to_string()),
                            });
                        }
                    }
                    "del" => {
                        has_native_revisions = true;
                        is_protected_complex = true;
                        if protection_reason.is_none() {
                            protection_reason = Some("包含 Word 原生修订痕迹".to_string());
                        }
                        let mut del_text = String::new();
                        collect_run_text(p_child, &mut del_text, true);
                        if !del_text.is_empty() {
                            native_revisions.push(DocumentTrackRevisionSpan {
                                id: format!("del-{cur_xml_idx}-{}", native_revisions.len()),
                                kind: DocumentTrackRevisionKind::Deleted,
                                text: del_text,
                                author: p_child
                                    .attributes()
                                    .find(|a| a.name() == "author")
                                    .map(|a| a.value().to_string()),
                                date_text: p_child
                                    .attributes()
                                    .find(|a| a.name() == "date")
                                    .map(|a| a.value().to_string()),
                            });
                        }
                    }
                    _ => {}
                }
            }

            let trimmed = text.trim().to_string();
            if trimmed.is_empty() && native_revisions.is_empty() {
                continue;
            }
            if has_red_header_signal(child, &trimmed, blocks.len()) {
                is_red_header_style = true;
            }
            let kind = if heading_level.is_some() {
                current_section = Some(trimmed.clone());
                DocumentBlockKind::Heading
            } else {
                DocumentBlockKind::Paragraph
            };

            let block_idx = blocks.len();
            for cid in &comment_ids {
                if let Some(comment) = comments_by_id.get_mut(cid) {
                    if comment.anchor_block_index.is_none() {
                        comment.anchor_block_index = Some(block_idx);
                        let excerpt: String = trimmed.chars().take(64).collect();
                        comment.anchor_excerpt = Some(excerpt);
                    }
                }
            }

            blocks.push(DocumentBlock {
                id: format!("p-{cur_xml_idx}"),
                index: block_idx,
                kind,
                heading_level,
                section_title: current_section.clone(),
                text: trimmed,
                table_rows: Vec::new(),
                page_number: Some(page_breaks + 1),
                native_revisions,
                comment_ids,
                is_protected_complex,
                protection_reason,
                xml_paragraph_index: Some(cur_xml_idx),
            });
        } else if child.has_tag_name("tbl") {
            let mut table_rows: Vec<Vec<String>> = Vec::new();
            let mut has_complex_merge = false;
            for tr in child.children().filter(|n| n.has_tag_name("tr")) {
                let mut row_cells = Vec::new();
                for tc in tr.children().filter(|n| n.has_tag_name("tc")) {
                    if tc.descendants().any(|d| {
                        d.has_tag_name("vMerge")
                            || d.has_tag_name("tbl")
                            || (d.has_tag_name("gridSpan")
                                && d.attributes()
                                    .find(|a| a.name() == "val")
                                    .and_then(|a| a.value().parse::<i32>().ok())
                                    .is_some_and(|span| span > 1))
                    }) {
                        has_complex_merge = true;
                    }
                    let mut cell_text = String::new();
                    for p in tc.children().filter(|n| n.has_tag_name("p")) {
                        let mut p_txt = String::new();
                        for r in p.children().filter(|n| n.has_tag_name("r")) {
                            collect_run_text(r, &mut p_txt, false);
                        }
                        let trimmed_p = p_txt.trim();
                        if !trimmed_p.is_empty() {
                            if !cell_text.is_empty() {
                                cell_text.push('\n');
                            }
                            cell_text.push_str(trimmed_p);
                        }
                    }
                    row_cells.push(cell_text);
                }
                if !row_cells.is_empty() {
                    table_rows.push(row_cells);
                }
            }
            if !table_rows.is_empty() {
                let text_repr = table_rows
                    .iter()
                    .map(|r| r.join(" | "))
                    .collect::<Vec<_>>()
                    .join("\n");
                let block_idx = blocks.len();
                blocks.push(DocumentBlock {
                    id: format!("tbl-{block_idx}"),
                    index: block_idx,
                    kind: DocumentBlockKind::Table,
                    heading_level: None,
                    section_title: current_section.clone(),
                    text: text_repr,
                    table_rows,
                    page_number: Some(page_breaks + 1),
                    native_revisions: Vec::new(),
                    comment_ids: Vec::new(),
                    is_protected_complex: true,
                    protection_reason: Some(if has_complex_merge {
                        "包含合并单元格或嵌套表格，双向合并时保持只读保护".to_string()
                    } else {
                        "表格结构在双向合并时保持只读保护".to_string()
                    }),
                    xml_paragraph_index: None,
                });
            }
        }
    }

    let plain_text = blocks
        .iter()
        .map(|b| b.text.as_str())
        .collect::<Vec<_>>()
        .join("\n\n");
    let word_count = count_document_words(&plain_text);
    let page_count = if page_breaks > 0 {
        page_breaks + 1
    } else {
        (word_count / 550).max(1)
    };
    let comments = comment_order
        .into_iter()
        .filter_map(|cid| comments_by_id.remove(&cid))
        .collect();

    Ok(StructuredDocumentPayload {
        asset_id,
        format_family: DocumentFormatFamily::Docx.raw_value().to_string(),
        title: core_title.unwrap_or_else(|| fallback_title.to_string()),
        author_or_editor,
        word_count,
        page_count,
        has_text_layer: !plain_text.trim().is_empty(),
        has_native_revisions,
        is_red_header_style,
        blocks,
        sheets: Vec::new(),
        comments,
        plain_text,
    })
}

// =============================================================================
// 2. XLSX Parser
// =============================================================================

fn decode_excel_col_index(cell_ref: &str) -> Option<usize> {
    let mut col = 0usize;
    let mut saw_letter = false;
    for b in cell_ref.bytes() {
        if b.is_ascii_alphabetic() {
            saw_letter = true;
            col = col * 26 + usize::from(b.to_ascii_uppercase() - b'A') + 1;
        } else {
            break;
        }
    }
    saw_letter.then(|| col.saturating_sub(1))
}

fn suggest_primary_key_column(headers: &[String], rows: &[SpreadsheetRow]) -> Option<usize> {
    let col_count = headers
        .len()
        .max(rows.iter().map(|r| r.values.len()).max().unwrap_or(0));
    if col_count == 0 {
        return None;
    }
    let id_keywords = [
        "编号", "序号", "代码", "工号", "id", "名称", "项目", "科室", "部门", "科目", "name",
        "code", "key",
    ];
    let mut best: Option<(usize, f64)> = None;
    for col in 0..col_count.min(16) {
        let mut non_empty = 0usize;
        let mut unique = std::collections::HashSet::new();
        for row in rows.iter().take(500) {
            if let Some(val) = row.values.get(col) {
                let t = val.trim();
                if !t.is_empty() {
                    non_empty += 1;
                    unique.insert(t.to_ascii_lowercase());
                }
            }
        }
        let denom = rows.len().clamp(1, 500) as f64;
        let non_empty_ratio = non_empty as f64 / denom;
        let unique_ratio = if non_empty > 0 {
            unique.len() as f64 / non_empty as f64
        } else {
            0.0
        };
        let header_lower = headers
            .get(col)
            .map(|h| h.trim().to_ascii_lowercase())
            .unwrap_or_default();
        let kw_bonus = if id_keywords.iter().any(|kw| header_lower.contains(kw)) {
            0.35
        } else {
            0.0
        };
        let score = unique_ratio * 0.55 + non_empty_ratio * 0.25 + kw_bonus - (col as f64 * 0.01);
        if best.is_none_or(|(_, b)| score > b) {
            best = Some((col, score));
        }
    }
    best.map(|(c, _)| c)
}

fn parse_xlsx(
    path: &Path,
    asset_id: Uuid,
    fallback_title: &str,
) -> CoreResult<StructuredDocumentPayload> {
    let mut archive = open_bounded_zip(path)?;

    let mut shared_strings: Vec<String> = Vec::new();
    if let Some(ss_xml) = read_bounded_zip_entry(&mut archive, "xl/sharedStrings.xml") {
        if let Some(doc) = parse_safe_xml(&ss_xml) {
            for si in doc
                .root_element()
                .children()
                .filter(|n| n.has_tag_name("si"))
            {
                let mut text = String::new();
                for child in si.children() {
                    if child.has_tag_name("rPh") {
                        continue;
                    }
                    if child.has_tag_name("t") {
                        if let Some(t) = child.text() {
                            text.push_str(t);
                        }
                    } else if child.has_tag_name("r") {
                        for t_node in child.children().filter(|n| n.has_tag_name("t")) {
                            if let Some(t) = t_node.text() {
                                text.push_str(t);
                            }
                        }
                    }
                }
                shared_strings.push(text);
            }
        }
    }

    let mut rel_targets: HashMap<String, String> = HashMap::new();
    if let Some(rels_xml) = read_bounded_zip_entry(&mut archive, "xl/_rels/workbook.xml.rels") {
        if let Some(doc) = parse_safe_xml(&rels_xml) {
            for rel in doc
                .root_element()
                .children()
                .filter(|n| n.has_tag_name("Relationship"))
            {
                if let (Some(id), Some(target)) = (rel.attribute("Id"), rel.attribute("Target")) {
                    let normalized = if let Some(stripped) = target.strip_prefix('/') {
                        stripped.to_string()
                    } else if target.starts_with("xl/") {
                        target.to_string()
                    } else {
                        format!("xl/{target}")
                    };
                    rel_targets.insert(id.to_string(), normalized);
                }
            }
        }
    }

    let mut sheet_entries: Vec<(String, String)> = Vec::new();
    if let Some(wb_xml) = read_bounded_zip_entry(&mut archive, "xl/workbook.xml") {
        if let Some(doc) = parse_safe_xml(&wb_xml) {
            for (idx, s) in doc
                .descendants()
                .filter(|n| n.has_tag_name("sheet"))
                .take(64)
                .enumerate()
            {
                let name = s
                    .attribute("name")
                    .map(String::from)
                    .unwrap_or_else(|| format!("Sheet{}", idx + 1));
                let rid = s
                    .attributes()
                    .find(|a| {
                        a.name() == "id"
                            && a.namespace()
                                .is_some_and(|ns| ns.ends_with("/relationships"))
                    })
                    .map(|a| a.value());
                if let Some(target) = rid.and_then(|id| rel_targets.get(id)) {
                    sheet_entries.push((name, target.clone()));
                }
            }
        }
    }

    let mut sheets = Vec::new();
    let mut blocks = Vec::new();
    let mut plain_parts = Vec::new();

    for (sheet_idx, (sheet_name, target_path)) in sheet_entries.into_iter().enumerate() {
        let Some(sheet_xml) = read_bounded_zip_entry(&mut archive, &target_path) else {
            continue;
        };
        let Some(doc) = parse_safe_xml(&sheet_xml) else {
            continue;
        };
        let Some(sheet_data) = doc.descendants().find(|n| n.has_tag_name("sheetData")) else {
            continue;
        };

        let mut raw_rows: Vec<(usize, Vec<String>, BTreeMap<usize, String>)> = Vec::new();
        let mut max_cols = 0usize;
        for (fallback_row, row_node) in sheet_data
            .children()
            .filter(|n| n.has_tag_name("row"))
            .take(MAX_SHEET_ROWS)
            .enumerate()
        {
            let row_number = row_node
                .attribute("r")
                .and_then(|v| v.parse::<usize>().ok())
                .unwrap_or(fallback_row + 1);
            let mut values: Vec<String> = Vec::new();
            let mut formulas: BTreeMap<usize, String> = BTreeMap::new();
            for cell in row_node.children().filter(|n| n.has_tag_name("c")) {
                let col_idx = cell
                    .attribute("r")
                    .and_then(decode_excel_col_index)
                    .unwrap_or(values.len());
                if col_idx >= 256 {
                    continue;
                }
                if values.len() <= col_idx {
                    values.resize(col_idx + 1, String::new());
                }
                if let Some(f_text) = cell
                    .children()
                    .find(|n| n.has_tag_name("f"))
                    .and_then(|n| n.text())
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                {
                    formulas.insert(col_idx, format!("={}", f_text.trim_start_matches('=')));
                }
                let cell_type = cell.attribute("t").unwrap_or("");
                let raw_val = cell
                    .children()
                    .find(|n| n.has_tag_name("v"))
                    .and_then(|n| n.text())
                    .unwrap_or("");
                let resolved = match cell_type {
                    "s" => raw_val
                        .trim()
                        .parse::<usize>()
                        .ok()
                        .and_then(|i| shared_strings.get(i))
                        .cloned()
                        .unwrap_or_default(),
                    "inlineStr" => {
                        let mut s = String::new();
                        for t in cell.descendants().filter(|n| n.has_tag_name("t")) {
                            if let Some(txt) = t.text() {
                                s.push_str(txt);
                            }
                        }
                        s
                    }
                    "b" => {
                        if raw_val == "1" {
                            "TRUE".to_string()
                        } else {
                            "FALSE".to_string()
                        }
                    }
                    _ => raw_val.to_string(),
                };
                values[col_idx] = resolved;
            }
            if values.iter().any(|v| !v.trim().is_empty()) || !formulas.is_empty() {
                max_cols = max_cols.max(values.len());
                raw_rows.push((row_number, values, formulas));
            }
        }

        for (_, vals, _) in &mut raw_rows {
            if vals.len() < max_cols {
                vals.resize(max_cols, String::new());
            }
        }

        let (headers, data_rows) = if let Some((_, first_vals, first_formulas)) = raw_rows.first() {
            if first_formulas.is_empty() {
                let hdrs = first_vals.clone();
                let rest: Vec<SpreadsheetRow> = raw_rows
                    .into_iter()
                    .skip(1)
                    .map(|(row_number, values, formulas_by_col)| SpreadsheetRow {
                        id: format!("sheet-{sheet_idx}-row-{row_number}"),
                        row_number,
                        values,
                        formulas_by_col,
                    })
                    .collect();
                (hdrs, rest)
            } else {
                let hdrs = (0..max_cols).map(|c| format!("列 {}", c + 1)).collect();
                let rest: Vec<SpreadsheetRow> = raw_rows
                    .into_iter()
                    .map(|(row_number, values, formulas_by_col)| SpreadsheetRow {
                        id: format!("sheet-{sheet_idx}-row-{row_number}"),
                        row_number,
                        values,
                        formulas_by_col,
                    })
                    .collect();
                (hdrs, rest)
            }
        } else {
            (Vec::new(), Vec::new())
        };

        let suggested_pk = suggest_primary_key_column(&headers, &data_rows);
        let mut table_rows_preview = Vec::new();
        if !headers.is_empty() {
            table_rows_preview.push(headers.clone());
        }
        for row in data_rows.iter().take(200) {
            table_rows_preview.push(row.values.clone());
        }
        let block_text = table_rows_preview
            .iter()
            .map(|r| r.join("\t"))
            .collect::<Vec<_>>()
            .join("\n");
        plain_parts.push(format!("{sheet_name}\n{block_text}"));

        blocks.push(DocumentBlock {
            id: format!("sheet-{sheet_idx}"),
            index: blocks.len(),
            kind: DocumentBlockKind::Table,
            heading_level: None,
            section_title: Some(sheet_name.clone()),
            text: block_text,
            table_rows: table_rows_preview,
            page_number: Some((sheet_idx + 1) as i32),
            native_revisions: Vec::new(),
            comment_ids: Vec::new(),
            is_protected_complex: true,
            protection_reason: Some("电子表格仅支持只读精细对比".to_string()),
            xml_paragraph_index: None,
        });

        sheets.push(SpreadsheetSheet {
            name: sheet_name,
            sheet_index: sheet_idx,
            headers,
            rows: data_rows,
            column_count: max_cols,
            suggested_primary_key_col: suggested_pk,
        });
    }

    let plain_text = plain_parts.join("\n\n");
    let word_count = count_document_words(&plain_text);
    let page_count = (sheets.len() as i32).max(1);

    Ok(StructuredDocumentPayload {
        asset_id,
        format_family: DocumentFormatFamily::Xlsx.raw_value().to_string(),
        title: fallback_title.to_string(),
        author_or_editor: None,
        word_count,
        page_count,
        has_text_layer: !plain_text.trim().is_empty(),
        has_native_revisions: false,
        is_red_header_style: false,
        blocks,
        sheets,
        comments: Vec::new(),
        plain_text,
    })
}

// =============================================================================
// 3. PPTX, OpenDocument & EPUB Parsers
// =============================================================================

fn parse_pptx(
    path: &Path,
    asset_id: Uuid,
    fallback_title: &str,
) -> CoreResult<StructuredDocumentPayload> {
    let mut archive = open_bounded_zip(path)?;
    let mut slide_names: Vec<(usize, String)> = Vec::new();
    for idx in 0..archive.len() {
        if let Ok(entry) = archive.by_index(idx) {
            let name = entry.name().to_string();
            if let Some(rest) = name.strip_prefix("ppt/slides/slide") {
                if let Some(num_str) = rest.strip_suffix(".xml") {
                    if let Ok(num) = num_str.parse::<usize>() {
                        slide_names.push((num, name));
                    }
                }
            }
        }
    }
    slide_names.sort_by_key(|(num, _)| *num);

    let mut blocks = Vec::new();
    for (num, name) in slide_names.into_iter().take(256) {
        let Some(xml) = read_bounded_zip_entry(&mut archive, &name) else {
            continue;
        };
        let Some(doc) = parse_safe_xml(&xml) else {
            continue;
        };
        let mut lines = Vec::new();
        for p in doc.descendants().filter(|n| n.has_tag_name("p")) {
            let mut line = String::new();
            for t in p.descendants().filter(|n| n.has_tag_name("t")) {
                if let Some(txt) = t.text() {
                    line.push_str(txt);
                }
            }
            let trimmed = line.trim();
            if !trimmed.is_empty() {
                lines.push(trimmed.to_string());
            }
        }
        let text = lines.join("\n");
        if !text.is_empty() {
            blocks.push(DocumentBlock {
                id: format!("slide-{num}"),
                index: blocks.len(),
                kind: DocumentBlockKind::Slide,
                heading_level: None,
                section_title: Some(format!("第 {num} 页")),
                text,
                table_rows: Vec::new(),
                page_number: Some(num as i32),
                native_revisions: Vec::new(),
                comment_ids: Vec::new(),
                is_protected_complex: true,
                protection_reason: Some("演示文稿仅支持只读对比".to_string()),
                xml_paragraph_index: None,
            });
        }
    }

    let plain_text = blocks
        .iter()
        .map(|b| b.text.as_str())
        .collect::<Vec<_>>()
        .join("\n\n");
    let word_count = count_document_words(&plain_text);
    let page_count = (blocks.len() as i32).max(1);

    Ok(StructuredDocumentPayload {
        asset_id,
        format_family: DocumentFormatFamily::Pptx.raw_value().to_string(),
        title: fallback_title.to_string(),
        author_or_editor: None,
        word_count,
        page_count,
        has_text_layer: !plain_text.trim().is_empty(),
        has_native_revisions: false,
        is_red_header_style: false,
        blocks,
        sheets: Vec::new(),
        comments: Vec::new(),
        plain_text,
    })
}

fn parse_opendocument(
    path: &Path,
    asset_id: Uuid,
    fallback_title: &str,
    family: DocumentFormatFamily,
) -> CoreResult<StructuredDocumentPayload> {
    let mut archive = open_bounded_zip(path)?;
    let mut author = None;
    if let Some(meta_xml) = read_bounded_zip_entry(&mut archive, "meta.xml") {
        if let Some(doc) = parse_safe_xml(&meta_xml) {
            author = doc
                .descendants()
                .find(|n| n.has_tag_name("creator"))
                .and_then(|n| n.text())
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(String::from);
        }
    }
    let content_xml = read_bounded_zip_entry(&mut archive, "content.xml")
        .ok_or_else(|| CoreError::Media("ODF 文档缺少 content.xml".to_string()))?;
    let doc = parse_safe_xml(&content_xml)
        .ok_or_else(|| CoreError::Media("ODF content.xml 格式异常".to_string()))?;

    let mut blocks = Vec::new();
    for node in doc.descendants() {
        if node.has_tag_name("h") || node.has_tag_name("p") {
            let mut text = String::new();
            for desc in node.descendants() {
                if desc.is_text() {
                    if let Some(t) = desc.text() {
                        text.push_str(t);
                    }
                } else if desc.has_tag_name("s") {
                    text.push(' ');
                } else if desc.has_tag_name("tab") {
                    text.push('\t');
                } else if desc.has_tag_name("line-break") {
                    text.push('\n');
                }
            }
            let trimmed = text.trim().to_string();
            if trimmed.is_empty() {
                continue;
            }
            let is_heading = node.has_tag_name("h");
            blocks.push(DocumentBlock {
                id: format!("odf-{}", blocks.len()),
                index: blocks.len(),
                kind: if is_heading {
                    DocumentBlockKind::Heading
                } else {
                    DocumentBlockKind::Paragraph
                },
                heading_level: is_heading.then_some(1),
                section_title: None,
                text: trimmed,
                table_rows: Vec::new(),
                page_number: None,
                native_revisions: Vec::new(),
                comment_ids: Vec::new(),
                is_protected_complex: true,
                protection_reason: Some("ODF 文档仅支持只读对比".to_string()),
                xml_paragraph_index: None,
            });
        }
    }

    let plain_text = blocks
        .iter()
        .map(|b| b.text.as_str())
        .collect::<Vec<_>>()
        .join("\n\n");
    let word_count = count_document_words(&plain_text);

    Ok(StructuredDocumentPayload {
        asset_id,
        format_family: family.raw_value().to_string(),
        title: fallback_title.to_string(),
        author_or_editor: author,
        word_count,
        page_count: (word_count / 550).max(1),
        has_text_layer: !plain_text.trim().is_empty(),
        has_native_revisions: false,
        is_red_header_style: false,
        blocks,
        sheets: Vec::new(),
        comments: Vec::new(),
        plain_text,
    })
}

fn parse_epub(
    path: &Path,
    asset_id: Uuid,
    fallback_title: &str,
) -> CoreResult<StructuredDocumentPayload> {
    let mut archive = open_bounded_zip(path)?;
    let mut html_entries: Vec<String> = Vec::new();
    for idx in 0..archive.len() {
        if let Ok(entry) = archive.by_index(idx) {
            let name = entry.name().to_string();
            let lower = name.to_ascii_lowercase();
            if lower.ends_with(".xhtml") || lower.ends_with(".html") || lower.ends_with(".htm") {
                html_entries.push(name);
            }
        }
    }
    html_entries.sort();

    let mut blocks = Vec::new();
    for entry_name in html_entries.into_iter().take(64) {
        let Some(html) = read_bounded_zip_entry(&mut archive, &entry_name) else {
            continue;
        };
        let document = scraper::Html::parse_document(&html);
        if let Ok(selector) = scraper::Selector::parse("h1, h2, h3, p, li") {
            for el in document.select(&selector) {
                let txt: String = el.text().collect::<Vec<_>>().join("");
                let trimmed = txt.trim().to_string();
                if trimmed.is_empty() {
                    continue;
                }
                let tag = el.value().name();
                let kind = match tag {
                    "h1" | "h2" | "h3" => DocumentBlockKind::Heading,
                    "li" => DocumentBlockKind::ListItem,
                    _ => DocumentBlockKind::Paragraph,
                };
                blocks.push(DocumentBlock {
                    id: format!("epub-{}", blocks.len()),
                    index: blocks.len(),
                    kind,
                    heading_level: match tag {
                        "h1" => Some(1),
                        "h2" => Some(2),
                        "h3" => Some(3),
                        _ => None,
                    },
                    section_title: None,
                    text: trimmed,
                    table_rows: Vec::new(),
                    page_number: None,
                    native_revisions: Vec::new(),
                    comment_ids: Vec::new(),
                    is_protected_complex: true,
                    protection_reason: Some("EPUB 电子书仅支持只读对比".to_string()),
                    xml_paragraph_index: None,
                });
            }
        }
    }

    let plain_text = blocks
        .iter()
        .map(|b| b.text.as_str())
        .collect::<Vec<_>>()
        .join("\n\n");
    let word_count = count_document_words(&plain_text);

    Ok(StructuredDocumentPayload {
        asset_id,
        format_family: DocumentFormatFamily::Epub.raw_value().to_string(),
        title: fallback_title.to_string(),
        author_or_editor: None,
        word_count,
        page_count: (word_count / 550).max(1),
        has_text_layer: !plain_text.trim().is_empty(),
        has_native_revisions: false,
        is_red_header_style: false,
        blocks,
        sheets: Vec::new(),
        comments: Vec::new(),
        plain_text,
    })
}

// =============================================================================
// 4. Native PDF Stream Text & Scanned Detector
// =============================================================================

fn find_bytes(haystack: &[u8], needle: &[u8], start: usize) -> Option<usize> {
    if needle.is_empty() || start + needle.len() > haystack.len() {
        return None;
    }
    haystack[start..]
        .windows(needle.len())
        .position(|w| w == needle)
        .map(|pos| start + pos)
}

fn decode_pdf_literal_string(raw: &[u8]) -> String {
    let mut bytes = Vec::with_capacity(raw.len());
    let mut i = 0;
    while i < raw.len() {
        if raw[i] == b'\\' && i + 1 < raw.len() {
            i += 1;
            match raw[i] {
                b'n' => bytes.push(b'\n'),
                b'r' => bytes.push(b'\r'),
                b't' => bytes.push(b'\t'),
                b'b' => bytes.push(0x08),
                b'f' => bytes.push(0x0C),
                b'(' | b')' | b'\\' => bytes.push(raw[i]),
                b'0'..=b'7' => {
                    let mut oct = (raw[i] - b'0') as u16;
                    for _ in 0..2 {
                        if i + 1 < raw.len() && (b'0'..=b'7').contains(&raw[i + 1]) {
                            i += 1;
                            oct = oct * 8 + (raw[i] - b'0') as u16;
                        } else {
                            break;
                        }
                    }
                    bytes.push((oct & 0xFF) as u8);
                }
                other => bytes.push(other),
            }
        } else {
            bytes.push(raw[i]);
        }
        i += 1;
    }
    if bytes.starts_with(&[0xFE, 0xFF]) {
        let (cow, _, _) = UTF_16BE.decode(&bytes[2..]);
        cow.into_owned()
    } else if let Ok(s) = std::str::from_utf8(&bytes) {
        s.to_string()
    } else {
        bytes
            .iter()
            .map(|&b| {
                if (0x20..=0x7E).contains(&b) {
                    b as char
                } else {
                    ' '
                }
            })
            .collect()
    }
}

fn decode_pdf_hex_string(hex_bytes: &[u8]) -> String {
    let mut nibbles = Vec::with_capacity(hex_bytes.len());
    for &b in hex_bytes {
        let val = match b {
            b'0'..=b'9' => Some(b - b'0'),
            b'a'..=b'f' => Some(b - b'a' + 10),
            b'A'..=b'F' => Some(b - b'A' + 10),
            _ => None,
        };
        if let Some(v) = val {
            nibbles.push(v);
        }
    }
    if nibbles.len() % 2 == 1 {
        nibbles.push(0);
    }
    let bytes: Vec<u8> = nibbles
        .chunks_exact(2)
        .map(|pair| (pair[0] << 4) | pair[1])
        .collect();
    if bytes.starts_with(&[0xFE, 0xFF]) {
        let (cow, _, _) = UTF_16BE.decode(&bytes[2..]);
        cow.into_owned()
    } else if bytes.len() >= 2
        && bytes.len() % 2 == 0
        && bytes.iter().step_by(2).any(|&b| b >= 0x4E)
    {
        let (cow, _, _) = UTF_16BE.decode(&bytes);
        cow.into_owned()
    } else if let Ok(s) = std::str::from_utf8(&bytes) {
        s.to_string()
    } else {
        String::new()
    }
}

fn extract_pdf_text_from_content_stream(stream: &[u8], out: &mut String) {
    let mut i = 0;
    let mut in_bt = false;
    while i < stream.len() {
        if !in_bt {
            if stream[i..].starts_with(b"BT")
                && (i == 0 || stream[i - 1].is_ascii_whitespace())
                && (i + 2 == stream.len() || stream[i + 2].is_ascii_whitespace())
            {
                in_bt = true;
                i += 2;
                continue;
            }
            i += 1;
            continue;
        }
        if stream[i..].starts_with(b"ET")
            && (i == 0 || stream[i - 1].is_ascii_whitespace())
            && (i + 2 == stream.len() || stream[i + 2].is_ascii_whitespace())
        {
            in_bt = false;
            if !out.ends_with('\n') && !out.is_empty() {
                out.push('\n');
            }
            i += 2;
            continue;
        }
        if stream[i] == b'(' {
            let start = i + 1;
            let mut depth = 1usize;
            i += 1;
            while i < stream.len() && depth > 0 {
                if stream[i] == b'\\' {
                    i += 2;
                    continue;
                }
                if stream[i] == b'(' {
                    depth += 1;
                } else if stream[i] == b')' {
                    depth -= 1;
                }
                i += 1;
            }
            let end = i.saturating_sub(1);
            if end >= start {
                let decoded = decode_pdf_literal_string(&stream[start..end]);
                out.push_str(&decoded);
            }
            continue;
        }
        if stream[i] == b'<' && i + 1 < stream.len() && stream[i + 1] != b'<' {
            let start = i + 1;
            if let Some(end_rel) = stream[start..].iter().position(|&b| b == b'>') {
                let decoded = decode_pdf_hex_string(&stream[start..start + end_rel]);
                out.push_str(&decoded);
                i = start + end_rel + 1;
                continue;
            }
        }
        if stream[i..].starts_with(b"T*")
            || stream[i..].starts_with(b"TD")
            || stream[i..].starts_with(b"Td")
        {
            if !out.ends_with('\n') && !out.is_empty() {
                out.push('\n');
            }
            i += 2;
            continue;
        }
        i += 1;
    }
}

fn parse_pdf(
    path: &Path,
    asset_id: Uuid,
    fallback_title: &str,
) -> CoreResult<StructuredDocumentPayload> {
    let file = File::open(path)?;
    let mut bytes = Vec::new();
    file.take(64 * 1024 * 1024).read_to_end(&mut bytes)?;

    // Count `/Type /Page` (excluding `/Type /Pages`)
    let mut page_count = 0i32;
    let mut cursor = 0;
    while let Some(pos) = find_bytes(&bytes, b"/Type", cursor) {
        let mut p = pos + 5;
        while p < bytes.len() && bytes[p].is_ascii_whitespace() {
            p += 1;
        }
        if bytes[p..].starts_with(b"/Page")
            && !bytes.get(p + 5).is_some_and(|b| b.is_ascii_alphabetic())
        {
            page_count += 1;
        }
        cursor = p.max(pos + 5);
    }

    let mut extracted = String::new();
    let mut scan = 0;
    let mut streams_processed = 0usize;
    while let Some(s_pos) = find_bytes(&bytes, b"stream", scan) {
        if streams_processed >= 256 || extracted.len() >= 512 * 1024 {
            break;
        }
        let header_start = s_pos.saturating_sub(512);
        let header = &bytes[header_start..s_pos];
        let mut data_start = s_pos + 6;
        if bytes.get(data_start) == Some(&b'\r') {
            data_start += 1;
        }
        if bytes.get(data_start) == Some(&b'\n') {
            data_start += 1;
        }
        let Some(end_pos) = find_bytes(&bytes, b"endstream", data_start) else {
            break;
        };
        let raw_stream = &bytes[data_start..end_pos];
        let is_flate = find_bytes(header, b"FlateDecode", 0).is_some();
        let is_image = find_bytes(header, b"/Image", 0).is_some();
        if !is_image && raw_stream.len() <= 8 * 1024 * 1024 {
            if is_flate {
                let mut decompressed = Vec::new();
                let ok = ZlibDecoder::new(raw_stream)
                    .take(4 * 1024 * 1024)
                    .read_to_end(&mut decompressed)
                    .is_ok()
                    || {
                        decompressed.clear();
                        DeflateDecoder::new(raw_stream)
                            .take(4 * 1024 * 1024)
                            .read_to_end(&mut decompressed)
                            .is_ok()
                    };
                if ok && !decompressed.is_empty() {
                    extract_pdf_text_from_content_stream(&decompressed, &mut extracted);
                }
            } else {
                extract_pdf_text_from_content_stream(raw_stream, &mut extracted);
            }
            streams_processed += 1;
        }
        scan = end_pos + 9;
    }

    let paras = split_plain_paragraphs(&extracted);
    let non_ws_chars = paras
        .iter()
        .map(|p| p.chars().filter(|c| !c.is_whitespace()).count())
        .sum::<usize>();
    let has_text_layer = non_ws_chars >= 24;
    let blocks: Vec<DocumentBlock> = paras
        .iter()
        .enumerate()
        .map(|(idx, p)| DocumentBlock {
            id: format!("pdf-{idx}"),
            index: idx,
            kind: DocumentBlockKind::Paragraph,
            heading_level: None,
            section_title: None,
            text: p.clone(),
            table_rows: Vec::new(),
            page_number: None,
            native_revisions: Vec::new(),
            comment_ids: Vec::new(),
            is_protected_complex: true,
            protection_reason: Some("PDF 文档仅支持只读对比".to_string()),
            xml_paragraph_index: None,
        })
        .collect();
    let plain_text = paras.join("\n\n");
    let word_count = count_document_words(&plain_text);

    Ok(StructuredDocumentPayload {
        asset_id,
        format_family: DocumentFormatFamily::Pdf.raw_value().to_string(),
        title: fallback_title.to_string(),
        author_or_editor: None,
        word_count,
        page_count: page_count.max(1),
        has_text_layer,
        has_native_revisions: false,
        is_red_header_style: false,
        blocks,
        sheets: Vec::new(),
        comments: Vec::new(),
        plain_text,
    })
}

// =============================================================================
// 5. Markdown, CSV/TSV & Plain Text Parsers
// =============================================================================

fn read_text_file(path: &Path) -> CoreResult<String> {
    let file = File::open(path)?;
    let mut bytes = Vec::new();
    file.take(MAX_PLAIN_TEXT_BYTES).read_to_end(&mut bytes)?;
    Ok(decode_multi_encoding_text(&bytes))
}

fn parse_markdown(
    path: &Path,
    asset_id: Uuid,
    fallback_title: &str,
) -> CoreResult<StructuredDocumentPayload> {
    let raw = read_text_file(path)?;
    let mut options = MdOptions::empty();
    options.insert(MdOptions::ENABLE_TABLES);
    options.insert(MdOptions::ENABLE_STRIKETHROUGH);

    let parser = MdParser::new_ext(&raw, options);
    let mut blocks: Vec<DocumentBlock> = Vec::new();
    let mut current_kind: Option<DocumentBlockKind> = None;
    let mut current_heading_lvl: Option<i32> = None;
    let mut current_section: Option<String> = None;
    let mut buf = String::new();
    let mut table_rows: Vec<Vec<String>> = Vec::new();
    let mut current_row: Vec<String> = Vec::new();
    let mut cell_buf = String::new();
    let mut in_table = false;
    let mut in_cell = false;

    let flush_buf = |blocks: &mut Vec<DocumentBlock>,
                     kind: DocumentBlockKind,
                     heading_level: Option<i32>,
                     section: &mut Option<String>,
                     buf: &mut String| {
        let trimmed = buf.trim().to_string();
        buf.clear();
        if trimmed.is_empty() {
            return;
        }
        if kind == DocumentBlockKind::Heading {
            *section = Some(trimmed.clone());
        }
        let idx = blocks.len();
        blocks.push(DocumentBlock {
            id: format!("md-{idx}"),
            index: idx,
            kind,
            heading_level,
            section_title: section.clone(),
            text: trimmed,
            table_rows: Vec::new(),
            page_number: None,
            native_revisions: Vec::new(),
            comment_ids: Vec::new(),
            is_protected_complex: false,
            protection_reason: None,
            xml_paragraph_index: None,
        });
    };

    for event in parser {
        match event {
            MdEvent::Start(Tag::Heading { level, .. }) => {
                current_kind = Some(DocumentBlockKind::Heading);
                current_heading_lvl = Some(match level {
                    HeadingLevel::H1 => 1,
                    HeadingLevel::H2 => 2,
                    HeadingLevel::H3 => 3,
                    HeadingLevel::H4 => 4,
                    HeadingLevel::H5 => 5,
                    HeadingLevel::H6 => 6,
                });
                buf.clear();
            }
            MdEvent::End(TagEnd::Heading(_)) => {
                flush_buf(
                    &mut blocks,
                    DocumentBlockKind::Heading,
                    current_heading_lvl.take(),
                    &mut current_section,
                    &mut buf,
                );
                current_kind = None;
            }
            MdEvent::Start(Tag::Paragraph) => {
                if current_kind.is_none() {
                    current_kind = Some(DocumentBlockKind::Paragraph);
                    buf.clear();
                }
            }
            MdEvent::End(TagEnd::Paragraph) => {
                if current_kind == Some(DocumentBlockKind::Paragraph) {
                    flush_buf(
                        &mut blocks,
                        DocumentBlockKind::Paragraph,
                        None,
                        &mut current_section,
                        &mut buf,
                    );
                    current_kind = None;
                }
            }
            MdEvent::Start(Tag::Item) => {
                current_kind = Some(DocumentBlockKind::ListItem);
                buf.clear();
            }
            MdEvent::End(TagEnd::Item) => {
                flush_buf(
                    &mut blocks,
                    DocumentBlockKind::ListItem,
                    None,
                    &mut current_section,
                    &mut buf,
                );
                current_kind = None;
            }
            MdEvent::Start(Tag::BlockQuote(_)) => {
                current_kind = Some(DocumentBlockKind::Quote);
                buf.clear();
            }
            MdEvent::End(TagEnd::BlockQuote(_)) => {
                flush_buf(
                    &mut blocks,
                    DocumentBlockKind::Quote,
                    None,
                    &mut current_section,
                    &mut buf,
                );
                current_kind = None;
            }
            MdEvent::Start(Tag::CodeBlock(_)) => {
                current_kind = Some(DocumentBlockKind::CodeBlock);
                buf.clear();
            }
            MdEvent::End(TagEnd::CodeBlock) => {
                flush_buf(
                    &mut blocks,
                    DocumentBlockKind::CodeBlock,
                    None,
                    &mut current_section,
                    &mut buf,
                );
                current_kind = None;
            }
            MdEvent::Start(Tag::Table(_)) => {
                in_table = true;
                table_rows.clear();
            }
            MdEvent::End(TagEnd::Table) => {
                in_table = false;
                if !table_rows.is_empty() {
                    let text_repr = table_rows
                        .iter()
                        .map(|r| r.join(" | "))
                        .collect::<Vec<_>>()
                        .join("\n");
                    let idx = blocks.len();
                    blocks.push(DocumentBlock {
                        id: format!("md-tbl-{idx}"),
                        index: idx,
                        kind: DocumentBlockKind::Table,
                        heading_level: None,
                        section_title: current_section.clone(),
                        text: text_repr,
                        table_rows: std::mem::take(&mut table_rows),
                        page_number: None,
                        native_revisions: Vec::new(),
                        comment_ids: Vec::new(),
                        is_protected_complex: false,
                        protection_reason: None,
                        xml_paragraph_index: None,
                    });
                }
            }
            MdEvent::Start(Tag::TableHead) | MdEvent::Start(Tag::TableRow) => {
                current_row.clear();
            }
            MdEvent::End(TagEnd::TableHead) | MdEvent::End(TagEnd::TableRow) => {
                if !current_row.is_empty() {
                    table_rows.push(std::mem::take(&mut current_row));
                }
            }
            MdEvent::Start(Tag::TableCell) => {
                in_cell = true;
                cell_buf.clear();
            }
            MdEvent::End(TagEnd::TableCell) => {
                in_cell = false;
                current_row.push(cell_buf.trim().to_string());
                cell_buf.clear();
            }
            MdEvent::Text(t) | MdEvent::Code(t) => {
                if in_table && in_cell {
                    cell_buf.push_str(&t);
                } else {
                    buf.push_str(&t);
                }
            }
            MdEvent::SoftBreak | MdEvent::HardBreak => {
                if in_table && in_cell {
                    cell_buf.push(' ');
                } else {
                    buf.push('\n');
                }
            }
            _ => {}
        }
    }

    if blocks.is_empty() && !raw.trim().is_empty() {
        for (idx, para) in split_plain_paragraphs(&raw).into_iter().enumerate() {
            blocks.push(DocumentBlock {
                id: format!("md-{idx}"),
                index: idx,
                kind: DocumentBlockKind::Paragraph,
                heading_level: None,
                section_title: None,
                text: para,
                table_rows: Vec::new(),
                page_number: None,
                native_revisions: Vec::new(),
                comment_ids: Vec::new(),
                is_protected_complex: false,
                protection_reason: None,
                xml_paragraph_index: None,
            });
        }
    }

    let word_count = count_document_words(&raw);
    Ok(StructuredDocumentPayload {
        asset_id,
        format_family: DocumentFormatFamily::Markdown.raw_value().to_string(),
        title: fallback_title.to_string(),
        author_or_editor: None,
        word_count,
        page_count: (word_count / 550).max(1),
        has_text_layer: !raw.trim().is_empty(),
        has_native_revisions: false,
        is_red_header_style: false,
        blocks,
        sheets: Vec::new(),
        comments: Vec::new(),
        plain_text: raw,
    })
}

fn parse_csv_line(line: &str, delimiter: char) -> Vec<String> {
    let mut fields = Vec::new();
    let mut current = String::new();
    let mut in_quotes = false;
    let mut chars = line.chars().peekable();
    while let Some(ch) = chars.next() {
        if ch == '"' {
            if in_quotes && chars.peek() == Some(&'"') {
                chars.next();
                current.push('"');
            } else {
                in_quotes = !in_quotes;
            }
        } else if ch == delimiter && !in_quotes {
            fields.push(current.trim().to_string());
            current.clear();
        } else {
            current.push(ch);
        }
    }
    fields.push(current.trim().to_string());
    fields
}

fn parse_delimited(
    path: &Path,
    asset_id: Uuid,
    fallback_title: &str,
    is_tsv: bool,
) -> CoreResult<StructuredDocumentPayload> {
    let raw = read_text_file(path)?;
    let delim = if is_tsv { '\t' } else { ',' };
    let parsed_rows: Vec<Vec<String>> = raw
        .lines()
        .filter(|l| !l.trim().is_empty())
        .take(MAX_SHEET_ROWS)
        .map(|l| parse_csv_line(l, delim))
        .collect();
    let max_cols = parsed_rows.iter().map(Vec::len).max().unwrap_or(0);
    let headers = parsed_rows.first().cloned().unwrap_or_default();
    let rows: Vec<SpreadsheetRow> = parsed_rows
        .iter()
        .skip(1)
        .enumerate()
        .map(|(i, vals)| {
            let mut padded = vals.clone();
            if padded.len() < max_cols {
                padded.resize(max_cols, String::new());
            }
            SpreadsheetRow {
                id: format!("csv-row-{}", i + 2),
                row_number: i + 2,
                values: padded,
                formulas_by_col: BTreeMap::new(),
            }
        })
        .collect();
    let suggested_pk = suggest_primary_key_column(&headers, &rows);
    let sheet = SpreadsheetSheet {
        name: fallback_title.to_string(),
        sheet_index: 0,
        headers,
        rows,
        column_count: max_cols,
        suggested_primary_key_col: suggested_pk,
    };
    let blocks = split_plain_paragraphs(&raw)
        .into_iter()
        .enumerate()
        .map(|(idx, line)| DocumentBlock {
            id: format!("csv-{idx}"),
            index: idx,
            kind: DocumentBlockKind::Paragraph,
            heading_level: None,
            section_title: None,
            text: line,
            table_rows: Vec::new(),
            page_number: None,
            native_revisions: Vec::new(),
            comment_ids: Vec::new(),
            is_protected_complex: false,
            protection_reason: None,
            xml_paragraph_index: None,
        })
        .collect();
    let word_count = count_document_words(&raw);
    Ok(StructuredDocumentPayload {
        asset_id,
        format_family: DocumentFormatFamily::Xlsx.raw_value().to_string(),
        title: fallback_title.to_string(),
        author_or_editor: None,
        word_count,
        page_count: 1,
        has_text_layer: !raw.trim().is_empty(),
        has_native_revisions: false,
        is_red_header_style: false,
        blocks,
        sheets: vec![sheet],
        comments: Vec::new(),
        plain_text: raw,
    })
}

fn parse_plain_text_doc(
    path: &Path,
    asset_id: Uuid,
    fallback_title: &str,
    family: DocumentFormatFamily,
) -> CoreResult<StructuredDocumentPayload> {
    let raw = read_text_file(path)?;
    let paras = split_plain_paragraphs(&raw);
    let blocks = paras
        .iter()
        .enumerate()
        .map(|(idx, p)| DocumentBlock {
            id: format!("txt-{idx}"),
            index: idx,
            kind: DocumentBlockKind::Paragraph,
            heading_level: None,
            section_title: None,
            text: p.clone(),
            table_rows: Vec::new(),
            page_number: None,
            native_revisions: Vec::new(),
            comment_ids: Vec::new(),
            is_protected_complex: false,
            protection_reason: None,
            xml_paragraph_index: None,
        })
        .collect();
    let word_count = count_document_words(&raw);
    Ok(StructuredDocumentPayload {
        asset_id,
        format_family: family.raw_value().to_string(),
        title: fallback_title.to_string(),
        author_or_editor: None,
        word_count,
        page_count: (word_count / 550).max(1),
        has_text_layer: !raw.trim().is_empty(),
        has_native_revisions: false,
        is_red_header_style: false,
        blocks,
        sheets: Vec::new(),
        comments: Vec::new(),
        plain_text: raw,
    })
}

/// Scans an OLE Compound Binary File (`\xD0\xCF\x11\xE0`) for contiguous printable UTF-16LE CJK/ASCII runs (`>= 6` chars).
pub fn extract_ole_utf16_fallback(path: &Path, max_chars: usize) -> Option<String> {
    let file = File::open(path).ok()?;
    let mut bytes = Vec::new();
    file.take(16 * 1024 * 1024).read_to_end(&mut bytes).ok()?;
    if !bytes.starts_with(&[0xD0, 0xCF, 0x11, 0xE0]) {
        return None;
    }
    let mut runs: Vec<String> = Vec::new();
    let mut current = String::new();
    let mut total_chars = 0usize;

    let mut i = 0;
    while i + 1 < bytes.len() && total_chars < max_chars {
        let code = u16::from_le_bytes([bytes[i], bytes[i + 1]]);
        let ch = char::from_u32(u32::from(code));
        let printable = ch.is_some_and(|c| {
            matches!(c, ' '..='~' | '\u{3000}'..='\u{303F}' | '\u{4E00}'..='\u{9FFF}' | '\u{FF00}'..='\u{FFEF}')
        });
        if let Some(c) = ch.filter(|_| printable) {
            current.push(c);
        } else {
            let trimmed = current.trim();
            if trimmed.chars().count() >= 6
                && trimmed
                    .chars()
                    .any(|c| c.is_alphanumeric() || (c as u32) >= 0x4E00)
            {
                total_chars += trimmed.chars().count();
                runs.push(trimmed.to_string());
            }
            current.clear();
        }
        i += 2;
    }
    let trimmed = current.trim();
    if trimmed.chars().count() >= 6 {
        runs.push(trimmed.to_string());
    }
    if runs.is_empty() {
        None
    } else {
        Some(runs.join("\n"))
    }
}

async fn parse_legacy_office(
    path: &Path,
    asset_id: Uuid,
    fallback_title: &str,
    family: DocumentFormatFamily,
    legacy_provider: Option<&dyn LegacyDocumentTextProvider>,
) -> CoreResult<StructuredDocumentPayload> {
    let mut text = if let Some(provider) = legacy_provider {
        provider.extract_plain_text(path).await.ok().flatten()
    } else {
        None
    };
    if text.as_deref().map(str::trim).unwrap_or("").is_empty() {
        text = extract_ole_utf16_fallback(path, 128_000);
    }
    let plain_text = text.unwrap_or_default();
    let paras = split_plain_paragraphs(&plain_text);
    let blocks = paras
        .iter()
        .enumerate()
        .map(|(idx, p)| DocumentBlock {
            id: format!("legacy-{idx}"),
            index: idx,
            kind: DocumentBlockKind::Paragraph,
            heading_level: None,
            section_title: None,
            text: p.clone(),
            table_rows: Vec::new(),
            page_number: None,
            native_revisions: Vec::new(),
            comment_ids: Vec::new(),
            is_protected_complex: true,
            protection_reason: Some("旧版 Office 格式仅支持只读对比".to_string()),
            xml_paragraph_index: None,
        })
        .collect();
    let word_count = count_document_words(&plain_text);
    Ok(StructuredDocumentPayload {
        asset_id,
        format_family: family.raw_value().to_string(),
        title: fallback_title.to_string(),
        author_or_editor: None,
        word_count,
        page_count: (word_count / 550).max(1),
        has_text_layer: !plain_text.trim().is_empty(),
        has_native_revisions: false,
        is_red_header_style: false,
        blocks,
        sheets: Vec::new(),
        comments: Vec::new(),
        plain_text,
    })
}
