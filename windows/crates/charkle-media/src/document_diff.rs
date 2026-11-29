//! Multi-modal document diff engine: 2-stage block alignment + Move detection,
//! CJK inline atom diff, Date-first High-Risk Number/Date Radar, Excel Primary-Key
//! row/formula alignment, comment diff, and 12-bucket minimap projection.

use std::collections::{BTreeSet, HashMap, HashSet};

use crate::models::core::{normalize_minimap_buckets, DocumentDiffSummary, MINIMAP_BUCKET_COUNT};
use crate::models::document::{
    DocumentBlock, DocumentBlockKind, DocumentComment, DocumentCommentDiff,
    DocumentComparisonReport, DocumentDiffChangeKind, DocumentDiffHunk, DocumentDiffRiskFlag,
    DocumentFormatFamily, DocumentHighRiskValuePair, DocumentInlineDiffToken,
    DocumentInlineDiffTokenKind, DocumentTableCellDiff, SpreadsheetRow, SpreadsheetRowDiff,
    SpreadsheetSheet, SpreadsheetSheetDiff, StructuredDocumentPayload,
};

fn is_han(c: char) -> bool {
    matches!(
        c as u32,
        0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xF900..=0xFAFF | 0x20000..=0x2A6DF
    )
}

fn collapse_whitespace(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut prev_ws = false;
    for ch in s.trim().chars() {
        if ch.is_whitespace() {
            if !prev_ws {
                out.push(' ');
                prev_ws = true;
            }
        } else {
            out.push(ch);
            prev_ws = false;
        }
    }
    out
}

fn normalize_block_key(block: &DocumentBlock) -> String {
    format!(
        "{}:{}",
        block.kind.raw_value(),
        collapse_whitespace(&block.text)
    )
}

/// Tokenizes text into CJK characters, numeric/currency/date chunks, ASCII words, whitespace, and punctuation.
pub fn tokenize_inline_atoms(text: &str) -> Vec<String> {
    let chars: Vec<char> = text.chars().collect();
    let n = chars.len();
    let mut out = Vec::new();
    let mut i = 0;

    while i < n {
        let ch = chars[i];
        if ch.is_whitespace() {
            let start = i;
            while i < n && chars[i].is_whitespace() {
                i += 1;
            }
            out.push(chars[start..i].iter().collect());
        } else if matches!(ch, '¥' | '￥' | '$') && i + 1 < n && chars[i + 1].is_ascii_digit() {
            let start = i;
            i += 1;
            while i < n
                && (chars[i].is_ascii_digit()
                    || matches!(
                        chars[i],
                        ',' | '.'
                            | '/'
                            | ':'
                            | '%'
                            | '‰'
                            | '-'
                            | '年'
                            | '月'
                            | '日'
                            | '万'
                            | '亿'
                            | '元'
                    ))
            {
                i += 1;
            }
            out.push(chars[start..i].iter().collect());
        } else if ch.is_ascii_digit() {
            let start = i;
            while i < n
                && (chars[i].is_ascii_digit()
                    || matches!(
                        chars[i],
                        ',' | '.'
                            | '/'
                            | ':'
                            | '%'
                            | '‰'
                            | '-'
                            | '年'
                            | '月'
                            | '日'
                            | '万'
                            | '亿'
                            | '元'
                    ))
            {
                i += 1;
            }
            out.push(chars[start..i].iter().collect());
        } else if is_han(ch) {
            out.push(ch.to_string());
            i += 1;
        } else if ch.is_ascii_alphabetic() {
            let start = i;
            while i < n && chars[i].is_ascii_alphabetic() {
                i += 1;
            }
            out.push(chars[start..i].iter().collect());
        } else {
            out.push(ch.to_string());
            i += 1;
        }
    }
    out
}

fn block_atom_set(text: &str) -> HashSet<String> {
    tokenize_inline_atoms(text)
        .into_iter()
        .filter(|t| !t.trim().is_empty())
        .collect()
}

fn jaccard_similarity(a: &HashSet<String>, b: &HashSet<String>) -> f64 {
    if a.is_empty() && b.is_empty() {
        return 1.0;
    }
    if a.is_empty() || b.is_empty() {
        return 0.0;
    }
    let inter = a.intersection(b).count() as f64;
    let union = (a.len() + b.len()) as f64 - inter;
    if union <= 0.0 {
        0.0
    } else {
        inter / union
    }
}

/// Computes LCS matching index pairs `(base_idx, target_idx)` with O(N) prefix/suffix trimming
/// and a bounded DP cap (`250_000` cells) falling back to unique-token greedy anchoring.
fn compute_lcs_anchors<T: Eq + std::hash::Hash>(a: &[T], b: &[T]) -> Vec<(usize, usize)> {
    let mut start = 0usize;
    let mut end_a = a.len();
    let mut end_b = b.len();

    while start < end_a && start < end_b && a[start] == b[start] {
        start += 1;
    }
    while end_a > start && end_b > start && a[end_a - 1] == b[end_b - 1] {
        end_a -= 1;
        end_b -= 1;
    }

    let mut anchors = Vec::with_capacity(start + (a.len() - end_a));
    for i in 0..start {
        anchors.push((i, i));
    }

    let mid_a = &a[start..end_a];
    let mid_b = &b[start..end_b];
    let m = mid_a.len();
    let n = mid_b.len();

    if m > 0 && n > 0 {
        if m.saturating_mul(n) <= 250_000 {
            let cols = n + 1;
            let mut dp = vec![0u32; (m + 1) * cols];
            for i in (0..m).rev() {
                for j in (0..n).rev() {
                    dp[i * cols + j] = if mid_a[i] == mid_b[j] {
                        dp[(i + 1) * cols + (j + 1)] + 1
                    } else {
                        dp[(i + 1) * cols + j].max(dp[i * cols + (j + 1)])
                    };
                }
            }
            let (mut i, mut j) = (0usize, 0usize);
            while i < m && j < n {
                if mid_a[i] == mid_b[j] {
                    anchors.push((start + i, start + j));
                    i += 1;
                    j += 1;
                } else if dp[(i + 1) * cols + j] >= dp[i * cols + (j + 1)] {
                    i += 1;
                } else {
                    j += 1;
                }
            }
        } else {
            // Greedy unique-item anchor fallback for very large documents
            let mut b_pos: HashMap<&T, Vec<usize>> = HashMap::new();
            for (j, item) in mid_b.iter().enumerate() {
                b_pos.entry(item).or_default().push(j);
            }
            let mut last_j = 0usize;
            for (i, item) in mid_a.iter().enumerate() {
                if let Some(positions) = b_pos.get(item) {
                    if let Some(&j) = positions.iter().find(|&&pos| pos >= last_j) {
                        anchors.push((start + i, start + j));
                        last_j = j + 1;
                    }
                }
            }
        }
    }

    let suffix_len = a.len() - end_a;
    for k in 0..suffix_len {
        anchors.push((end_a + k, end_b + k));
    }
    anchors
}

// =============================================================================
// Date-First High-Risk Entity Extraction (Zero External Regex Dependency)
// =============================================================================

fn char_is_digit(c: char) -> bool {
    c.is_ascii_digit()
}

/// Extracts date/time spans `(start_char, end_char, text)` from a text string.
fn extract_date_spans(chars: &[char]) -> Vec<(usize, usize, String)> {
    let n = chars.len();
    let mut spans: Vec<(usize, usize, String)> = Vec::new();
    let mut i = 0;

    while i < n {
        // 1. Q1..Q4
        if (chars[i] == 'Q' || chars[i] == 'q')
            && i + 1 < n
            && matches!(chars[i + 1], '1'..='4')
            && (i == 0 || !chars[i - 1].is_ascii_alphanumeric())
            && (i + 2 == n || !chars[i + 2].is_ascii_alphanumeric())
        {
            spans.push((i, i + 2, chars[i..i + 2].iter().collect()));
            i += 2;
            continue;
        }

        // 2. 第[一二三四1-4]季度
        if chars[i] == '第'
            && i + 3 < n
            && matches!(chars[i + 1], '一' | '二' | '三' | '四' | '1'..='4')
            && chars[i + 2] == '季'
            && chars[i + 3] == '度'
        {
            spans.push((i, i + 4, chars[i..i + 4].iter().collect()));
            i += 4;
            continue;
        }

        // 3. Optional Chinese time-of-day prefix (`上午|下午|中午|晚|凌晨`) + `H点/时(M分|半|整)?`
        let tod_len = if i + 2 <= n
            && matches!(
                (chars[i], chars[i + 1]),
                ('上', '午') | ('下', '午') | ('中', '午') | ('凌', '晨')
            ) {
            2
        } else if chars[i] == '晚' {
            1
        } else {
            0
        };
        if tod_len > 0 || char_is_digit(chars[i]) {
            let mut p = i + tod_len;
            while p < n && chars[p].is_whitespace() {
                p += 1;
            }
            let d_start = p;
            while p < n && char_is_digit(chars[p]) && p - d_start < 2 {
                p += 1;
            }
            if p > d_start && p < n && matches!(chars[p], '点' | '时') {
                let mut end = p + 1;
                let mut q = end;
                while q < n && chars[q].is_whitespace() {
                    q += 1;
                }
                if q < n && matches!(chars[q], '半' | '整') {
                    end = q + 1;
                } else {
                    let m_start = q;
                    while q < n && char_is_digit(chars[q]) && q - m_start < 2 {
                        q += 1;
                    }
                    if q > m_start && q < n && chars[q] == '分' {
                        end = q + 1;
                    }
                }
                spans.push((i, end, chars[i..end].iter().collect()));
                i = end;
                continue;
            }
        }

        // 4. Digit-led date / time / deadline expressions
        if char_is_digit(chars[i]) && (i == 0 || !char_is_digit(chars[i - 1])) {
            let d1_start = i;
            let mut p = i;
            while p < n && char_is_digit(chars[p]) {
                p += 1;
            }
            let d1_len = p - d1_start;
            let d1_val: u32 = chars[d1_start..p]
                .iter()
                .collect::<String>()
                .parse()
                .unwrap_or(0);

            // 4a. Year range `(19|20)xx [-—–~至] (19|20)xx年?`
            if d1_len == 4 && (1900..=2099).contains(&d1_val) {
                let mut q = p;
                while q < n && chars[q].is_whitespace() {
                    q += 1;
                }
                if q < n && matches!(chars[q], '-' | '—' | '–' | '~' | '至') {
                    q += 1;
                    while q < n && chars[q].is_whitespace() {
                        q += 1;
                    }
                    let y2_start = q;
                    while q < n && char_is_digit(chars[q]) {
                        q += 1;
                    }
                    if q - y2_start == 4 {
                        let y2_val: u32 = chars[y2_start..q]
                            .iter()
                            .collect::<String>()
                            .parse()
                            .unwrap_or(0);
                        if (1900..=2099).contains(&y2_val) {
                            let mut end = q;
                            if end < n && chars[end] == '年' {
                                end += 1;
                            }
                            spans.push((d1_start, end, chars[d1_start..end].iter().collect()));
                            i = end;
                            continue;
                        }
                    }
                }

                // 4b. Full date `20xx [年-/.] M [月-/.] D 日?(前|内|底|止)?` or `20xx年M月(...)` or `20xx年`
                let mut q = p;
                while q < n && chars[q].is_whitespace() {
                    q += 1;
                }
                if q < n && matches!(chars[q], '年' | '-' | '/' | '.') {
                    let sep1 = chars[q];
                    let mut after_sep1 = q + 1;
                    while after_sep1 < n && chars[after_sep1].is_whitespace() {
                        after_sep1 += 1;
                    }
                    let m_start = after_sep1;
                    while after_sep1 < n && char_is_digit(chars[after_sep1]) {
                        after_sep1 += 1;
                    }
                    let m_len = after_sep1 - m_start;
                    let m_val: u32 = chars[m_start..after_sep1]
                        .iter()
                        .collect::<String>()
                        .parse()
                        .unwrap_or(0);

                    if (1..=2).contains(&m_len) && (1..=12).contains(&m_val) {
                        let mut r = after_sep1;
                        while r < n && chars[r].is_whitespace() {
                            r += 1;
                        }
                        if r < n && matches!(chars[r], '月' | '-' | '/' | '.') {
                            let sep2 = chars[r];
                            let mut after_sep2 = r + 1;
                            while after_sep2 < n && chars[after_sep2].is_whitespace() {
                                after_sep2 += 1;
                            }
                            let day_start = after_sep2;
                            while after_sep2 < n && char_is_digit(chars[after_sep2]) {
                                after_sep2 += 1;
                            }
                            let day_len = after_sep2 - day_start;
                            let day_val: u32 = chars[day_start..after_sep2]
                                .iter()
                                .collect::<String>()
                                .parse()
                                .unwrap_or(0);
                            if (1..=2).contains(&day_len) && (1..=31).contains(&day_val) {
                                let mut end = after_sep2;
                                if end < n && chars[end] == '日' {
                                    end += 1;
                                }
                                if end < n && matches!(chars[end], '前' | '内' | '底' | '止') {
                                    end += 1;
                                }
                                spans.push((d1_start, end, chars[d1_start..end].iter().collect()));
                                i = end;
                                continue;
                            } else if sep2 == '月' {
                                let mut end = r + 1;
                                if end < n && matches!(chars[end], '底' | '前' | '初') {
                                    end += 1;
                                } else if end + 1 < n
                                    && matches!(
                                        (chars[end], chars[end + 1]),
                                        ('中', '旬') | ('下', '旬') | ('上', '旬')
                                    )
                                {
                                    end += 2;
                                }
                                spans.push((d1_start, end, chars[d1_start..end].iter().collect()));
                                i = end;
                                continue;
                            }
                        }
                    }
                    if sep1 == '年' {
                        let end = q + 1;
                        spans.push((d1_start, end, chars[d1_start..end].iter().collect()));
                        i = end;
                        continue;
                    }
                }
            }

            // 4c. Clock time `HH:MM(:SS)?`
            if (1..=2).contains(&d1_len) && d1_val <= 23 {
                let mut q = p;
                while q < n && chars[q].is_whitespace() {
                    q += 1;
                }
                if q < n && matches!(chars[q], ':' | '：') {
                    q += 1;
                    while q < n && chars[q].is_whitespace() {
                        q += 1;
                    }
                    let min_start = q;
                    while q < n && char_is_digit(chars[q]) {
                        q += 1;
                    }
                    if q - min_start == 2 {
                        let min_val: u32 = chars[min_start..q]
                            .iter()
                            .collect::<String>()
                            .parse()
                            .unwrap_or(99);
                        if min_val <= 59 {
                            let mut end = q;
                            let mut s = q;
                            if s < n && matches!(chars[s], ':' | '：') {
                                s += 1;
                                let sec_start = s;
                                while s < n && char_is_digit(chars[s]) {
                                    s += 1;
                                }
                                if s - sec_start == 2 {
                                    let sec_val: u32 = chars[sec_start..s]
                                        .iter()
                                        .collect::<String>()
                                        .parse()
                                        .unwrap_or(99);
                                    if sec_val <= 59 {
                                        end = s;
                                    }
                                }
                            }
                            spans.push((d1_start, end, chars[d1_start..end].iter().collect()));
                            i = end;
                            continue;
                        }
                    }
                }
            }

            // 4d. Month-Day `M月D日(前|内|底|止)?`
            if (1..=2).contains(&d1_len) && (1..=12).contains(&d1_val) {
                let mut q = p;
                while q < n && chars[q].is_whitespace() {
                    q += 1;
                }
                if q < n && chars[q] == '月' {
                    q += 1;
                    while q < n && chars[q].is_whitespace() {
                        q += 1;
                    }
                    let day_start = q;
                    while q < n && char_is_digit(chars[q]) {
                        q += 1;
                    }
                    let day_val: u32 = chars[day_start..q]
                        .iter()
                        .collect::<String>()
                        .parse()
                        .unwrap_or(0);
                    if (1..=2).contains(&(q - day_start))
                        && (1..=31).contains(&day_val)
                        && q < n
                        && chars[q] == '日'
                    {
                        let mut end = q + 1;
                        if end < n && matches!(chars[end], '前' | '内' | '底' | '止') {
                            end += 1;
                        }
                        spans.push((d1_start, end, chars[d1_start..end].iter().collect()));
                        i = end;
                        continue;
                    }
                }
            }

            // 4e. Dotted month-day `11.28` when followed by date context (`日|会议|活动|通报|专项|的`)
            if (1..=2).contains(&d1_len)
                && (1..=12).contains(&d1_val)
                && p < n
                && chars[p] == '.'
                && (d1_start == 0 || !matches!(chars[d1_start - 1], '0'..='9' | '.'))
            {
                let day_start = p + 1;
                let mut q = day_start;
                while q < n && char_is_digit(chars[q]) {
                    q += 1;
                }
                let day_val: u32 = chars[day_start..q]
                    .iter()
                    .collect::<String>()
                    .parse()
                    .unwrap_or(0);
                if (1..=2).contains(&(q - day_start)) && (1..=31).contains(&day_val) {
                    let tail_str: String = chars[q..(q + 2).min(n)].iter().collect();
                    let date_ctx = tail_str.starts_with('日')
                        || tail_str.starts_with('的')
                        || tail_str.starts_with("会议")
                        || tail_str.starts_with("活动")
                        || tail_str.starts_with("通报")
                        || tail_str.starts_with("专项")
                        || tail_str.starts_with("事故");
                    if date_ctx {
                        let end = if tail_str.starts_with('日') {
                            q + 1
                        } else {
                            q
                        };
                        spans.push((d1_start, end, chars[d1_start..end].iter().collect()));
                        i = end;
                        continue;
                    }
                }
            }

            // 4f. Relative deadline `\d{1,3}(个?工作日|自然日|天|小时|个月|周)(内|前|以上|以内)?`
            if (1..=3).contains(&d1_len) {
                let mut q = p;
                while q < n && chars[q].is_whitespace() {
                    q += 1;
                }
                let rem: String = chars[q..(q + 8).min(n)].iter().collect();
                let unit_chars = ["个工作日", "工作日", "自然日", "个月", "小时", "天", "周"]
                    .iter()
                    .find(|u| rem.starts_with(**u))
                    .map(|u| u.chars().count());
                if let Some(uc) = unit_chars {
                    let mut end = q + uc;
                    let after: String = chars[end..(end + 2).min(n)].iter().collect();
                    if after.starts_with("以上") || after.starts_with("以内") {
                        end += 2;
                    } else if after.starts_with('内') || after.starts_with('前') {
                        end += 1;
                    }
                    spans.push((d1_start, end, chars[d1_start..end].iter().collect()));
                    i = end;
                    continue;
                }
            }
        }

        i += 1;
    }

    spans
}

/// Extracts number / currency / percentage tokens from unmasked positions.
fn extract_number_tokens(chars: &[char], masked: &[bool]) -> Vec<String> {
    let n = chars.len();
    let mut out = Vec::new();
    let mut i = 0;

    let currency_prefixes = ["人民币", "RMB", "CNY", "USD", "HKD", "EUR", "¥", "￥", "$"];
    let unit_suffixes = [
        "万亿元",
        "平方米",
        "亿元",
        "万元",
        "千元",
        "百元",
        "美元",
        "公斤",
        "公顷",
        "公里",
        "km",
        "㎡",
        "%",
        "‰",
        "元",
        "万",
        "亿",
        "人",
        "名",
        "户",
        "家",
        "处",
        "项",
        "台",
        "套",
        "件",
        "个",
        "批",
        "次",
        "吨",
        "亩",
        "米",
        "倍",
        "分",
    ];

    while i < n {
        if masked[i] {
            i += 1;
            continue;
        }

        // Check currency prefix
        let slice_prefix: String = chars[i..(i + 4).min(n)].iter().collect();
        let curr_len = currency_prefixes
            .iter()
            .find(|p| {
                if p.is_ascii() {
                    slice_prefix
                        .to_ascii_uppercase()
                        .starts_with(&p.to_ascii_uppercase())
                } else {
                    slice_prefix.starts_with(**p)
                }
            })
            .map(|p| p.chars().count());

        let token_start = i;
        let mut p = i;
        let has_currency = if let Some(cl) = curr_len {
            p += cl;
            while p < n && chars[p].is_whitespace() {
                p += 1;
            }
            true
        } else {
            false
        };

        if p < n && matches!(chars[p], '+' | '-') && p + 1 < n && char_is_digit(chars[p + 1]) {
            p += 1;
        }
        if p >= n || !char_is_digit(chars[p]) || masked[p] {
            i += 1;
            continue;
        }
        // Prevent picking middle of a number or identifier
        if !has_currency
            && token_start > 0
            && (chars[token_start - 1].is_ascii_alphanumeric() || chars[token_start - 1] == '.')
        {
            i += 1;
            continue;
        }

        let num_start = p;
        let mut has_comma = false;
        let mut has_dot = false;
        while p < n && !masked[p] {
            if char_is_digit(chars[p]) {
                p += 1;
            } else if chars[p] == ',' && p + 1 < n && char_is_digit(chars[p + 1]) {
                has_comma = true;
                p += 1;
            } else if chars[p] == '.' && !has_dot && p + 1 < n && char_is_digit(chars[p + 1]) {
                has_dot = true;
                p += 1;
            } else {
                break;
            }
        }
        let num_len = p - num_start;

        // Optional whitespace + unit suffix
        let mut q = p;
        while q < n && chars[q].is_whitespace() {
            q += 1;
        }
        let tail_slice: String = chars[q..(q + 4).min(n)].iter().collect();
        let unit_len = unit_suffixes
            .iter()
            .find(|u| {
                if u.is_ascii() {
                    tail_slice
                        .to_ascii_lowercase()
                        .starts_with(&u.to_ascii_lowercase())
                } else {
                    tail_slice.starts_with(**u)
                }
            })
            .map(|u| u.chars().count());

        let (end, qualifies) = if let Some(ul) = unit_len {
            (q + ul, true)
        } else if has_currency
            || has_comma
            || has_dot
            || (num_len >= 2 && (p == n || (!chars[p].is_ascii_alphanumeric() && chars[p] != '.')))
        {
            (p, true)
        } else {
            (p, false)
        };

        if qualifies {
            out.push(chars[token_start..end].iter().collect());
            i = end;
        } else {
            i = p.max(i + 1);
        }
    }

    out
}

fn diff_ordered_multiset(
    base: &[String],
    target: &[String],
) -> Vec<(Option<String>, Option<String>)> {
    if base == target {
        return Vec::new();
    }
    let anchors = compute_lcs_anchors(base, target);
    let mut pairs = Vec::new();
    let mut bi = 0usize;
    let mut ti = 0usize;

    let mut emit_gap = |b_slice: &[String], t_slice: &[String]| {
        let common = b_slice.len().min(t_slice.len());
        for k in 0..common {
            pairs.push((Some(b_slice[k].clone()), Some(t_slice[k].clone())));
        }
        for b_extra in &b_slice[common..] {
            pairs.push((Some(b_extra.clone()), None));
        }
        for t_extra in &t_slice[common..] {
            pairs.push((None, Some(t_extra.clone())));
        }
    };

    for (ab, at) in anchors {
        emit_gap(&base[bi..ab], &target[ti..at]);
        bi = ab + 1;
        ti = at + 1;
    }
    emit_gap(&base[bi..], &target[ti..]);
    pairs
}

fn scan_high_risk_entities(
    base_text: &str,
    target_text: &str,
    inline_tokens: &[DocumentInlineDiffToken],
    id_prefix: &str,
) -> (
    Vec<DocumentHighRiskValuePair>,
    BTreeSet<DocumentDiffRiskFlag>,
) {
    let base_chars: Vec<char> = base_text.chars().collect();
    let target_chars: Vec<char> = target_text.chars().collect();

    let base_date_spans = extract_date_spans(&base_chars);
    let target_date_spans = extract_date_spans(&target_chars);

    let mut base_mask = vec![false; base_chars.len()];
    for &(s, e, _) in &base_date_spans {
        for slot in &mut base_mask[s..e] {
            *slot = true;
        }
    }
    let mut target_mask = vec![false; target_chars.len()];
    for &(s, e, _) in &target_date_spans {
        for slot in &mut target_mask[s..e] {
            *slot = true;
        }
    }

    let base_dates: Vec<String> = base_date_spans.into_iter().map(|(_, _, t)| t).collect();
    let target_dates: Vec<String> = target_date_spans.into_iter().map(|(_, _, t)| t).collect();
    let base_nums = extract_number_tokens(&base_chars, &base_mask);
    let target_nums = extract_number_tokens(&target_chars, &target_mask);

    let mut pairs = Vec::new();
    let mut flags = BTreeSet::new();

    for (idx, (old_v, new_v)) in diff_ordered_multiset(&base_dates, &target_dates)
        .into_iter()
        .enumerate()
    {
        flags.insert(DocumentDiffRiskFlag::DateOrDeadline);
        pairs.push(DocumentHighRiskValuePair {
            id: format!("{id_prefix}-date-{idx}"),
            flag: DocumentDiffRiskFlag::DateOrDeadline,
            old_value: old_v,
            new_value: new_v,
        });
    }

    for (idx, (old_v, new_v)) in diff_ordered_multiset(&base_nums, &target_nums)
        .into_iter()
        .enumerate()
    {
        flags.insert(DocumentDiffRiskFlag::NumberOrCurrency);
        pairs.push(DocumentHighRiskValuePair {
            id: format!("{id_prefix}-num-{idx}"),
            flag: DocumentDiffRiskFlag::NumberOrCurrency,
            old_value: old_v,
            new_value: new_v,
        });
    }

    // Bare-digit changed-span fallback when neither date nor rich number regex matched
    if pairs.is_empty() {
        let mut del_digits = Vec::new();
        let mut ins_digits = Vec::new();
        for tok in inline_tokens {
            if tok.kind == DocumentInlineDiffTokenKind::Equal {
                continue;
            }
            if tok.text.chars().any(char_is_digit) {
                let clean = tok.text.trim().to_string();
                if tok.kind == DocumentInlineDiffTokenKind::Deleted {
                    del_digits.push(clean);
                } else {
                    ins_digits.push(clean);
                }
            }
        }
        for (idx, (old_v, new_v)) in diff_ordered_multiset(&del_digits, &ins_digits)
            .into_iter()
            .enumerate()
        {
            flags.insert(DocumentDiffRiskFlag::NumberOrCurrency);
            pairs.push(DocumentHighRiskValuePair {
                id: format!("{id_prefix}-bare-{idx}"),
                flag: DocumentDiffRiskFlag::NumberOrCurrency,
                old_value: old_v,
                new_value: new_v,
            });
        }
    }

    (pairs, flags)
}

fn build_inline_diff_tokens(
    base_text: &str,
    target_text: &str,
    id_prefix: &str,
) -> Vec<DocumentInlineDiffToken> {
    let base_atoms = tokenize_inline_atoms(base_text);
    let target_atoms = tokenize_inline_atoms(target_text);
    let anchors = compute_lcs_anchors(&base_atoms, &target_atoms);

    let mut raw: Vec<(DocumentInlineDiffTokenKind, String)> = Vec::new();
    let mut bi = 0usize;
    let mut ti = 0usize;

    for (ab, at) in anchors {
        if bi < ab {
            raw.push((
                DocumentInlineDiffTokenKind::Deleted,
                base_atoms[bi..ab].concat(),
            ));
        }
        if ti < at {
            raw.push((
                DocumentInlineDiffTokenKind::Inserted,
                target_atoms[ti..at].concat(),
            ));
        }
        raw.push((DocumentInlineDiffTokenKind::Equal, base_atoms[ab].clone()));
        bi = ab + 1;
        ti = at + 1;
    }
    if bi < base_atoms.len() {
        raw.push((
            DocumentInlineDiffTokenKind::Deleted,
            base_atoms[bi..].concat(),
        ));
    }
    if ti < target_atoms.len() {
        raw.push((
            DocumentInlineDiffTokenKind::Inserted,
            target_atoms[ti..].concat(),
        ));
    }

    // Coalesce adjacent tokens of the same kind
    let mut merged: Vec<DocumentInlineDiffToken> = Vec::new();
    for (kind, text) in raw {
        if text.is_empty() {
            continue;
        }
        let chars: Vec<char> = text.chars().collect();
        let date_spans = if kind != DocumentInlineDiffTokenKind::Equal {
            extract_date_spans(&chars)
        } else {
            Vec::new()
        };
        let is_date = !date_spans.is_empty();
        let is_num = kind != DocumentInlineDiffTokenKind::Equal
            && !is_date
            && text.chars().any(char_is_digit);

        if let Some(last) = merged.last_mut() {
            if last.kind == kind
                && last.is_high_risk_date == is_date
                && last.is_high_risk_number == is_num
            {
                last.text.push_str(&text);
                continue;
            }
        }
        let idx = merged.len();
        merged.push(DocumentInlineDiffToken {
            id: format!("{id_prefix}-tok-{idx}"),
            kind,
            text,
            is_high_risk_number: is_num,
            is_high_risk_date: is_date,
        });
    }
    merged
}

fn diff_table_rows(
    base_rows: &[Vec<String>],
    target_rows: &[Vec<String>],
    id_prefix: &str,
) -> Vec<DocumentTableCellDiff> {
    let max_rows = base_rows.len().max(target_rows.len());
    let headers = target_rows
        .first()
        .or_else(|| base_rows.first())
        .cloned()
        .unwrap_or_default();
    let mut diffs = Vec::new();

    for r in 0..max_rows {
        let br = base_rows.get(r);
        let tr = target_rows.get(r);
        let max_cols = br.map_or(0, Vec::len).max(tr.map_or(0, Vec::len));
        for c in 0..max_cols {
            let bv = br
                .and_then(|row| row.get(c))
                .map(String::as_str)
                .unwrap_or("");
            let tv = tr
                .and_then(|row| row.get(c))
                .map(String::as_str)
                .unwrap_or("");
            if bv == tv {
                continue;
            }
            let kind = if bv.is_empty() {
                DocumentDiffChangeKind::Added
            } else if tv.is_empty() {
                DocumentDiffChangeKind::Removed
            } else {
                DocumentDiffChangeKind::Modified
            };
            let (_, mut risk_set) = scan_high_risk_entities(bv, tv, &[], id_prefix);
            risk_set.insert(DocumentDiffRiskFlag::TableMutation);
            diffs.push(DocumentTableCellDiff {
                id: format!("{id_prefix}-cell-{r}-{c}"),
                row_index: r,
                col_index: c,
                row_key: tr
                    .and_then(|row| row.first())
                    .or_else(|| br.and_then(|row| row.first()))
                    .cloned(),
                column_header: headers.get(c).cloned(),
                change_kind: kind,
                old_value: (!bv.is_empty()).then(|| bv.to_string()),
                new_value: (!tv.is_empty()).then(|| tv.to_string()),
                old_formula: None,
                new_formula: None,
                risk_flags: risk_set.into_iter().collect(),
            });
        }
    }
    diffs
}

// =============================================================================
// Excel Primary-Key Sheet Diff
// =============================================================================

fn candidate_pk_columns(sheet: &SpreadsheetSheet) -> Vec<usize> {
    let mut out = Vec::new();
    if let Some(s) = sheet.suggested_primary_key_col {
        out.push(s);
    }
    for col in 0..sheet.column_count.min(12) {
        if !out.contains(&col) {
            out.push(col);
        }
    }
    out
}

fn build_pk_keys(rows: &[SpreadsheetRow], pk_col: usize) -> Vec<String> {
    let mut counts: HashMap<String, usize> = HashMap::new();
    rows.iter()
        .map(|row| {
            let raw = row.values.get(pk_col).map(|s| s.trim()).unwrap_or("");
            let norm = if raw.is_empty() {
                format!("行{}", row.row_number)
            } else {
                raw.to_string()
            };
            let entry = counts.entry(norm.clone()).or_insert(0);
            *entry += 1;
            if *entry == 1 {
                norm
            } else {
                format!("{norm}##{}", *entry)
            }
        })
        .collect()
}

fn diff_spreadsheets(
    base_sheets: &[SpreadsheetSheet],
    target_sheets: &[SpreadsheetSheet],
    filter_sheet_name: Option<&str>,
    custom_pk_col: Option<usize>,
) -> Vec<SpreadsheetSheetDiff> {
    let base_by_name: HashMap<&str, &SpreadsheetSheet> =
        base_sheets.iter().map(|s| (s.name.as_str(), s)).collect();
    let target_by_name: HashMap<&str, &SpreadsheetSheet> =
        target_sheets.iter().map(|s| (s.name.as_str(), s)).collect();

    let mut ordered_names: Vec<String> = Vec::new();
    for s in target_sheets {
        if !ordered_names.contains(&s.name) {
            ordered_names.push(s.name.clone());
        }
    }
    for s in base_sheets {
        if !ordered_names.contains(&s.name) {
            ordered_names.push(s.name.clone());
        }
    }

    let mut out = Vec::new();
    for sheet_name in ordered_names {
        if let Some(filter) = filter_sheet_name {
            if !filter.is_empty() && filter != sheet_name {
                continue;
            }
        }
        let base_opt = base_by_name.get(sheet_name.as_str()).copied();
        let target_opt = target_by_name.get(sheet_name.as_str()).copied();

        match (base_opt, target_opt) {
            (Some(bs), Some(ts)) => {
                let candidates = candidate_pk_columns(ts);
                let pk_col = custom_pk_col
                    .filter(|&c| c < ts.column_count.max(bs.column_count))
                    .or(ts.suggested_primary_key_col)
                    .or(bs.suggested_primary_key_col)
                    .unwrap_or(0);
                let headers = if !ts.headers.is_empty() {
                    ts.headers.clone()
                } else {
                    bs.headers.clone()
                };
                let pk_header = headers.get(pk_col).cloned();

                let base_keys = build_pk_keys(&bs.rows, pk_col);
                let target_keys = build_pk_keys(&ts.rows, pk_col);
                let base_map: HashMap<&str, &SpreadsheetRow> = base_keys
                    .iter()
                    .zip(bs.rows.iter())
                    .map(|(k, r)| (k.as_str(), r))
                    .collect();
                let target_set: HashSet<&str> = target_keys.iter().map(String::as_str).collect();

                let mut row_diffs = Vec::new();
                let mut added_rows = 0i32;
                let mut removed_rows = 0i32;
                let mut modified_rows = 0i32;
                let mut high_risk_cells = 0i32;

                // Map removed base rows right after their last surviving predecessor key
                let mut removed_after_key: HashMap<Option<String>, Vec<(String, &SpreadsheetRow)>> =
                    HashMap::new();
                let mut last_present_key: Option<String> = None;
                for (bk, br) in base_keys.iter().zip(bs.rows.iter()) {
                    if target_set.contains(bk.as_str()) {
                        last_present_key = Some(bk.clone());
                    } else {
                        removed_after_key
                            .entry(last_present_key.clone())
                            .or_default()
                            .push((bk.clone(), br));
                    }
                }

                // Emit leading removed rows (before first surviving target row)
                if let Some(leading_removed) = removed_after_key.remove(&None) {
                    for (rk, br) in leading_removed {
                        removed_rows += 1;
                        row_diffs.push(SpreadsheetRowDiff {
                            id: format!("row-rem-{}", br.row_number),
                            change_kind: DocumentDiffChangeKind::Removed,
                            primary_key_value: rk,
                            base_row_number: Some(br.row_number),
                            target_row_number: None,
                            base_values: br.values.clone(),
                            target_values: Vec::new(),
                            cell_diffs: Vec::new(),
                            risk_flags: vec![DocumentDiffRiskFlag::TableMutation],
                        });
                    }
                }

                for (tk, tr) in target_keys.iter().zip(ts.rows.iter()) {
                    if let Some(&br) = base_map.get(tk.as_str()) {
                        let max_cols = br.values.len().max(tr.values.len()).max(headers.len());
                        let mut cell_diffs = Vec::new();
                        let mut row_flags = BTreeSet::new();
                        for c in 0..max_cols {
                            let bv = br.values.get(c).map(String::as_str).unwrap_or("");
                            let tv = tr.values.get(c).map(String::as_str).unwrap_or("");
                            let bf = br.formulas_by_col.get(&c).map(String::as_str);
                            let tf = tr.formulas_by_col.get(&c).map(String::as_str);
                            if bv == tv && bf == tf {
                                continue;
                            }
                            let (_, mut cflags) = scan_high_risk_entities(bv, tv, &[], "sheet");
                            cflags.insert(DocumentDiffRiskFlag::TableMutation);
                            if cflags.contains(&DocumentDiffRiskFlag::NumberOrCurrency)
                                || cflags.contains(&DocumentDiffRiskFlag::DateOrDeadline)
                            {
                                high_risk_cells += 1;
                            }
                            for &f in &cflags {
                                row_flags.insert(f);
                            }
                            cell_diffs.push(DocumentTableCellDiff {
                                id: format!("sheet-{}-r{}-c{c}", sheet_name, tr.row_number),
                                row_index: tr.row_number,
                                col_index: c,
                                row_key: Some(tk.clone()),
                                column_header: headers.get(c).cloned(),
                                change_kind: DocumentDiffChangeKind::Modified,
                                old_value: Some(bv.to_string()),
                                new_value: Some(tv.to_string()),
                                old_formula: bf.map(String::from),
                                new_formula: tf.map(String::from),
                                risk_flags: cflags.into_iter().collect(),
                            });
                        }
                        if !cell_diffs.is_empty() {
                            modified_rows += 1;
                            row_diffs.push(SpreadsheetRowDiff {
                                id: format!("row-mod-{}", tr.row_number),
                                change_kind: DocumentDiffChangeKind::Modified,
                                primary_key_value: tk.clone(),
                                base_row_number: Some(br.row_number),
                                target_row_number: Some(tr.row_number),
                                base_values: br.values.clone(),
                                target_values: tr.values.clone(),
                                cell_diffs,
                                risk_flags: row_flags.into_iter().collect(),
                            });
                        }
                    } else {
                        added_rows += 1;
                        row_diffs.push(SpreadsheetRowDiff {
                            id: format!("row-add-{}", tr.row_number),
                            change_kind: DocumentDiffChangeKind::Added,
                            primary_key_value: tk.clone(),
                            base_row_number: None,
                            target_row_number: Some(tr.row_number),
                            base_values: Vec::new(),
                            target_values: tr.values.clone(),
                            cell_diffs: Vec::new(),
                            risk_flags: vec![DocumentDiffRiskFlag::TableMutation],
                        });
                    }

                    if let Some(after_removed) = removed_after_key.remove(&Some(tk.clone())) {
                        for (rk, br) in after_removed {
                            removed_rows += 1;
                            row_diffs.push(SpreadsheetRowDiff {
                                id: format!("row-rem-{}", br.row_number),
                                change_kind: DocumentDiffChangeKind::Removed,
                                primary_key_value: rk,
                                base_row_number: Some(br.row_number),
                                target_row_number: None,
                                base_values: br.values.clone(),
                                target_values: Vec::new(),
                                cell_diffs: Vec::new(),
                                risk_flags: vec![DocumentDiffRiskFlag::TableMutation],
                            });
                        }
                    }
                }

                let change_kind = if added_rows == 0 && removed_rows == 0 && modified_rows == 0 {
                    DocumentDiffChangeKind::Unchanged
                } else {
                    DocumentDiffChangeKind::Modified
                };

                out.push(SpreadsheetSheetDiff {
                    sheet_name,
                    change_kind,
                    headers,
                    primary_key_col: Some(pk_col),
                    primary_key_header: pk_header,
                    candidate_primary_key_cols: candidates,
                    added_row_count: added_rows,
                    removed_row_count: removed_rows,
                    modified_row_count: modified_rows,
                    high_risk_cell_count: high_risk_cells,
                    row_diffs,
                });
            }
            (None, Some(ts)) => {
                let row_diffs: Vec<SpreadsheetRowDiff> = ts
                    .rows
                    .iter()
                    .map(|tr| SpreadsheetRowDiff {
                        id: format!("row-add-{}", tr.row_number),
                        change_kind: DocumentDiffChangeKind::Added,
                        primary_key_value: tr
                            .values
                            .first()
                            .cloned()
                            .unwrap_or_else(|| format!("行{}", tr.row_number)),
                        base_row_number: None,
                        target_row_number: Some(tr.row_number),
                        base_values: Vec::new(),
                        target_values: tr.values.clone(),
                        cell_diffs: Vec::new(),
                        risk_flags: vec![DocumentDiffRiskFlag::TableMutation],
                    })
                    .collect();
                out.push(SpreadsheetSheetDiff {
                    sheet_name,
                    change_kind: DocumentDiffChangeKind::Added,
                    headers: ts.headers.clone(),
                    primary_key_col: ts.suggested_primary_key_col,
                    primary_key_header: ts
                        .suggested_primary_key_col
                        .and_then(|c| ts.headers.get(c).cloned()),
                    candidate_primary_key_cols: candidate_pk_columns(ts),
                    added_row_count: row_diffs.len() as i32,
                    removed_row_count: 0,
                    modified_row_count: 0,
                    high_risk_cell_count: 0,
                    row_diffs,
                });
            }
            (Some(bs), None) => {
                let row_diffs: Vec<SpreadsheetRowDiff> = bs
                    .rows
                    .iter()
                    .map(|br| SpreadsheetRowDiff {
                        id: format!("row-rem-{}", br.row_number),
                        change_kind: DocumentDiffChangeKind::Removed,
                        primary_key_value: br
                            .values
                            .first()
                            .cloned()
                            .unwrap_or_else(|| format!("行{}", br.row_number)),
                        base_row_number: Some(br.row_number),
                        target_row_number: None,
                        base_values: br.values.clone(),
                        target_values: Vec::new(),
                        cell_diffs: Vec::new(),
                        risk_flags: vec![DocumentDiffRiskFlag::TableMutation],
                    })
                    .collect();
                out.push(SpreadsheetSheetDiff {
                    sheet_name,
                    change_kind: DocumentDiffChangeKind::Removed,
                    headers: bs.headers.clone(),
                    primary_key_col: bs.suggested_primary_key_col,
                    primary_key_header: bs
                        .suggested_primary_key_col
                        .and_then(|c| bs.headers.get(c).cloned()),
                    candidate_primary_key_cols: candidate_pk_columns(bs),
                    added_row_count: 0,
                    removed_row_count: row_diffs.len() as i32,
                    modified_row_count: 0,
                    high_risk_cell_count: 0,
                    row_diffs,
                });
            }
            (None, None) => {}
        }
    }
    out
}

fn diff_comments(
    base_comments: &[DocumentComment],
    target_comments: &[DocumentComment],
) -> Vec<DocumentCommentDiff> {
    let base_keys: HashSet<String> = base_comments
        .iter()
        .map(|c| format!("{}|{}", c.author.trim(), c.text.trim()))
        .collect();
    let target_keys: HashSet<String> = target_comments
        .iter()
        .map(|c| format!("{}|{}", c.author.trim(), c.text.trim()))
        .collect();

    let mut out = Vec::new();
    for c in target_comments {
        let key = format!("{}|{}", c.author.trim(), c.text.trim());
        if !base_keys.contains(&key) {
            out.push(DocumentCommentDiff {
                id: format!("added-{}", c.id),
                change_kind: DocumentDiffChangeKind::Added,
                comment: c.clone(),
            });
        }
    }
    for c in base_comments {
        let key = format!("{}|{}", c.author.trim(), c.text.trim());
        if !target_keys.contains(&key) {
            out.push(DocumentCommentDiff {
                id: format!("removed-{}", c.id),
                change_kind: DocumentDiffChangeKind::Removed,
                comment: c.clone(),
            });
        }
    }
    out
}

// =============================================================================
// Top-Level Comparison Engine
// =============================================================================

#[derive(Clone)]
enum RawStep {
    Unchanged(usize, usize),
    Modified(usize, usize),
    Removed(usize),
    Added(usize),
    Moved(usize, usize),
}

pub fn compare_documents(
    base: &StructuredDocumentPayload,
    target: &StructuredDocumentPayload,
    sheet_name: Option<&str>,
    primary_key_col: Option<usize>,
    used_ocr: bool,
) -> DocumentComparisonReport {
    let base_blocks = &base.blocks;
    let target_blocks = &target.blocks;

    let base_keys: Vec<String> = base_blocks.iter().map(normalize_block_key).collect();
    let target_keys: Vec<String> = target_blocks.iter().map(normalize_block_key).collect();
    let base_sets: Vec<HashSet<String>> = base_blocks
        .iter()
        .map(|b| block_atom_set(&b.text))
        .collect();
    let target_sets: Vec<HashSet<String>> = target_blocks
        .iter()
        .map(|b| block_atom_set(&b.text))
        .collect();

    // Stage 1a: Pair identical keys sequentially with positive cluster IDs
    let mut base_cluster: Vec<i64> = vec![0; base_blocks.len()];
    let mut target_cluster: Vec<i64> = vec![0; target_blocks.len()];
    let mut next_cluster: i64 = 1;

    let mut target_by_key: HashMap<&str, Vec<usize>> = HashMap::new();
    for (ti, k) in target_keys.iter().enumerate() {
        target_by_key.entry(k.as_str()).or_default().push(ti);
    }
    let mut target_key_cursor: HashMap<&str, usize> = HashMap::new();
    for (bi, k) in base_keys.iter().enumerate() {
        if let Some(list) = target_by_key.get(k.as_str()) {
            let cur = target_key_cursor.entry(k.as_str()).or_insert(0);
            if *cur < list.len() {
                let ti = list[*cur];
                *cur += 1;
                base_cluster[bi] = next_cluster;
                target_cluster[ti] = next_cluster;
                next_cluster += 1;
            }
        }
    }

    // Stage 1b: Pair remaining same-kind blocks with Jaccard >= 0.52 (greedy descending)
    let mut sim_candidates: Vec<(f64, usize, usize, usize)> = Vec::new();
    for bi in 0..base_blocks.len() {
        if base_cluster[bi] != 0 {
            continue;
        }
        for ti in 0..target_blocks.len() {
            if target_cluster[ti] != 0 {
                continue;
            }
            if base_blocks[bi].kind != target_blocks[ti].kind {
                continue;
            }
            let sim = jaccard_similarity(&base_sets[bi], &target_sets[ti]);
            if sim >= 0.52 {
                sim_candidates.push((sim, bi.abs_diff(ti), bi, ti));
            }
        }
    }
    sim_candidates.sort_by(|a, b| {
        b.0.total_cmp(&a.0)
            .then_with(|| a.1.cmp(&b.1))
            .then_with(|| a.2.cmp(&b.2))
    });
    for (_, _, bi, ti) in sim_candidates {
        if base_cluster[bi] == 0 && target_cluster[ti] == 0 {
            base_cluster[bi] = next_cluster;
            target_cluster[ti] = next_cluster;
            next_cluster += 1;
        }
    }

    // Assign unique negative sentinel IDs to unmatched blocks so LCS never collides them
    let mut neg_id: i64 = -1;
    for slot in &mut base_cluster {
        if *slot == 0 {
            *slot = neg_id;
            neg_id -= 1;
        }
    }
    for slot in &mut target_cluster {
        if *slot == 0 {
            *slot = neg_id;
            neg_id -= 1;
        }
    }

    // Stage 2: LCS on cluster IDs + gap pairing
    let anchors = compute_lcs_anchors(&base_cluster, &target_cluster);
    let mut steps: Vec<RawStep> = Vec::new();
    let mut bi = 0usize;
    let mut ti = 0usize;

    let emit_gap =
        |steps: &mut Vec<RawStep>, b_start: usize, b_end: usize, t_start: usize, t_end: usize| {
            let b_len = b_end - b_start;
            let t_len = t_end - t_start;
            if b_len == 0 {
                for t in t_start..t_end {
                    steps.push(RawStep::Added(t));
                }
                return;
            }
            if t_len == 0 {
                for b in b_start..b_end {
                    steps.push(RawStep::Removed(b));
                }
                return;
            }
            let pair_count = b_len.min(t_len);
            for k in 0..pair_count {
                let b_idx = b_start + k;
                let t_idx = t_start + k;
                let sim = jaccard_similarity(&base_sets[b_idx], &target_sets[t_idx]);
                let same_kind_equal_gap =
                    b_len == t_len && base_blocks[b_idx].kind == target_blocks[t_idx].kind;
                if sim >= 0.25 || same_kind_equal_gap {
                    steps.push(RawStep::Modified(b_idx, t_idx));
                } else {
                    steps.push(RawStep::Removed(b_idx));
                    steps.push(RawStep::Added(t_idx));
                }
            }
            for b in (b_start + pair_count)..b_end {
                steps.push(RawStep::Removed(b));
            }
            for t in (t_start + pair_count)..t_end {
                steps.push(RawStep::Added(t));
            }
        };

    for (ab, at) in anchors {
        emit_gap(&mut steps, bi, ab, ti, at);
        if base_keys[ab] == target_keys[at] {
            steps.push(RawStep::Unchanged(ab, at));
        } else {
            steps.push(RawStep::Modified(ab, at));
        }
        bi = ab + 1;
        ti = at + 1;
    }
    emit_gap(&mut steps, bi, base_blocks.len(), ti, target_blocks.len());

    // Cross-gap Move detection (`t_key.chars().count() >= 6` && (exact key || sim >= 0.88))
    let mut removed_positions: Vec<(usize, usize)> = Vec::new();
    let mut added_positions: Vec<(usize, usize)> = Vec::new();
    for (step_idx, step) in steps.iter().enumerate() {
        match *step {
            RawStep::Removed(b_idx) => removed_positions.push((step_idx, b_idx)),
            RawStep::Added(t_idx) => added_positions.push((step_idx, t_idx)),
            _ => {}
        }
    }
    let mut suppressed_step_indices: HashSet<usize> = HashSet::new();
    let mut used_removed: HashSet<usize> = HashSet::new();
    for (add_step_idx, t_idx) in added_positions {
        if target_keys[t_idx].chars().count() < 6 {
            continue;
        }
        let mut best_match: Option<(f64, usize, usize)> = None;
        for &(rem_step_idx, b_idx) in &removed_positions {
            if used_removed.contains(&rem_step_idx) {
                continue;
            }
            if base_blocks[b_idx].kind != target_blocks[t_idx].kind {
                continue;
            }
            let sim = if base_keys[b_idx] == target_keys[t_idx] {
                1.0
            } else {
                jaccard_similarity(&base_sets[b_idx], &target_sets[t_idx])
            };
            if sim >= 0.88 && best_match.is_none_or(|(best_sim, _, _)| sim > best_sim) {
                best_match = Some((sim, rem_step_idx, b_idx));
            }
        }
        if let Some((_, rem_step_idx, b_idx)) = best_match {
            used_removed.insert(rem_step_idx);
            suppressed_step_indices.insert(rem_step_idx);
            steps[add_step_idx] = RawStep::Moved(b_idx, t_idx);
        }
    }

    // Build `DocumentDiffHunk` list & summary stats
    let mut hunks: Vec<DocumentDiffHunk> = Vec::new();
    let mut added_blocks = 0i32;
    let mut removed_blocks = 0i32;
    let mut modified_blocks = 0i32;
    let mut moved_blocks = 0i32;
    let mut high_risk_numbers = 0i32;
    let mut high_risk_dates = 0i32;

    for (step_idx, step) in steps.into_iter().enumerate() {
        if suppressed_step_indices.contains(&step_idx) {
            continue;
        }
        let hunk_idx = hunks.len();
        let hunk_id = format!("hunk-{hunk_idx}");

        match step {
            RawStep::Unchanged(b_idx, t_idx) => {
                let tb = &target_blocks[t_idx];
                let bb = &base_blocks[b_idx];
                hunks.push(DocumentDiffHunk {
                    id: hunk_id,
                    hunk_index: hunk_idx,
                    change_kind: DocumentDiffChangeKind::Unchanged,
                    block_kind: tb.kind,
                    section_title: tb
                        .section_title
                        .clone()
                        .or_else(|| bb.section_title.clone()),
                    base_block_index: Some(b_idx),
                    target_block_index: Some(t_idx),
                    moved_from_index: None,
                    moved_to_index: None,
                    page_number: tb.page_number.or(bb.page_number),
                    base_text: Some(bb.text.clone()),
                    target_text: Some(tb.text.clone()),
                    base_table_rows: bb.table_rows.clone(),
                    target_table_rows: tb.table_rows.clone(),
                    inline_tokens: Vec::new(),
                    table_cell_diffs: Vec::new(),
                    high_risk_pairs: Vec::new(),
                    risk_flags: Vec::new(),
                    is_protected_complex: bb.is_protected_complex || tb.is_protected_complex,
                    protection_reason: tb
                        .protection_reason
                        .clone()
                        .or_else(|| bb.protection_reason.clone()),
                    base_xml_paragraph_index: bb.xml_paragraph_index,
                    target_xml_paragraph_index: tb.xml_paragraph_index,
                });
            }
            RawStep::Added(t_idx) => {
                added_blocks += 1;
                let tb = &target_blocks[t_idx];
                let inline_tokens = build_inline_diff_tokens("", &tb.text, &hunk_id);
                let (high_risk_pairs, mut flags) =
                    scan_high_risk_entities("", &tb.text, &inline_tokens, &hunk_id);
                if tb.kind == DocumentBlockKind::Table {
                    flags.insert(DocumentDiffRiskFlag::TableMutation);
                }
                if !tb.native_revisions.is_empty() || !tb.comment_ids.is_empty() {
                    flags.insert(DocumentDiffRiskFlag::NativeRevisionOrComment);
                }
                for pair in &high_risk_pairs {
                    match pair.flag {
                        DocumentDiffRiskFlag::NumberOrCurrency => high_risk_numbers += 1,
                        DocumentDiffRiskFlag::DateOrDeadline => high_risk_dates += 1,
                        _ => {}
                    }
                }
                let table_cell_diffs = if tb.kind == DocumentBlockKind::Table {
                    diff_table_rows(&[], &tb.table_rows, &hunk_id)
                } else {
                    Vec::new()
                };
                hunks.push(DocumentDiffHunk {
                    id: hunk_id,
                    hunk_index: hunk_idx,
                    change_kind: DocumentDiffChangeKind::Added,
                    block_kind: tb.kind,
                    section_title: tb.section_title.clone(),
                    base_block_index: None,
                    target_block_index: Some(t_idx),
                    moved_from_index: None,
                    moved_to_index: None,
                    page_number: tb.page_number,
                    base_text: None,
                    target_text: Some(tb.text.clone()),
                    base_table_rows: Vec::new(),
                    target_table_rows: tb.table_rows.clone(),
                    inline_tokens,
                    table_cell_diffs,
                    high_risk_pairs,
                    risk_flags: flags.into_iter().collect(),
                    is_protected_complex: tb.is_protected_complex,
                    protection_reason: tb.protection_reason.clone(),
                    base_xml_paragraph_index: None,
                    target_xml_paragraph_index: tb.xml_paragraph_index,
                });
            }
            RawStep::Removed(b_idx) => {
                removed_blocks += 1;
                let bb = &base_blocks[b_idx];
                let inline_tokens = build_inline_diff_tokens(&bb.text, "", &hunk_id);
                let (high_risk_pairs, mut flags) =
                    scan_high_risk_entities(&bb.text, "", &inline_tokens, &hunk_id);
                if bb.kind == DocumentBlockKind::Table {
                    flags.insert(DocumentDiffRiskFlag::TableMutation);
                }
                if !bb.native_revisions.is_empty() || !bb.comment_ids.is_empty() {
                    flags.insert(DocumentDiffRiskFlag::NativeRevisionOrComment);
                }
                for pair in &high_risk_pairs {
                    match pair.flag {
                        DocumentDiffRiskFlag::NumberOrCurrency => high_risk_numbers += 1,
                        DocumentDiffRiskFlag::DateOrDeadline => high_risk_dates += 1,
                        _ => {}
                    }
                }
                let table_cell_diffs = if bb.kind == DocumentBlockKind::Table {
                    diff_table_rows(&bb.table_rows, &[], &hunk_id)
                } else {
                    Vec::new()
                };
                hunks.push(DocumentDiffHunk {
                    id: hunk_id,
                    hunk_index: hunk_idx,
                    change_kind: DocumentDiffChangeKind::Removed,
                    block_kind: bb.kind,
                    section_title: bb.section_title.clone(),
                    base_block_index: Some(b_idx),
                    target_block_index: None,
                    moved_from_index: None,
                    moved_to_index: None,
                    page_number: bb.page_number,
                    base_text: Some(bb.text.clone()),
                    target_text: None,
                    base_table_rows: bb.table_rows.clone(),
                    target_table_rows: Vec::new(),
                    inline_tokens,
                    table_cell_diffs,
                    high_risk_pairs,
                    risk_flags: flags.into_iter().collect(),
                    is_protected_complex: bb.is_protected_complex,
                    protection_reason: bb.protection_reason.clone(),
                    base_xml_paragraph_index: bb.xml_paragraph_index,
                    target_xml_paragraph_index: None,
                });
            }
            RawStep::Modified(b_idx, t_idx) => {
                modified_blocks += 1;
                let bb = &base_blocks[b_idx];
                let tb = &target_blocks[t_idx];
                let inline_tokens = build_inline_diff_tokens(&bb.text, &tb.text, &hunk_id);
                let (high_risk_pairs, mut flags) =
                    scan_high_risk_entities(&bb.text, &tb.text, &inline_tokens, &hunk_id);
                if bb.kind == DocumentBlockKind::Table || tb.kind == DocumentBlockKind::Table {
                    flags.insert(DocumentDiffRiskFlag::TableMutation);
                }
                if !bb.native_revisions.is_empty()
                    || !tb.native_revisions.is_empty()
                    || !bb.comment_ids.is_empty()
                    || !tb.comment_ids.is_empty()
                {
                    flags.insert(DocumentDiffRiskFlag::NativeRevisionOrComment);
                }
                for pair in &high_risk_pairs {
                    match pair.flag {
                        DocumentDiffRiskFlag::NumberOrCurrency => high_risk_numbers += 1,
                        DocumentDiffRiskFlag::DateOrDeadline => high_risk_dates += 1,
                        _ => {}
                    }
                }
                let table_cell_diffs =
                    if bb.kind == DocumentBlockKind::Table || tb.kind == DocumentBlockKind::Table {
                        diff_table_rows(&bb.table_rows, &tb.table_rows, &hunk_id)
                    } else {
                        Vec::new()
                    };
                hunks.push(DocumentDiffHunk {
                    id: hunk_id,
                    hunk_index: hunk_idx,
                    change_kind: DocumentDiffChangeKind::Modified,
                    block_kind: tb.kind,
                    section_title: tb
                        .section_title
                        .clone()
                        .or_else(|| bb.section_title.clone()),
                    base_block_index: Some(b_idx),
                    target_block_index: Some(t_idx),
                    moved_from_index: None,
                    moved_to_index: None,
                    page_number: tb.page_number.or(bb.page_number),
                    base_text: Some(bb.text.clone()),
                    target_text: Some(tb.text.clone()),
                    base_table_rows: bb.table_rows.clone(),
                    target_table_rows: tb.table_rows.clone(),
                    inline_tokens,
                    table_cell_diffs,
                    high_risk_pairs,
                    risk_flags: flags.into_iter().collect(),
                    is_protected_complex: bb.is_protected_complex || tb.is_protected_complex,
                    protection_reason: tb
                        .protection_reason
                        .clone()
                        .or_else(|| bb.protection_reason.clone()),
                    base_xml_paragraph_index: bb.xml_paragraph_index,
                    target_xml_paragraph_index: tb.xml_paragraph_index,
                });
            }
            RawStep::Moved(b_idx, t_idx) => {
                moved_blocks += 1;
                let bb = &base_blocks[b_idx];
                let tb = &target_blocks[t_idx];
                let inline_tokens = if base_keys[b_idx] == target_keys[t_idx] {
                    Vec::new()
                } else {
                    build_inline_diff_tokens(&bb.text, &tb.text, &hunk_id)
                };
                let (high_risk_pairs, flags) = if inline_tokens.is_empty() {
                    (Vec::new(), BTreeSet::new())
                } else {
                    scan_high_risk_entities(&bb.text, &tb.text, &inline_tokens, &hunk_id)
                };
                for pair in &high_risk_pairs {
                    match pair.flag {
                        DocumentDiffRiskFlag::NumberOrCurrency => high_risk_numbers += 1,
                        DocumentDiffRiskFlag::DateOrDeadline => high_risk_dates += 1,
                        _ => {}
                    }
                }
                hunks.push(DocumentDiffHunk {
                    id: hunk_id,
                    hunk_index: hunk_idx,
                    change_kind: DocumentDiffChangeKind::Moved,
                    block_kind: tb.kind,
                    section_title: tb
                        .section_title
                        .clone()
                        .or_else(|| bb.section_title.clone()),
                    base_block_index: Some(b_idx),
                    target_block_index: Some(t_idx),
                    moved_from_index: Some(b_idx),
                    moved_to_index: Some(t_idx),
                    page_number: tb.page_number.or(bb.page_number),
                    base_text: Some(bb.text.clone()),
                    target_text: Some(tb.text.clone()),
                    base_table_rows: bb.table_rows.clone(),
                    target_table_rows: tb.table_rows.clone(),
                    inline_tokens,
                    table_cell_diffs: Vec::new(),
                    high_risk_pairs,
                    risk_flags: flags.into_iter().collect(),
                    is_protected_complex: bb.is_protected_complex || tb.is_protected_complex,
                    protection_reason: tb
                        .protection_reason
                        .clone()
                        .or_else(|| bb.protection_reason.clone()),
                    base_xml_paragraph_index: bb.xml_paragraph_index,
                    target_xml_paragraph_index: tb.xml_paragraph_index,
                });
            }
        }
    }

    // 12-bucket minimap projection
    let mut raw_buckets = vec![0i32; MINIMAP_BUCKET_COUNT];
    let total_hunks = hunks.len().max(1);
    for (idx, hunk) in hunks.iter().enumerate() {
        if hunk.change_kind == DocumentDiffChangeKind::Unchanged {
            continue;
        }
        let is_high_risk = hunk.risk_flags.iter().any(|f| {
            matches!(
                f,
                DocumentDiffRiskFlag::NumberOrCurrency | DocumentDiffRiskFlag::DateOrDeadline
            )
        });
        let slot = ((idx * MINIMAP_BUCKET_COUNT) / total_hunks).min(MINIMAP_BUCKET_COUNT - 1);
        raw_buckets[slot] = raw_buckets[slot].max(if is_high_risk { 2 } else { 1 });
    }

    let sheet_diffs = if !base.sheets.is_empty() || !target.sheets.is_empty() {
        diff_spreadsheets(&base.sheets, &target.sheets, sheet_name, primary_key_col)
    } else {
        Vec::new()
    };
    let comment_diffs = diff_comments(&base.comments, &target.comments);

    let family = DocumentFormatFamily::from_raw_str(&target.format_family);
    let supports_visual_page_overlay = family == DocumentFormatFamily::Pdf;
    let (can_synthesize_two_way, synthesis_unavailable_reason) = match family {
        DocumentFormatFamily::Markdown | DocumentFormatFamily::PlainText => (true, None),
        DocumentFormatFamily::Docx => {
            let has_editable_p = hunks.iter().any(|h| {
                h.change_kind.is_changed()
                    && !h.is_protected_complex
                    && (h.target_xml_paragraph_index.is_some()
                        || h.base_xml_paragraph_index.is_some())
            });
            if has_editable_p {
                (true, None)
            } else {
                (
                    false,
                    Some(
                        "当前差异仅涉及受保护的复杂排版或表格结构，请使用系统应用修改原稿。"
                            .to_string(),
                    ),
                )
            }
        }
        _ => (
            false,
            Some("当前格式仅支持只读精细对比，请使用系统默认应用修改原稿。".to_string()),
        ),
    };

    DocumentComparisonReport {
        base_asset_id: base.asset_id,
        target_asset_id: target.asset_id,
        base_title: base.title.clone(),
        target_title: target.title.clone(),
        format_family: target.format_family.clone(),
        summary: DocumentDiffSummary {
            compared_to_asset_id: base.asset_id,
            added_blocks,
            removed_blocks,
            modified_blocks,
            moved_blocks,
            high_risk_number_changes: high_risk_numbers,
            high_risk_date_changes: high_risk_dates,
            minimap_buckets: normalize_minimap_buckets(&raw_buckets),
        },
        hunks,
        sheet_diffs,
        comment_diffs,
        used_ocr,
        supports_visual_page_overlay,
        can_synthesize_two_way,
        synthesis_unavailable_reason,
    }
}
