//! Scheme B zero-corruption 2-Way document synthesizer:
//! - Lossless `.md` / `.txt` block merge preserving original line endings (`\r\n` vs `\n`)
//! - Byte-preserving `.docx` ZIP surgical `<w:body>/<w:p>` replacement keeping `styles.xml`,
//!   headers/footers, numbering, media, `<w:pPr>`, and primary `<w:rPr>` 100% intact, with
//!   pre-commit `roxmltree` + `ZipArchive` validation.

use std::collections::HashMap;
use std::fs::File;
use std::io::{Read, Write};
use std::path::Path;

use roxmltree::{Document as XmlDoc, ParsingOptions};
use uuid::Uuid;
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

use crate::document_parser::{decode_multi_encoding_text, parse_docx};
use crate::error::{CoreError, CoreResult};
use crate::models::document::{
    DocumentComparisonReport, DocumentDiffChangeKind, DocumentFormatFamily, DocumentMergeChoice,
    DocumentMergeDecision,
};

fn escape_xml_text(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for ch in raw.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            _ => out.push(ch),
        }
    }
    out
}

fn build_docx_paragraph_xml(p_pr_xml: &str, r_pr_xml: &str, text: &str) -> String {
    let mut xml = String::with_capacity(p_pr_xml.len() + r_pr_xml.len() + text.len() + 64);
    xml.push_str("<w:p>");
    xml.push_str(p_pr_xml);
    xml.push_str("<w:r>");
    xml.push_str(r_pr_xml);
    let lines: Vec<&str> = text.split('\n').collect();
    for (idx, line) in lines.iter().enumerate() {
        if idx > 0 {
            xml.push_str("<w:br/>");
        }
        xml.push_str("<w:t xml:space=\"preserve\">");
        xml.push_str(&escape_xml_text(line));
        xml.push_str("</w:t>");
    }
    xml.push_str("</w:r></w:p>");
    xml
}

/// Synthesizes a new merged file at `output_path` according to `decisions`.
pub fn synthesize_merged_document_file(
    base_path: &Path,
    target_path: &Path,
    report: &DocumentComparisonReport,
    prefer_target_as_template: bool,
    decisions: &[DocumentMergeDecision],
    output_path: &Path,
) -> CoreResult<()> {
    if !report.can_synthesize_two_way {
        return Err(CoreError::InvalidOperation(
            report
                .synthesis_unavailable_reason
                .clone()
                .unwrap_or_else(|| "当前格式不支持双向合并".to_string()),
        ));
    }

    let family = DocumentFormatFamily::from_raw_str(&report.format_family);
    match family {
        DocumentFormatFamily::Markdown | DocumentFormatFamily::PlainText => {
            synthesize_plain_text_or_markdown(
                base_path,
                target_path,
                report,
                prefer_target_as_template,
                decisions,
                output_path,
            )
        }
        DocumentFormatFamily::Docx => synthesize_docx_surgical(
            base_path,
            target_path,
            report,
            prefer_target_as_template,
            decisions,
            output_path,
        ),
        _ => Err(CoreError::InvalidOperation(
            "当前格式仅支持只读精细对比，请使用系统默认应用修改原稿。".to_string(),
        )),
    }
}

fn synthesize_plain_text_or_markdown(
    base_path: &Path,
    target_path: &Path,
    report: &DocumentComparisonReport,
    prefer_target_as_template: bool,
    decisions: &[DocumentMergeDecision],
    output_path: &Path,
) -> CoreResult<()> {
    let template_path = if prefer_target_as_template {
        target_path
    } else {
        base_path
    };
    let mut raw_bytes = Vec::new();
    File::open(template_path)?.read_to_end(&mut raw_bytes)?;
    let decoded = decode_multi_encoding_text(&raw_bytes);
    let uses_crlf = decoded.contains("\r\n");

    let merged_lf = report.preview_merged_text(prefer_target_as_template, decisions);
    let final_text = if uses_crlf {
        merged_lf.replace('\n', "\r\n")
    } else {
        merged_lf
    };
    std::fs::write(output_path, final_text.as_bytes())?;
    Ok(())
}

/// Performs byte-preserving `.docx` surgical `<w:body>/<w:p>` replacement and validates output XML + ZIP.
fn synthesize_docx_surgical(
    base_path: &Path,
    target_path: &Path,
    report: &DocumentComparisonReport,
    prefer_target_as_template: bool,
    decisions: &[DocumentMergeDecision],
    output_path: &Path,
) -> CoreResult<()> {
    let template_path = if prefer_target_as_template {
        target_path
    } else {
        base_path
    };
    let template_file = File::open(template_path)?;
    let mut archive = ZipArchive::new(template_file)
        .map_err(|e| CoreError::Media(format!("无法打开模板 DOCX：{e}")))?;

    let mut original_doc_xml = String::new();
    {
        let mut entry = archive
            .by_name("word/document.xml")
            .map_err(|e| CoreError::Media(format!("模板 DOCX 缺少 word/document.xml：{e}")))?;
        entry.read_to_string(&mut original_doc_xml)?;
    }

    let xml_doc = XmlDoc::parse_with_options(
        &original_doc_xml,
        ParsingOptions {
            allow_dtd: false,
            nodes_limit: 500_000,
        },
    )
    .map_err(|e| CoreError::Media(format!("解析模板 XML 失败：{e}")))?;

    let body = xml_doc
        .root_element()
        .children()
        .find(|n| n.has_tag_name("body"))
        .ok_or_else(|| CoreError::Media("模板 DOCX 缺少正文节点".to_string()))?;

    // Map 0-based direct `<w:body>/<w:p>` ordinal -> (range, pPr slice, first rPr slice)
    let mut para_spans: Vec<(std::ops::Range<usize>, String, String)> = Vec::new();
    for child in body
        .children()
        .filter(|n| n.is_element() && n.has_tag_name("p"))
    {
        let p_range = child.range();
        let p_pr_xml = child
            .children()
            .find(|n| n.has_tag_name("pPr"))
            .map(|n| original_doc_xml[n.range()].to_string())
            .unwrap_or_default();
        let r_pr_xml = child
            .children()
            .filter(|n| n.has_tag_name("r"))
            .find_map(|r| r.children().find(|n| n.has_tag_name("rPr")))
            .map(|n| original_doc_xml[n.range()].to_string())
            .unwrap_or_default();
        para_spans.push((p_range, p_pr_xml, r_pr_xml));
    }

    let body_close_offset = body
        .children()
        .find(|n| n.has_tag_name("sectPr"))
        .map(|n| n.range().start)
        .unwrap_or_else(|| {
            original_doc_xml[..body.range().end]
                .rfind("</")
                .unwrap_or(body.range().end)
        });

    let decisions_by_hunk: HashMap<&str, &DocumentMergeDecision> =
        decisions.iter().map(|d| (d.hunk_id.as_str(), d)).collect();
    let default_choice = if prefer_target_as_template {
        DocumentMergeChoice::AcceptTarget
    } else {
        DocumentMergeChoice::KeepBase
    };

    // Collect non-overlapping byte edits `(start, end, replacement)` on `original_doc_xml`.
    let mut edits: Vec<(usize, usize, String)> = Vec::new();
    let mut last_seen_template_p_idx: Option<usize> = None;

    for hunk in &report.hunks {
        let template_p_idx = if prefer_target_as_template {
            hunk.target_xml_paragraph_index
        } else {
            hunk.base_xml_paragraph_index
        };
        if let Some(idx) = template_p_idx {
            last_seen_template_p_idx = Some(idx);
        }

        if hunk.change_kind == DocumentDiffChangeKind::Unchanged || hunk.is_protected_complex {
            continue;
        }

        let decision = decisions_by_hunk.get(hunk.id.as_str()).copied();
        let choice = decision.map_or(default_choice, |d| d.choice);

        let overrides_template = match choice {
            DocumentMergeChoice::CustomText => true,
            DocumentMergeChoice::KeepBase => prefer_target_as_template,
            DocumentMergeChoice::AcceptTarget => !prefer_target_as_template,
        };
        if !overrides_template {
            continue;
        }

        let replacement_text: Option<String> = match choice {
            DocumentMergeChoice::KeepBase => hunk.base_text.clone(),
            DocumentMergeChoice::AcceptTarget => hunk.target_text.clone(),
            DocumentMergeChoice::CustomText => decision.and_then(|d| d.custom_text.clone()),
        };

        if let Some(p_idx) = template_p_idx {
            if let Some((range, p_pr, r_pr)) = para_spans.get(p_idx) {
                let replacement_xml = match replacement_text {
                    Some(ref txt) => build_docx_paragraph_xml(p_pr, r_pr, txt),
                    None => String::new(),
                };
                edits.push((range.start, range.end, replacement_xml));
            }
        } else if let Some(ref insert_txt) = replacement_text {
            // Re-insert a paragraph that did not exist in the chosen template right after predecessor
            let (insert_pos, p_pr, r_pr) = if let Some(prev_idx) = last_seen_template_p_idx {
                if let Some((prev_range, prev_p_pr, prev_r_pr)) = para_spans.get(prev_idx) {
                    (prev_range.end, prev_p_pr.as_str(), prev_r_pr.as_str())
                } else {
                    (body_close_offset, "", "")
                }
            } else {
                (body_close_offset, "", "")
            };
            let inserted_xml = build_docx_paragraph_xml(p_pr, r_pr, insert_txt);
            edits.push((insert_pos, insert_pos, inserted_xml));
        }
    }

    // Apply edits from back to front so earlier byte offsets stay valid
    edits.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| b.1.cmp(&a.1)));
    let mut synthesized_xml = original_doc_xml;
    let mut prev_start = usize::MAX;
    for (start, end, replacement) in edits {
        if end > prev_start || end > synthesized_xml.len() || start > end {
            continue;
        }
        synthesized_xml.replace_range(start..end, &replacement);
        prev_start = start;
    }

    // Mandatory pre-commit XML validation
    XmlDoc::parse_with_options(
        &synthesized_xml,
        ParsingOptions {
            allow_dtd: false,
            nodes_limit: 500_000,
        },
    )
    .map_err(|e| CoreError::Media(format!("合并后的 DOCX XML 校验失败，已中止保存：{e}")))?;

    // Write staging `.docx` copying every non-`word/document.xml` entry byte-for-byte
    let out_file = File::create(output_path)?;
    let mut writer = ZipWriter::new(out_file);
    for idx in 0..archive.len() {
        let entry = archive
            .by_index(idx)
            .map_err(|e| CoreError::Media(format!("读取模板归档条目失败：{e}")))?;
        if entry.name() == "word/document.xml" {
            let options =
                SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
            writer
                .start_file("word/document.xml", options)
                .map_err(|e| CoreError::Media(format!("写入 word/document.xml 失败：{e}")))?;
            writer.write_all(synthesized_xml.as_bytes())?;
        } else {
            writer
                .raw_copy_file(entry)
                .map_err(|e| CoreError::Media(format!("复制模板资源条目失败：{e}")))?;
        }
    }
    writer
        .finish()
        .map_err(|e| CoreError::Media(format!("封装合并 DOCX 失败：{e}")))?;

    // Re-verify output `.docx` archive & OOXML structure before returning
    let _ = parse_docx(output_path, Uuid::nil(), "verify")?;
    Ok(())
}
