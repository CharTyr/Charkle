use std::collections::HashMap;
use std::fs::File;
use std::io::Read;
use std::path::Path;

use encoding_rs::{DecoderResult, Encoding, GB18030, UTF_8};
use roxmltree::{Document, Node, ParsingOptions};
use zip::ZipArchive;

use crate::models::core::{AssetRecord, MediaKind};

pub const DOCUMENT_PREVIEW_BYTES: usize = 512 * 1024;
const MAX_PACKAGE_BYTES: u64 = 256 * 1024 * 1024;
const MAX_XML_BYTES: u64 = 16 * 1024 * 1024;

#[derive(Clone, Copy)]
pub enum DocumentTextFormat {
    Plain,
    Word,
    Spreadsheet,
    Presentation,
    OpenDocument,
    WindowsFilter,
}

impl DocumentTextFormat {
    pub fn is_embedded_text_format(self) -> bool {
        matches!(
            self,
            Self::Plain | Self::Word | Self::Spreadsheet | Self::Presentation | Self::OpenDocument
        )
    }

    /// Cleans raw extracted document text into compact, paragraph-preserving excerpt lines
    /// suitable for gallery cards and cross-platform `richMetadata.textExcerpt`.
    pub fn normalize_excerpt_text(raw: &str, max_chars: usize) -> String {
        if max_chars == 0 {
            return String::new();
        }
        let mut out = String::new();
        let mut char_count = 0usize;
        for raw_line in raw.replace('\r', "\n").lines() {
            let trimmed = raw_line.trim();
            if trimmed.is_empty() {
                continue;
            }
            if !out.is_empty() {
                if char_count + 1 >= max_chars {
                    break;
                }
                out.push('\n');
                char_count += 1;
            }
            let mut prev_space = false;
            for ch in trimmed.chars() {
                if char_count >= max_chars {
                    break;
                }
                let normalized = if ch == '\t' { ' ' } else { ch };
                if normalized == ' ' {
                    if prev_space {
                        continue;
                    }
                    prev_space = true;
                } else {
                    prev_space = false;
                }
                out.push(normalized);
                char_count += 1;
            }
            if char_count >= max_chars {
                break;
            }
        }
        out.trim().to_string()
    }

    pub fn for_asset(asset: &AssetRecord) -> Option<Self> {
        if asset.media_kind != MediaKind::Document {
            return None;
        }
        if asset.is_plain_text_document() {
            return Some(Self::Plain);
        }
        let ext = Path::new(&asset.file_name)
            .extension()?
            .to_str()?
            .to_ascii_lowercase();
        match ext.as_str() {
            "docx" | "docm" => Some(Self::Word),
            "xlsx" | "xlsm" => Some(Self::Spreadsheet),
            "pptx" | "pptm" | "ppsx" => Some(Self::Presentation),
            "odt" | "ods" | "odp" => Some(Self::OpenDocument),
            "doc" | "xls" | "xlsb" | "ppt" | "pps" | "rtf" | "wps" | "et" | "dps" => {
                Some(Self::WindowsFilter)
            }
            _ => None,
        }
    }

    pub fn read(self, path: &Path, limit: usize) -> Option<String> {
        if matches!(self, Self::WindowsFilter) {
            return None;
        }
        let file = File::open(path).ok()?;
        if matches!(self, Self::Plain) {
            return read_plain_text(file, limit);
        }
        if file.metadata().ok()?.len() > MAX_PACKAGE_BYTES {
            return None;
        }
        let mut archive = ZipArchive::new(file).ok()?;
        let mut output = String::new();
        match self {
            Self::Word | Self::OpenDocument => {
                let odf = matches!(self, Self::OpenDocument);
                let part = if odf {
                    "content.xml"
                } else {
                    "word/document.xml"
                };
                let xml = read_part(&mut archive, part)?;
                let document = parse_xml(&xml)?;
                let body = document
                    .root_element()
                    .children()
                    .find(|node| node.has_tag_name("body"))?;
                append_paragraphs(body, &mut output, limit, odf);
            }
            Self::Spreadsheet | Self::Presentation => {
                append_ordered_parts(&mut archive, self, &mut output, limit)?;
            }
            _ => return None,
        }
        while output.ends_with('\n') {
            output.pop();
        }
        (!output.trim().is_empty()).then_some(output)
    }
}

fn read_plain_text(file: File, limit: usize) -> Option<String> {
    let mut bytes = Vec::new();
    file.take(limit as u64 + 1).read_to_end(&mut bytes).ok()?;
    let truncated = bytes.len() > limit;
    bytes.truncate(limit);
    let decode = |encoding: &'static Encoding, bytes: &[u8]| {
        let mut decoder = encoding.new_decoder_without_bom_handling();
        let mut text =
            String::with_capacity(decoder.max_utf8_buffer_length_without_replacement(bytes.len())?);
        let (result, _) =
            decoder.decode_to_string_without_replacement(bytes, &mut text, !truncated);
        (result == DecoderResult::InputEmpty).then_some(text)
    };
    let mut text = if let Some((encoding, bom_len)) = Encoding::for_bom(&bytes) {
        decode(encoding, &bytes[bom_len..])?
    } else {
        decode(UTF_8, &bytes).or_else(|| decode(GB18030, &bytes))?
    };
    if text
        .chars()
        .any(|ch| ch.is_control() && !matches!(ch, '\n' | '\r' | '\t' | '\u{000c}'))
    {
        return None;
    }
    text.truncate(text_prefix_len(&text, limit));
    Some(text)
}

fn read_part(archive: &mut ZipArchive<File>, path: &str) -> Option<String> {
    let entry = archive.by_name(path).ok()?;
    if entry.size() > MAX_XML_BYTES {
        return None;
    }
    let mut bytes = Vec::new();
    entry.take(MAX_XML_BYTES + 1).read_to_end(&mut bytes).ok()?;
    if bytes.len() as u64 > MAX_XML_BYTES {
        return None;
    }
    let (encoding, bom_len) = Encoding::for_bom(&bytes).unwrap_or((UTF_8, 0));
    encoding
        .decode_without_bom_handling_and_without_replacement(&bytes[bom_len..])
        .map(|xml| xml.into_owned())
}

fn parse_xml(xml: &str) -> Option<Document<'_>> {
    Document::parse_with_options(
        xml,
        ParsingOptions {
            allow_dtd: false,
            nodes_limit: 500_000,
        },
    )
    .ok()
}

fn text_prefix_len(text: &str, limit: usize) -> usize {
    let mut count = text.len().min(limit);
    while !text.is_char_boundary(count) {
        count -= 1;
    }
    count
}

fn push_text(output: &mut String, text: &str, limit: usize) -> bool {
    let count = text_prefix_len(text, limit.saturating_sub(output.len()));
    output.push_str(&text[..count]);
    count == text.len() && output.len() < limit
}

fn append_paragraphs(body: Node<'_, '_>, output: &mut String, limit: usize, odf: bool) {
    let mut paragraph_ends = Vec::new();
    for node in body.descendants().skip(1) {
        let range = node.range();
        while paragraph_ends.last().is_some_and(|end| *end <= range.start) {
            paragraph_ends.pop();
            if !push_text(output, "\n", limit) {
                return;
            }
        }
        let parent = node.parent_element().map(|parent| parent.tag_name().name());
        let text = match node.tag_name().name() {
            "p" | "h" if node.has_tag_name("p") || odf => {
                paragraph_ends.push(range.end);
                continue;
            }
            _ if paragraph_ends.is_empty() => continue,
            "tab" if odf || parent == Some("r") => "\t",
            "br" | "line-break" => "\n",
            "s" if odf => " ",
            _ if node.is_text() && (odf || parent == Some("t")) => node.text().unwrap_or_default(),
            _ => continue,
        };
        if !push_text(output, text, limit) {
            return;
        }
    }
}

fn append_ordered_parts(
    archive: &mut ZipArchive<File>,
    format: DocumentTextFormat,
    output: &mut String,
    limit: usize,
) -> Option<()> {
    let spreadsheet = matches!(format, DocumentTextFormat::Spreadsheet);
    let (directory, main, item, kind) = if spreadsheet {
        ("xl", "workbook", "sheet", "worksheet")
    } else {
        ("ppt", "presentation", "sldId", "slide")
    };
    let manifest = read_part(archive, &format!("{directory}/{main}.xml"))?;
    let manifest = parse_xml(&manifest)?;
    let relationships = read_part(archive, &format!("{directory}/_rels/{main}.xml.rels"))?;
    let relationships = parse_xml(&relationships)?;
    let targets: HashMap<_, _> = relationships
        .root_element()
        .children()
        .filter(|node| node.has_tag_name("Relationship"))
        .filter(|node| node.attribute("TargetMode") != Some("External"))
        .filter_map(|node| {
            let target_kind = node.attribute("Type")?.rsplit('/').next()?;
            (target_kind == kind).then_some((node.attribute("Id")?, node.attribute("Target")?))
        })
        .collect();
    let shared_strings = if spreadsheet && archive.index_for_name("xl/sharedStrings.xml").is_some()
    {
        let xml = read_part(archive, "xl/sharedStrings.xml")?;
        parse_xml(&xml)?
            .root_element()
            .children()
            .filter(|node| node.has_tag_name("si"))
            .map(string_item)
            .collect()
    } else {
        Vec::new()
    };
    let mut total_xml_bytes = 0;
    for (index, entry) in manifest
        .descendants()
        .filter(|node| node.has_tag_name(item))
        .take(128)
        .enumerate()
    {
        let Some(target) = entry
            .attributes()
            .find(|attr| {
                attr.name() == "id"
                    && attr
                        .namespace()
                        .is_some_and(|ns| ns.ends_with("/relationships"))
            })
            .and_then(|attr| targets.get(attr.value()))
        else {
            continue;
        };
        let path = target
            .strip_prefix('/')
            .map_or_else(|| format!("{directory}/{target}"), str::to_owned);
        let Some(xml) = read_part(archive, &path) else {
            continue;
        };
        total_xml_bytes += xml.len();
        if total_xml_bytes as u64 > MAX_XML_BYTES * 2 {
            break;
        }
        let Some(document) = parse_xml(&xml) else {
            continue;
        };
        let heading = match entry.attribute("name") {
            Some(name) if spreadsheet => name.to_owned(),
            _ if spreadsheet => format!("工作表 {}", index + 1),
            _ => format!("幻灯片 {}", index + 1),
        };
        let before = output.len();
        if !push_text(output, &format!("{heading}\n"), limit) {
            output.truncate(before);
            break;
        }
        let content_start = output.len();
        if spreadsheet {
            append_sheet(document.root_element(), &shared_strings, output, limit);
        } else {
            append_paragraphs(document.root_element(), output, limit, false);
        }
        if output[content_start..].trim().is_empty() {
            output.truncate(before);
        } else if !push_text(output, "\n", limit) {
            break;
        }
    }
    Some(())
}

fn string_item(item: Node<'_, '_>) -> String {
    item.children()
        .flat_map(|node| {
            if node.has_tag_name("r") {
                node.children().find(|child| child.has_tag_name("t"))
            } else {
                node.has_tag_name("t").then_some(node)
            }
        })
        .filter_map(|node| node.text())
        .collect()
}

fn append_sheet(sheet: Node<'_, '_>, shared: &[String], output: &mut String, limit: usize) {
    let Some(data) = sheet.children().find(|node| node.has_tag_name("sheetData")) else {
        return;
    };
    for row in data.children().filter(|node| node.has_tag_name("row")) {
        let mut column = 0usize;
        for cell in row.children().filter(|node| node.has_tag_name("c")) {
            let cell_column = cell
                .attribute("r")
                .map(|reference| {
                    reference
                        .bytes()
                        .take_while(u8::is_ascii_uppercase)
                        .take(3)
                        .fold(0usize, |index, letter| {
                            index * 26 + usize::from(letter - b'A' + 1)
                        })
                        .saturating_sub(1)
                })
                .unwrap_or(column)
                .max(column);
            let value = cell
                .children()
                .find(|node| node.has_tag_name("v"))
                .and_then(|node| node.text())
                .unwrap_or_default();
            let inline;
            let value = match cell.attribute("t") {
                Some("s") => value
                    .parse::<usize>()
                    .ok()
                    .and_then(|index| shared.get(index))
                    .map(String::as_str)
                    .unwrap_or_default(),
                Some("inlineStr") => {
                    inline = cell
                        .children()
                        .find(|node| node.has_tag_name("is"))
                        .map(string_item)
                        .unwrap_or_default();
                    &inline
                }
                Some("b") if value == "0" => "FALSE",
                Some("b") if value == "1" => "TRUE",
                _ => value,
            };
            let tabs = cell_column - column + usize::from(column > 0);
            if !push_text(output, &"\t".repeat(tabs), limit) || !push_text(output, value, limit) {
                return;
            }
            column = cell_column + 1;
        }
        if !push_text(output, "\n", limit) {
            return;
        }
    }
}
