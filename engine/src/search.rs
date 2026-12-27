//! Search and ordering, mirroring Maccy's `Sorter`/`Search` behaviour:
//! fuzzy, exact and regular-expression search, with pinned items kept in their
//! own section (top or bottom).

use crate::config::{PinTo, SearchMode, SortBy};
use crate::model::Item;
use regex::RegexBuilder;
use std::cmp::Ordering;

pub fn visible_indices(
    items: &[Item],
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
                .filter(|&i| items[i].search_text().to_lowercase().contains(&lower))
                .collect()
        }
        SearchMode::Regex => match RegexBuilder::new(needle)
            .case_insensitive(true)
            .size_limit(1 << 20)
            .build()
        {
            Ok(re) => base
                .into_iter()
                .filter(|&i| re.is_match(&items[i].search_text()))
                .collect(),
            Err(_) => Vec::new(),
        },
        SearchMode::Fuzzy => {
            let mut scored: Vec<(usize, i64, usize)> = base
                .iter()
                .enumerate()
                .filter_map(|(pos, &i)| {
                    fuzzy_score(&items[i].search_text(), needle).map(|score| (i, score, pos))
                })
                .collect();
            scored.sort_by(|a, b| {
                b.1.cmp(&a.1)
                    .then_with(|| a.2.cmp(&b.2))
                    .then_with(|| a.0.cmp(&b.0))
            });
            scored.into_iter().map(|(i, _, _)| i).collect()
        }
    };
    partition_pins(items, matched, pin_to)
}

fn partition_pins(items: &[Item], order: Vec<usize>, pin_to: PinTo) -> Vec<usize> {
    let mut pinned = Vec::new();
    let mut unpinned = Vec::new();
    for i in order {
        if items[i].pinned {
            pinned.push(i);
        } else {
            unpinned.push(i);
        }
    }
    match pin_to {
        PinTo::Top => pinned.into_iter().chain(unpinned).collect(),
        PinTo::Bottom => unpinned.into_iter().chain(pinned).collect(),
    }
}

fn base_order(items: &[Item], sort_by: SortBy) -> Vec<usize> {
    let mut order: Vec<usize> = (0..items.len()).collect();
    order.sort_by(|&a, &b| compare_items(&items[a], &items[b], sort_by));
    order
}

fn compare_items(a: &Item, b: &Item, sort_by: SortBy) -> Ordering {
    let tie = || {
        b.last_copied_at
            .cmp(&a.last_copied_at)
            .then_with(|| b.id.cmp(&a.id))
    };
    match sort_by {
        SortBy::LastCopied => tie(),
        SortBy::FirstCopied => b.created_at.cmp(&a.created_at).then_with(tie),
        SortBy::Copies => b.copy_count.cmp(&a.copy_count).then_with(tie),
        SortBy::Title => a
            .title()
            .to_lowercase()
            .cmp(&b.title().to_lowercase())
            .then_with(tie),
    }
}

/// Case-insensitive subsequence match with bonuses for consecutive characters
/// and matches at word boundaries. Returns `None` when not a subsequence.
pub fn fuzzy_score(haystack: &str, needle: &str) -> Option<i64> {
    let needle: Vec<char> = needle
        .chars()
        .flat_map(|c| c.to_lowercase())
        .filter(|c| !c.is_whitespace())
        .collect();
    if needle.is_empty() {
        return Some(0);
    }
    let hay: Vec<char> = haystack.chars().flat_map(|c| c.to_lowercase()).collect();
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
        // Look ahead for a word-boundary match within a small window; this
        // makes "sc" prefer "Screen Capture" over the middle of "escape".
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
            // Prefer matches near the beginning of the string.
            bonus += (8i64 - (chosen as i64 / 4)).max(0);
        }
        if chosen == 0 || (!is_word_char(hay[chosen - 1]) && is_word_char(hay[chosen])) {
            bonus += 12;
        }
        // Camel-case boundary in the original string.
        if chosen > 0 && hay[chosen].is_lowercase() && hay[chosen - 1].is_uppercase() {
            bonus += 6;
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
