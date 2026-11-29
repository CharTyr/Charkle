//! Deterministic Chinese/bilingual office filename stem normalizer and bit-exact 64-bit SimHash
//! matching `Sources/CharkleCore/Media/VersionStackAndDiffEngine.swift` 1:1.

use crate::models::core::MediaKind;
use crate::models::document::StructuredDocumentPayload;

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct NormalizedVersionStem {
    pub canonical_stem: String,
    pub clean_display_title: String,
    pub suggested_editor_name: Option<String>,
    pub explicit_version_hint: Option<i32>,
}

const NON_PERSON_STOP_WORDS: &[&str] = &[
    "最终", "终极", "最新", "正式", "内部", "公开", "打印", "盖章", "签字", "扫描", "汇总", "修订",
    "修改", "初稿", "定稿", "终稿", "副本", "红头", "全文", "正本", "附件",
];

const EDITOR_ACTION_SUFFIXES: &[&str] = &[
    "修改稿",
    "修改版",
    "修订版",
    "批注版",
    "审阅版",
    "核定版",
    "审核版",
    "签批版",
    "改稿",
    "修改",
    "修订",
    "批注",
    "核定",
    "审定",
    "审阅",
    "补充",
    "改",
    "审",
];

const STAGE_KEYWORDS: &[&str] = &[
    "征求意见稿",
    "修改稿",
    "修订稿",
    "审阅稿",
    "核定稿",
    "签批稿",
    "讨论稿",
    "汇报稿",
    "送审稿",
    "报批稿",
    "最终稿",
    "最终版",
    "扫描件",
    "签字版",
    "盖章版",
    "初稿",
    "草稿",
    "定稿",
    "终稿",
    "终版",
    "定版",
    "清样",
    "净版",
    "revised",
    "clean",
    "final",
    "draft",
];

fn is_han(c: char) -> bool {
    matches!(
        c as u32,
        0x3400..=0x4DBF
            | 0x4E00..=0x9FFF
            | 0xF900..=0xFAFF
            | 0x20000..=0x2A6DF
            | 0x2A700..=0x2B73F
            | 0x2B740..=0x2B81F
            | 0x2B820..=0x2CEAF
            | 0x2CEB0..=0x2EBEF
    )
}

fn is_separator(c: char) -> bool {
    c.is_whitespace() || matches!(c, '_' | '-' | '—' | '·' | '.')
}

fn is_trim_punct(c: char) -> bool {
    c.is_whitespace()
        || matches!(
            c,
            '_' | '-' | '—' | '·' | '.' | '(' | ')' | '（' | '）' | '[' | ']' | '【' | '】'
        )
}

fn is_open_bracket(c: char) -> bool {
    matches!(c, '(' | '（' | '[' | '【')
}

fn matching_open_bracket(close: char) -> Option<char> {
    match close {
        ')' => Some('('),
        '）' => Some('（'),
        ']' => Some('['),
        '】' => Some('【'),
        _ => None,
    }
}

fn strip_extension(raw: &str) -> &str {
    if let Some(dot) = raw.rfind('.') {
        let ext = &raw[dot + 1..];
        if !ext.is_empty()
            && ext.len() <= 12
            && ext.bytes().all(|b| b.is_ascii_alphanumeric())
            && dot > 0
        {
            return &raw[..dot];
        }
    }
    raw
}

fn clean_extracted_editor_name(raw: &str) -> String {
    let mut trimmed = raw.trim().to_string();
    for suffix in EDITOR_ACTION_SUFFIXES {
        if trimmed.ends_with(suffix) && trimmed.chars().count() > suffix.chars().count() {
            let new_len = trimmed.len() - suffix.len();
            trimmed.truncate(new_len);
            break;
        }
    }
    trimmed.trim().to_string()
}

fn is_non_person_stop_word(candidate: &str) -> bool {
    NON_PERSON_STOP_WORDS.contains(&candidate)
}

fn fold_fullwidth_ascii(c: char) -> char {
    let code = c as u32;
    if (0xFF01..=0xFF5E).contains(&code) {
        char::from_u32(code - 0xFEE0).unwrap_or(c)
    } else {
        c
    }
}

fn canonicalize_for_matching(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for ch in text.chars() {
        let folded = fold_fullwidth_ascii(ch);
        if is_han(folded) || folded.is_alphanumeric() {
            for lc in folded.to_lowercase() {
                out.push(lc);
            }
        }
    }
    out
}

/// Checks trailing `..._v3_张主任` or `..._第2版_李明` pattern before stripping.
fn extract_trailing_name_after_version(text: &str) -> Option<String> {
    let trimmed = text.trim_end();
    let chars: Vec<(usize, char)> = trimmed.char_indices().collect();
    let mut idx = chars.len();
    let mut han_count = 0usize;
    while idx > 0 && is_han(chars[idx - 1].1) {
        idx -= 1;
        han_count += 1;
    }
    if !(2..=4).contains(&han_count) || idx == 0 {
        return None;
    }
    let name_start = chars[idx].0;
    let candidate = clean_extracted_editor_name(&trimmed[name_start..]);
    if candidate.is_empty() || is_non_person_stop_word(&candidate) {
        return None;
    }
    // Must be preceded by separator(s) and a version token (`v\d+` or `第\d+[版稿]`)
    let mut sep_end = idx;
    while sep_end > 0 && is_separator(chars[sep_end - 1].1) {
        sep_end -= 1;
    }
    if sep_end == idx || sep_end == 0 {
        return None;
    }
    let before_sep = &trimmed[..chars[sep_end].0];
    if strip_explicit_version_suffix(before_sep).is_some() {
        return Some(candidate);
    }
    None
}

/// Strips trailing `(1)`, `（2）`, `[3]`, `【4】`.
fn strip_bracket_dup_suffix(text: &str) -> Option<&str> {
    let trimmed = text.trim_end();
    let close = trimmed.chars().last()?;
    let open = matching_open_bracket(close)?;
    let without_close = &trimmed[..trimmed.len() - close.len_utf8()];
    let open_pos = without_close.rfind(open)?;
    let inner = &without_close[open_pos + open.len_utf8()..];
    if (1..=3).contains(&inner.len()) && inner.bytes().all(|b| b.is_ascii_digit()) {
        let prefix = without_close[..open_pos].trim_end_matches(|c: char| is_separator(c));
        if !prefix.is_empty() {
            return Some(prefix);
        }
    }
    None
}

/// Strips trailing `副本`, `的副本 2`, `copy`, `copy 2`, `duplicate`.
fn strip_copy_suffix(text: &str) -> Option<&str> {
    let trimmed = text.trim_end();
    let lower = trimmed.to_ascii_lowercase();
    // Strip optional trailing digits after copy/副本
    let without_num = trimmed.trim_end_matches(|c: char| c.is_ascii_digit() || c.is_whitespace());
    if let Some(rest) = without_num.strip_suffix("的副本") {
        let prefix = rest.trim_end_matches(is_separator);
        if !prefix.is_empty() {
            return Some(prefix);
        }
    }
    if let Some(rest) = without_num.strip_suffix("副本") {
        let prefix = rest.trim_end_matches(is_separator);
        if !prefix.is_empty() {
            return Some(prefix);
        }
    }
    let lower_no_num = lower.trim_end_matches(|c: char| c.is_ascii_digit() || c.is_whitespace());
    for kw in ["copy", "duplicate"] {
        if let Some(rest) = lower_no_num.strip_suffix(kw) {
            if rest.is_empty()
                || rest
                    .chars()
                    .last()
                    .is_some_and(|c| is_separator(c) || !c.is_ascii_alphanumeric())
            {
                let prefix = trimmed[..rest.len()].trim_end_matches(is_separator);
                if !prefix.is_empty() {
                    return Some(prefix);
                }
            }
        }
    }
    None
}

/// Strips leading `copy of ` or `副本_`.
fn strip_copy_prefix(text: &str) -> Option<&str> {
    let trimmed = text.trim_start();
    if let Some(rest) = trimmed.strip_prefix("副本") {
        let clean = rest.trim_start_matches(is_separator);
        if !clean.is_empty() {
            return Some(clean);
        }
    }
    let lower = trimmed.to_ascii_lowercase();
    if lower.starts_with("copy ") {
        let after_copy = trimmed[5..].trim_start();
        let after_copy_lower = after_copy.to_ascii_lowercase();
        if after_copy_lower.starts_with("of ") {
            let clean = after_copy[3..].trim_start();
            if !clean.is_empty() {
                return Some(clean);
            }
        }
    }
    None
}

fn unwrap_trailing_bracket(trimmed: &str) -> Option<(&str, Option<char>)> {
    let close = trimmed.chars().last()?;
    if let Some(open) = matching_open_bracket(close) {
        Some((&trimmed[..trimmed.len() - close.len_utf8()], Some(open)))
    } else {
        Some((trimmed, None))
    }
}

/// Extracts editor suffix such as `-张主任改`, `（李科长核定）`, `_王敏修改版`.
fn strip_editor_suffix(text: &str) -> Option<(&str, String)> {
    let trimmed = text.trim_end();
    let (inner, closed_bracket) = unwrap_trailing_bracket(trimmed)?;

    for action in EDITOR_ACTION_SUFFIXES {
        if let Some(before_action) = inner.strip_suffix(action) {
            // Walk back 2..=8 Han or ASCII letters for the editor name
            let chars: Vec<(usize, char)> = before_action.char_indices().collect();
            let mut start = chars.len();
            let mut count = 0usize;
            while start > 0 && count < 8 {
                let c = chars[start - 1].1;
                if is_han(c) || c.is_ascii_alphabetic() {
                    start -= 1;
                    count += 1;
                } else {
                    break;
                }
            }
            if !(2..=8).contains(&count) {
                continue;
            }
            let name_start = chars[start].0;
            let raw_name = &before_action[name_start..];
            let candidate = clean_extracted_editor_name(raw_name);
            if candidate.is_empty() || is_non_person_stop_word(&candidate) {
                continue;
            }
            let mut cut_pos = name_start;
            if let Some(expected_open) = closed_bracket {
                if cut_pos > 0 {
                    let prev_char = before_action[..cut_pos].chars().last();
                    if prev_char == Some(expected_open) {
                        cut_pos -= expected_open.len_utf8();
                    } else {
                        continue;
                    }
                } else {
                    continue;
                }
                let prefix = before_action[..cut_pos].trim_end_matches(is_separator);
                if !prefix.is_empty() {
                    return Some((prefix, candidate));
                }
            } else {
                // Must have a preceding separator or open bracket
                let before_name = &before_action[..cut_pos];
                let trimmed_before =
                    before_name.trim_end_matches(|c: char| is_separator(c) || is_open_bracket(c));
                if trimmed_before.len() < before_name.len() && !trimmed_before.is_empty() {
                    return Some((trimmed_before, candidate));
                }
            }
        }
    }
    None
}

/// Strips explicit trailing version such as `_v2`, `v3.1`, `(ver 4)`, `第3稿`, `第2版`.
fn strip_explicit_version_suffix(text: &str) -> Option<(&str, i32)> {
    let trimmed = text.trim_end();
    let (core, expected_open) = unwrap_trailing_bracket(trimmed)?;

    // Form 1: 第\s*\d{1,3}\s*[版稿次]
    if let Some(last) = core.chars().last() {
        if matches!(last, '版' | '稿' | '次') {
            let before_unit = core[..core.len() - last.len_utf8()].trim_end();
            let digit_start = before_unit
                .rfind(|c: char| !c.is_ascii_digit())
                .map_or(0, |p| {
                    p + before_unit[p..].chars().next().map_or(1, char::len_utf8)
                });
            let digits = &before_unit[digit_start..];
            if (1..=3).contains(&digits.len()) && digits.bytes().all(|b| b.is_ascii_digit()) {
                let before_digits = before_unit[..digit_start].trim_end();
                if let Some(before_di) = before_digits.strip_suffix('第') {
                    let mut cut = before_di;
                    if let Some(open) = expected_open {
                        cut = cut.strip_suffix(open)?;
                    }
                    let prefix =
                        cut.trim_end_matches(|c: char| is_separator(c) || is_open_bracket(c));
                    if !prefix.is_empty() {
                        if let Ok(v) = digits.parse::<i32>() {
                            return Some((prefix, v));
                        }
                    }
                }
            }
        }
    }

    // Form 2: (v|ver|version)\s*(\d{1,3})(?:\.\d+)?
    let mut work = core.trim_end();
    // Optional minor `.digits`
    if let Some(dot_pos) = work.rfind('.') {
        let after_dot = &work[dot_pos + 1..];
        if !after_dot.is_empty() && after_dot.bytes().all(|b| b.is_ascii_digit()) {
            let before_dot = &work[..dot_pos];
            if before_dot
                .bytes()
                .last()
                .is_some_and(|b| b.is_ascii_digit())
            {
                work = before_dot;
            }
        }
    }
    let digit_start = work.rfind(|c: char| !c.is_ascii_digit()).map_or(0, |p| {
        p + work[p..].chars().next().map_or(1, char::len_utf8)
    });
    let digits = &work[digit_start..];
    if !(1..=3).contains(&digits.len()) || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let before_digits = work[..digit_start].trim_end();
    let lower_before = before_digits.to_ascii_lowercase();
    for tag in ["version", "ver", "v"] {
        if let Some(rest_lower) = lower_before.strip_suffix(tag) {
            let mut cut = &before_digits[..rest_lower.len()];
            // Must not be attached to another ASCII letter (e.g. "rev2" is handled in stage keywords, "csv2" is not a version)
            if cut.chars().last().is_some_and(|c| c.is_ascii_alphabetic()) {
                continue;
            }
            if let Some(open) = expected_open {
                let Some(stripped) = cut.strip_suffix(open) else {
                    continue;
                };
                cut = stripped;
            }
            let prefix = cut.trim_end_matches(|c: char| is_separator(c) || is_open_bracket(c));
            if !prefix.is_empty() {
                if let Ok(v) = digits.parse::<i32>() {
                    return Some((prefix, v));
                }
            }
        }
    }

    None
}

/// Strips trailing stage keywords like `初稿`, `终版`, `最终版`, `定稿`, `draft`, `final`, `rev2`.
fn strip_stage_keyword_suffix(text: &str) -> Option<&str> {
    let trimmed = text.trim_end();
    let (core, expected_open) = unwrap_trailing_bracket(trimmed)?;

    let lower = core.to_ascii_lowercase();
    // Handle `rev\d*`
    let rev_trimmed = lower.trim_end_matches(|c: char| c.is_ascii_digit());
    if let Some(rest_lower) = rev_trimmed.strip_suffix("rev") {
        let mut cut = &core[..rest_lower.len()];
        if !cut.chars().last().is_some_and(|c| c.is_ascii_alphabetic()) {
            if let Some(open) = expected_open {
                if let Some(s) = cut.strip_suffix(open) {
                    cut = s;
                } else {
                    cut = "";
                }
            }
            let prefix = cut.trim_end_matches(|c: char| is_separator(c) || is_open_bracket(c));
            if !prefix.is_empty() {
                return Some(prefix);
            }
        }
    }

    for &kw in STAGE_KEYWORDS {
        let matched = if kw.is_ascii() {
            lower.ends_with(kw)
        } else {
            core.ends_with(kw)
        };
        if !matched {
            continue;
        }
        let mut cut = &core[..core.len() - kw.len()];
        if kw.is_ascii() && cut.chars().last().is_some_and(|c| c.is_ascii_alphabetic()) {
            continue;
        }
        if let Some(open) = expected_open {
            let Some(stripped) = cut.strip_suffix(open) else {
                continue;
            };
            cut = stripped;
        }
        let prefix = cut.trim_end_matches(|c: char| is_separator(c) || is_open_bracket(c));
        if !prefix.is_empty() {
            return Some(prefix);
        }
    }

    None
}

fn is_valid_month(m: u32) -> bool {
    (1..=12).contains(&m)
}

fn is_valid_day(d: u32) -> bool {
    (1..=31).contains(&d)
}

/// Strips trailing dates like `20260512`, `2026-05-12`, `2026年5月12日`, `05-12`, `5月12日`.
fn strip_trailing_date_suffix(text: &str) -> Option<&str> {
    let trimmed = text.trim_end();
    let (core, expected_open) = unwrap_trailing_bracket(trimmed)?;

    let work = core.strip_suffix('日').unwrap_or(core);
    // Try compact 8-digit YYYYMMDD (`20xxxxxx`)
    if work.len() >= 8 && work.is_char_boundary(work.len() - 8) {
        let tail = &work[work.len() - 8..];
        if tail.is_ascii() && tail.starts_with("20") && tail.bytes().all(|b| b.is_ascii_digit()) {
            let m: u32 = tail[4..6].parse().unwrap_or(0);
            let d: u32 = tail[6..8].parse().unwrap_or(0);
            if is_valid_month(m) && is_valid_day(d) {
                let mut cut = &work[..work.len() - 8];
                if !cut.bytes().last().is_some_and(|b| b.is_ascii_digit()) {
                    if let Some(open) = expected_open {
                        cut = cut.strip_suffix(open)?;
                    }
                    let prefix =
                        cut.trim_end_matches(|c: char| is_separator(c) || is_open_bracket(c));
                    if !prefix.is_empty() {
                        return Some(prefix);
                    }
                }
            }
        }
    }

    // Try separated YYYY[-./年]MM[-./月]DD or MM[-./月]DD
    let day_start = work.rfind(|c: char| !c.is_ascii_digit()).map_or(0, |p| {
        p + work[p..].chars().next().map_or(1, char::len_utf8)
    });
    let day_str = &work[day_start..];
    if !(1..=2).contains(&day_str.len()) || !day_str.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let day: u32 = day_str.parse().ok()?;
    if !is_valid_day(day) || day_start == 0 {
        return None;
    }
    let before_day = &work[..day_start];
    let sep_md = before_day.chars().last()?;
    if !matches!(sep_md, '-' | '.' | '/' | '月') {
        return None;
    }
    let before_sep_md = &before_day[..before_day.len() - sep_md.len_utf8()];
    let month_start = before_sep_md
        .rfind(|c: char| !c.is_ascii_digit())
        .map_or(0, |p| {
            p + before_sep_md[p..].chars().next().map_or(1, char::len_utf8)
        });
    let month_str = &before_sep_md[month_start..];
    if !(1..=2).contains(&month_str.len()) || !month_str.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let month: u32 = month_str.parse().ok()?;
    if !is_valid_month(month) {
        return None;
    }

    // Check optional year before month
    let mut cut = &before_sep_md[..month_start];
    if let Some(sep_ym) = cut.chars().last() {
        if matches!(sep_ym, '-' | '.' | '/' | '年') {
            let before_sep_ym = &cut[..cut.len() - sep_ym.len_utf8()];
            if before_sep_ym.len() >= 4 && before_sep_ym.is_char_boundary(before_sep_ym.len() - 4) {
                let y_tail = &before_sep_ym[before_sep_ym.len() - 4..];
                if y_tail.is_ascii()
                    && y_tail.starts_with("20")
                    && y_tail.bytes().all(|b| b.is_ascii_digit())
                {
                    let before_y = &before_sep_ym[..before_sep_ym.len() - 4];
                    if !before_y.bytes().last().is_some_and(|b| b.is_ascii_digit()) {
                        cut = before_y;
                    }
                }
            }
        }
    }

    if let Some(open) = expected_open {
        cut = cut.strip_suffix(open)?;
    }
    let prefix = cut.trim_end_matches(|c: char| is_separator(c) || is_open_bracket(c));
    if !prefix.is_empty() {
        return Some(prefix);
    }
    None
}

/// Strips leading dates like `20260512_`, `2026-05-12 `, `0512_`.
fn strip_leading_date_prefix(text: &str) -> Option<&str> {
    let trimmed = text.trim_start();
    // 8-digit YYYYMMDD + sep
    if trimmed.len() > 8 && trimmed.is_char_boundary(8) {
        let head8 = &trimmed[..8];
        if head8.starts_with("20") && head8.bytes().all(|b| b.is_ascii_digit()) {
            let m: u32 = head8[4..6].parse().unwrap_or(0);
            let d: u32 = head8[6..8].parse().unwrap_or(0);
            if is_valid_month(m) && is_valid_day(d) {
                let rest = &trimmed[8..];
                if rest.chars().next().is_some_and(is_separator) {
                    let clean = rest.trim_start_matches(is_separator);
                    if !clean.is_empty() {
                        return Some(clean);
                    }
                }
            }
        }
    }
    // 10-char YYYY[-./]MM[-./]DD + sep
    if trimmed.len() > 10 && trimmed.is_char_boundary(10) {
        let head10 = &trimmed[..10];
        let b = head10.as_bytes();
        if head10.starts_with("20")
            && b[2].is_ascii_digit()
            && b[3].is_ascii_digit()
            && matches!(b[4], b'-' | b'.' | b'/')
            && b[5].is_ascii_digit()
            && b[6].is_ascii_digit()
            && matches!(b[7], b'-' | b'.' | b'/')
            && b[8].is_ascii_digit()
            && b[9].is_ascii_digit()
        {
            let m: u32 = head10[5..7].parse().unwrap_or(0);
            let d: u32 = head10[8..10].parse().unwrap_or(0);
            if is_valid_month(m) && is_valid_day(d) {
                let rest = &trimmed[10..];
                if rest.chars().next().is_some_and(is_separator) {
                    let clean = rest.trim_start_matches(is_separator);
                    if !clean.is_empty() {
                        return Some(clean);
                    }
                }
            }
        }
    }
    // 4-digit MMDD + sep
    if trimmed.len() > 4 && trimmed.is_char_boundary(4) {
        let head4 = &trimmed[..4];
        if head4.bytes().all(|b| b.is_ascii_digit()) {
            let m: u32 = head4[0..2].parse().unwrap_or(0);
            let d: u32 = head4[2..4].parse().unwrap_or(0);
            if is_valid_month(m) && is_valid_day(d) {
                let rest = &trimmed[4..];
                if rest.chars().next().is_some_and(is_separator) {
                    let clean = rest.trim_start_matches(is_separator);
                    if !clean.is_empty() {
                        return Some(clean);
                    }
                }
            }
        }
    }
    None
}

pub struct VersionStemNormalizer;

impl VersionStemNormalizer {
    pub fn normalize(raw: &str) -> NormalizedVersionStem {
        let stripped_ext = strip_extension(raw).trim();
        let mut working = stripped_ext.to_string();
        let mut detected_editor: Option<String> = extract_trailing_name_after_version(&working);
        let mut explicit_version: Option<i32> = None;

        for _ in 0..10 {
            let before = working.clone();

            if let Some(next) = strip_bracket_dup_suffix(&working) {
                working = next.trim().to_string();
            }
            if let Some(next) = strip_copy_suffix(&working) {
                working = next.trim().to_string();
            }
            if let Some(next) = strip_copy_prefix(&working) {
                working = next.trim().to_string();
            }
            if let Some((next, editor)) = strip_editor_suffix(&working) {
                if detected_editor.is_none() {
                    detected_editor = Some(editor);
                }
                working = next.trim().to_string();
            }
            if let Some((next, ver)) = strip_explicit_version_suffix(&working) {
                if explicit_version.is_none() {
                    explicit_version = Some(ver);
                }
                working = next.trim().to_string();
            }
            if let Some(next) = strip_stage_keyword_suffix(&working) {
                working = next.trim().to_string();
            }
            if let Some(next) = strip_trailing_date_suffix(&working) {
                working = next.trim().to_string();
            }
            if let Some(next) = strip_leading_date_prefix(&working) {
                let cleaned = next.trim();
                if !cleaned.is_empty() {
                    working = cleaned.to_string();
                }
            }

            working = working.trim_matches(is_trim_punct).to_string();
            if working == before || working.is_empty() {
                break;
            }
        }

        let display_title = if working.is_empty() {
            stripped_ext.to_string()
        } else {
            working
        };
        let canonical = canonicalize_for_matching(&display_title);

        NormalizedVersionStem {
            canonical_stem: canonical,
            clean_display_title: display_title,
            suggested_editor_name: detected_editor,
            explicit_version_hint: explicit_version,
        }
    }
}

// =============================================================================
// 64-Bit Paragraph & 2-Gram SimHash (Bit-Identical to Swift DocumentSimHash)
// =============================================================================

pub struct DocumentSimHash;

impl DocumentSimHash {
    pub fn fnv1a64_avalanche(text: &str) -> u64 {
        let mut hash: u64 = 0xCBF2_9CE4_8422_2325;
        for &byte in text.as_bytes() {
            hash ^= u64::from(byte);
            hash = hash.wrapping_mul(0x0000_0100_0000_01B3);
        }
        hash ^= hash >> 33;
        hash = hash.wrapping_mul(0xFF51_AFD7_ED55_8CCD);
        hash ^= hash >> 33;
        hash = hash.wrapping_mul(0xC4CE_B9FE_1A85_EC53);
        hash ^= hash >> 33;
        hash
    }

    pub fn compute64_for_payload(payload: &StructuredDocumentPayload) -> i64 {
        if !payload.blocks.is_empty() {
            let paras: Vec<&str> = payload.blocks.iter().map(|b| b.text.as_str()).collect();
            return Self::compute64_from_paragraphs(&paras);
        }
        Self::compute64_text(&payload.plain_text)
    }

    pub fn compute64_text(text: &str) -> i64 {
        let paras: Vec<&str> = text
            .split('\n')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .collect();
        Self::compute64_from_paragraphs(&paras)
    }

    pub fn compute64_from_paragraphs(paragraphs: &[&str]) -> i64 {
        let mut weights = [0i32; 64];
        let mut feature_count = 0usize;

        for &para in paragraphs {
            let clean = canonicalize_for_matching(para);
            if clean.is_empty() {
                continue;
            }
            Self::accumulate_hash(Self::fnv1a64_avalanche(&clean), 3, &mut weights);
            feature_count += 1;

            let chars: Vec<char> = clean.chars().collect();
            if chars.len() >= 2 {
                let step = if chars.len() > 400 { 2 } else { 1 };
                let mut i = 0;
                while i + 1 < chars.len() {
                    let mut shingle = String::with_capacity(8);
                    shingle.push(chars[i]);
                    shingle.push(chars[i + 1]);
                    Self::accumulate_hash(Self::fnv1a64_avalanche(&shingle), 1, &mut weights);
                    feature_count += 1;
                    i += step;
                }
            } else {
                Self::accumulate_hash(Self::fnv1a64_avalanche(&clean), 1, &mut weights);
                feature_count += 1;
            }
        }

        if feature_count == 0 {
            return 0;
        }
        let mut fingerprint: u64 = 0;
        for (bit, &w) in weights.iter().enumerate() {
            if w > 0 {
                fingerprint |= 1u64 << bit;
            }
        }
        fingerprint as i64
    }

    fn accumulate_hash(hash: u64, weight: i32, weights: &mut [i32; 64]) {
        for (bit, slot) in weights.iter_mut().enumerate() {
            if (hash >> bit) & 1 == 1 {
                *slot += weight;
            } else {
                *slot -= weight;
            }
        }
    }

    /// Angular SimHash similarity matching Swift `DocumentSimHash.similarity`:
    /// divides Hamming distance by `32.0` (random orthogonal baseline = `0.0`).
    pub fn similarity(lhs: i64, rhs: i64) -> f64 {
        if lhs == 0 || rhs == 0 {
            return 0.0;
        }
        let hamming = ((lhs as u64) ^ (rhs as u64)).count_ones();
        (1.0 - f64::from(hamming) / 32.0).max(0.0)
    }
}

/// Checks whether two assets' `MediaKind`s are compatible for version stacking
/// (exact kind match, or any pair within `{Image, AnimatedImage, DesignFile}`).
pub fn are_media_kinds_stack_compatible(a: MediaKind, b: MediaKind) -> bool {
    if a == b {
        return true;
    }
    let is_visual = |k: MediaKind| {
        matches!(
            k,
            MediaKind::Image | MediaKind::AnimatedImage | MediaKind::DesignFile
        )
    };
    is_visual(a) && is_visual(b)
}
