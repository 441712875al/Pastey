//! 搜索与排序实现：支持模糊、精确和正则搜索，固定条目独立分组（置顶或置底）。
//!
//! 针对 `CachedItem` 提供预计算小写索引与纯 ASCII 零分配模糊匹配快速路径。

use crate::config::{PinTo, SearchMode, SortBy};
use crate::model::Searchable;
use regex::RegexBuilder;
use std::cmp::Ordering;

pub fn visible_indices<T: Searchable>(
    items: &[T],
    query: &str,
    mode: SearchMode,
    sort_by: SortBy,
    pin_to: PinTo,
) -> Vec<usize> {
    let base = base_order(items, sort_by);
    let needle = query.trim();
    if needle.is_empty() {
        return partition_pins(items, base, pin_to);
    }

    let matched: Vec<usize> = match mode {
        SearchMode::Exact => {
            let lower = needle.to_lowercase();
            base.into_iter()
                .filter(|&i| {
                    if let Some((pre_lower, _)) = items[i].precomputed_lower() {
                        pre_lower.contains(&lower)
                    } else {
                        items[i].search_haystack().to_lowercase().contains(&lower)
                    }
                })
                .collect()
        }
        SearchMode::Regex => match RegexBuilder::new(needle)
            .case_insensitive(true)
            .size_limit(1 << 20)
            .build()
        {
            Ok(re) => base
                .into_iter()
                .filter(|&i| re.is_match(&items[i].search_haystack()))
                .collect(),
            Err(_) => Vec::new(),
        },
        SearchMode::Fuzzy => {
            let needle_chars: Vec<char> = needle
                .chars()
                .flat_map(|c| c.to_lowercase())
                .filter(|c| !c.is_whitespace())
                .collect();
            if needle_chars.is_empty() {
                return partition_pins(items, base, pin_to);
            }
            let needle_ascii: Option<Vec<u8>> = if needle_chars.iter().all(char::is_ascii) {
                Some(needle_chars.iter().map(|&c| c as u8).collect())
            } else {
                None
            };

            let mut scored: Vec<(usize, i64, usize)> = base
                .iter()
                .enumerate()
                .filter_map(|(pos, &i)| {
                    let score = score_item(&items[i], &needle_chars, needle_ascii.as_deref());
                    score.map(|s| (i, s, pos))
                })
                .collect();
            scored.sort_unstable_by(|a, b| {
                b.1.cmp(&a.1)
                    .then_with(|| a.2.cmp(&b.2))
                    .then_with(|| a.0.cmp(&b.0))
            });
            scored.into_iter().map(|(i, _, _)| i).collect()
        }
    };
    partition_pins(items, matched, pin_to)
}

fn score_item<T: Searchable>(
    item: &T,
    needle_chars: &[char],
    needle_ascii: Option<&[u8]>,
) -> Option<i64> {
    if let Some((pre_lower, pre_chars)) = item.precomputed_lower() {
        if let Some(na) = needle_ascii {
            if pre_lower.is_ascii() {
                let orig = item.search_haystack();
                return fuzzy_score_ascii(orig.as_bytes(), pre_lower.as_bytes(), na);
            }
        }
        if !pre_chars.is_empty() {
            return fuzzy_score_chars(pre_chars, needle_chars);
        }
        let chars: Vec<char> = pre_lower.chars().collect();
        return fuzzy_score_chars(&chars, needle_chars);
    }
    let hay = item.search_haystack();
    if let Some(na) = needle_ascii {
        if hay.is_ascii() {
            let lower = hay.to_ascii_lowercase();
            return fuzzy_score_ascii(hay.as_bytes(), lower.as_bytes(), na);
        }
    }
    let hay_chars: Vec<char> = hay.chars().flat_map(|c| c.to_lowercase()).collect();
    fuzzy_score_chars(&hay_chars, needle_chars)
}

fn partition_pins<T: Searchable>(items: &[T], order: Vec<usize>, pin_to: PinTo) -> Vec<usize> {
    let mut pinned = Vec::with_capacity(order.len().min(16));
    let mut unpinned = Vec::with_capacity(order.len());
    for i in order {
        if items[i].pinned() {
            pinned.push(i);
        } else {
            unpinned.push(i);
        }
    }
    match pin_to {
        PinTo::Top => {
            pinned.extend(unpinned);
            pinned
        }
        PinTo::Bottom => {
            unpinned.extend(pinned);
            unpinned
        }
    }
}

fn base_order<T: Searchable>(items: &[T], sort_by: SortBy) -> Vec<usize> {
    let mut order: Vec<usize> = (0..items.len()).collect();
    order.sort_unstable_by(|&a, &b| compare_items(&items[a], &items[b], sort_by));
    order
}

fn compare_items<T: Searchable>(a: &T, b: &T, sort_by: SortBy) -> Ordering {
    let tie = || {
        b.last_copied_at()
            .cmp(&a.last_copied_at())
            .then_with(|| b.id().cmp(&a.id()))
    };
    match sort_by {
        SortBy::LastCopied => tie(),
        SortBy::FirstCopied => b.created_at().cmp(&a.created_at()).then_with(tie),
        SortBy::Copies => b.copy_count().cmp(&a.copy_count()).then_with(tie),
        SortBy::Title => a.title_lower().cmp(&b.title_lower()).then_with(tie),
    }
}

/// 纯 ASCII 字节切片零堆分配模糊匹配（支持连续字符、词边界、起始位置与驼峰加分）。
fn fuzzy_score_ascii(hay_orig: &[u8], hay_lower: &[u8], needle_lower: &[u8]) -> Option<i64> {
    if needle_lower.is_empty() {
        return Some(0);
    }
    if hay_lower.len() < needle_lower.len() {
        return None;
    }
    let is_word_byte = |b: u8| b.is_ascii_alphanumeric() || b == b'_';
    let mut score: i64 = 0;
    let mut ni = 0usize;
    let mut prev_match: Option<usize> = None;
    let mut i = 0usize;

    while i < hay_lower.len() && ni < needle_lower.len() {
        if hay_lower[i] != needle_lower[ni] {
            i += 1;
            continue;
        }
        let mut chosen = i;
        let consecutive = prev_match.map(|p| i == p + 1).unwrap_or(false);
        let boundary = i == 0 || (!is_word_byte(hay_lower[i - 1]) && is_word_byte(hay_lower[i]));
        if !consecutive && !boundary {
            let limit = (i + 12).min(hay_lower.len());
            for j in (i + 1)..limit {
                if hay_lower[j] == needle_lower[ni]
                    && !is_word_byte(hay_lower[j - 1])
                    && is_word_byte(hay_lower[j])
                {
                    chosen = j;
                    break;
                }
            }
        }
        let mut bonus = 10i64;
        if let Some(p) = prev_match {
            if chosen == p + 1 {
                bonus += 15;
            } else {
                let gap = (chosen - p - 1) as i64;
                bonus -= gap.min(12);
            }
        } else {
            bonus += (8i64 - (chosen as i64 / 4)).max(0);
        }
        if chosen == 0 || (!is_word_byte(hay_lower[chosen - 1]) && is_word_byte(hay_lower[chosen]))
        {
            bonus += 12;
        }
        if chosen > 0
            && chosen < hay_orig.len()
            && hay_orig[chosen].is_ascii_uppercase()
            && hay_orig[chosen - 1].is_ascii_lowercase()
        {
            bonus += 6;
        }
        score += bonus;
        prev_match = Some(chosen);
        i = chosen + 1;
        ni += 1;
    }
    if ni == needle_lower.len() {
        Some(score)
    } else {
        None
    }
}

/// 预转小写的 Unicode 字符切片模糊匹配（零重复分配）。
fn fuzzy_score_chars(hay: &[char], needle: &[char]) -> Option<i64> {
    if needle.is_empty() {
        return Some(0);
    }
    if hay.len() < needle.len() {
        return None;
    }

    let is_word_char = |c: char| c.is_alphanumeric() || c == '_';
    let mut score: i64 = 0;
    let mut ni = 0usize;
    let mut prev_match: Option<usize> = None;
    let mut i = 0usize;
    while i < hay.len() && ni < needle.len() {
        if hay[i] != needle[ni] {
            i += 1;
            continue;
        }
        let mut chosen = i;
        let consecutive = prev_match.map(|p| i == p + 1).unwrap_or(false);
        let boundary = i == 0 || (!is_word_char(hay[i - 1]) && is_word_char(hay[i]));
        if !consecutive && !boundary {
            let limit = (i + 12).min(hay.len());
            for j in (i + 1)..limit {
                if hay[j] == needle[ni] && !is_word_char(hay[j - 1]) && is_word_char(hay[j]) {
                    chosen = j;
                    break;
                }
            }
        }
        let mut bonus = 10i64;
        if let Some(p) = prev_match {
            if chosen == p + 1 {
                bonus += 15;
            } else {
                let gap = (chosen - p - 1) as i64;
                bonus -= gap.min(12);
            }
        } else {
            bonus += (8i64 - (chosen as i64 / 4)).max(0);
        }
        if chosen == 0 || (!is_word_char(hay[chosen - 1]) && is_word_char(hay[chosen])) {
            bonus += 12;
        }
        score += bonus;
        prev_match = Some(chosen);
        i = chosen + 1;
        ni += 1;
    }
    if ni == needle.len() {
        Some(score)
    } else {
        None
    }
}

/// 独立模糊匹配函数：对连续字符和词边界给予额外权重，不匹配时返回 `None`。
#[allow(dead_code)]
pub fn fuzzy_score(haystack: &str, needle: &str) -> Option<i64> {
    let needle_chars: Vec<char> = needle
        .chars()
        .flat_map(|c| c.to_lowercase())
        .filter(|c| !c.is_whitespace())
        .collect();
    if needle_chars.is_empty() {
        return Some(0);
    }
    if haystack.is_ascii() && needle_chars.iter().all(char::is_ascii) {
        let lower = haystack.to_ascii_lowercase();
        let nb: Vec<u8> = needle_chars.iter().map(|&c| c as u8).collect();
        return fuzzy_score_ascii(haystack.as_bytes(), lower.as_bytes(), &nb);
    }
    let hay: Vec<char> = haystack.chars().flat_map(|c| c.to_lowercase()).collect();
    fuzzy_score_chars(&hay, &needle_chars)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::PinTo;
    use crate::model::{Item, ItemKind};

    fn item(id: i64, text: &str, pinned: bool, copies: i64, last: i64) -> Item {
        Item {
            id,
            kind: ItemKind::Text,
            text: Some(text.into()),
            rtf: None,
            html: None,
            image_png: None,
            image_width: 0,
            image_height: 0,
            file_paths: vec![],
            source_app: None,
            source_bundle_id: None,
            is_screenshot: false,
            pinned,
            created_at: last,
            last_copied_at: last,
            copy_count: copies,
            content_hash: format!("h{id}"),
        }
    }

    #[test]
    fn fuzzy_basics() {
        assert!(fuzzy_score("Clipboard History", "cbh").is_some());
        assert!(fuzzy_score("Clipboard", "xyz").is_none());
        assert!(fuzzy_score("Screenshot 800×600", "shot").is_some());
        let good = fuzzy_score("Screen Capture", "sc").unwrap();
        let awkward = fuzzy_score("escape", "sc").unwrap_or(i64::MIN);
        assert!(good > awkward);
    }

    #[test]
    fn exact_is_case_insensitive() {
        let items = vec![
            item(1, "Hello World", false, 1, 1),
            item(2, "goodbye", false, 1, 2),
        ];
        assert_eq!(
            visible_indices(
                &items,
                "HELLO",
                SearchMode::Exact,
                SortBy::LastCopied,
                PinTo::Top
            ),
            vec![0]
        );
        assert_eq!(
            visible_indices(
                &items,
                "xyz",
                SearchMode::Exact,
                SortBy::LastCopied,
                PinTo::Top
            ),
            Vec::<usize>::new()
        );
    }

    #[test]
    fn regex_and_invalid_regex() {
        let items = vec![item(1, "abc 123", false, 1, 1), item(2, "abc", false, 1, 2)];
        let got = visible_indices(
            &items,
            r"\d+",
            SearchMode::Regex,
            SortBy::LastCopied,
            PinTo::Top,
        );
        assert_eq!(got, vec![0]);
        let got = visible_indices(
            &items,
            "(unclosed",
            SearchMode::Regex,
            SortBy::LastCopied,
            PinTo::Top,
        );
        assert!(got.is_empty());
    }

    #[test]
    fn pins_top_and_bottom() {
        let items = vec![
            item(1, "one", false, 1, 30),
            item(2, "two", true, 1, 10),
            item(3, "three", false, 1, 20),
        ];
        let top = visible_indices(
            &items,
            "",
            SearchMode::Fuzzy,
            SortBy::LastCopied,
            PinTo::Top,
        );
        assert_eq!(top, vec![1, 0, 2]);
        let bottom = visible_indices(
            &items,
            "",
            SearchMode::Fuzzy,
            SortBy::LastCopied,
            PinTo::Bottom,
        );
        assert_eq!(bottom, vec![0, 2, 1]);
    }

    #[test]
    fn sort_modes() {
        let items = vec![
            item(1, "bravo", false, 5, 10),
            item(2, "alpha", false, 1, 20),
            item(3, "charlie", false, 3, 30),
        ];
        let by_copies = visible_indices(&items, "", SearchMode::Fuzzy, SortBy::Copies, PinTo::Top);
        assert_eq!(by_copies, vec![0, 2, 1]);
        let by_title = visible_indices(&items, "", SearchMode::Fuzzy, SortBy::Title, PinTo::Top);
        assert_eq!(by_title, vec![1, 0, 2]);
    }

    #[test]
    fn pins_stay_grouped_while_searching() {
        let items = vec![
            item(1, "apple pie", false, 1, 30),
            item(2, "apple", true, 1, 10),
            item(3, "pineapple", false, 1, 20),
        ];
        let got = visible_indices(
            &items,
            "apple",
            SearchMode::Fuzzy,
            SortBy::LastCopied,
            PinTo::Top,
        );
        assert_eq!(got[0], 1);
        assert_eq!(got.len(), 3);
    }
}
