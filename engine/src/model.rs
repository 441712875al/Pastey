//! Clipboard history item model.

use crate::util::{fnv1a64, one_line, parse_hex_color, truncate_chars};
use serde::{Deserialize, Serialize};
use std::path::Path;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ItemKind {
    Text,
    Image,
    Files,
}

impl ItemKind {
    pub fn as_str(self) -> &'static str {
        match self {
            ItemKind::Text => "text",
            ItemKind::Image => "image",
            ItemKind::Files => "files",
        }
    }

    pub fn parse(s: &str) -> Self {
        match s {
            "image" => ItemKind::Image,
            "files" => ItemKind::Files,
            _ => ItemKind::Text,
        }
    }
}

/// A freshly observed pasteboard snapshot, before it is written to storage.
#[derive(Debug, Clone, Default)]
pub struct NewItem {
    pub kind: Option<ItemKind>,
    pub text: Option<String>,
    pub rtf: Option<Vec<u8>>,
    pub html: Option<Vec<u8>>,
    pub image_png: Option<Vec<u8>>,
    pub image_width: u32,
    pub image_height: u32,
    pub file_paths: Vec<String>,
    pub source_app: Option<String>,
    pub source_bundle_id: Option<String>,
    pub is_screenshot: bool,
}

impl NewItem {
    pub fn kind(&self) -> ItemKind {
        self.kind.unwrap_or_else(|| {
            if !self.file_paths.is_empty() {
                ItemKind::Files
            } else if self.image_png.is_some() {
                ItemKind::Image
            } else {
                ItemKind::Text
            }
        })
    }

    pub fn content_hash(&self) -> String {
        let kind = self.kind().as_str().as_bytes();
        let text = self.text.as_deref().unwrap_or("").as_bytes();
        let image = self.image_png.as_deref().unwrap_or(&[]);
        let files = self.file_paths.join("\n");
        let files = files.as_bytes();
        // The screenshot flag is deliberately excluded: identical bytes are
        // the same history entry, and is_screenshot is upgraded via MAX() when
        // a screenshot matches an existing image.
        format!("{:016x}", fnv1a64(&[kind, text, image, files]))
    }

    /// Whether this snapshot contains anything the user wants stored.
    pub fn is_empty(&self) -> bool {
        let text_empty = self.text.as_deref().map(str::is_empty).unwrap_or(true);
        text_empty && self.image_png.is_none() && self.file_paths.is_empty()
    }
}

/// A persisted history entry.
#[derive(Debug, Clone)]
pub struct Item {
    pub id: i64,
    pub kind: ItemKind,
    pub text: Option<String>,
    pub rtf: Option<Vec<u8>>,
    pub html: Option<Vec<u8>>,
    pub image_png: Option<Vec<u8>>,
    pub image_width: u32,
    pub image_height: u32,
    pub file_paths: Vec<String>,
    pub source_app: Option<String>,
    pub source_bundle_id: Option<String>,
    pub is_screenshot: bool,
    pub pinned: bool,
    pub created_at: i64,
    pub last_copied_at: i64,
    pub copy_count: i64,
    #[allow(dead_code)]
    pub content_hash: String,
}

impl Item {
    pub fn size_bytes(&self) -> u64 {
        let mut n = 0u64;
        n += self.text.as_ref().map(|v| v.len() as u64).unwrap_or(0);
        n += self.rtf.as_ref().map(|v| v.len() as u64).unwrap_or(0);
        n += self.html.as_ref().map(|v| v.len() as u64).unwrap_or(0);
        n += self.image_png.as_ref().map(|v| v.len() as u64).unwrap_or(0);
        n += self.file_paths.iter().map(|p| p.len() as u64).sum::<u64>();
        n
    }

    /// Sort/title text. Kept deterministic so "sort by title" and search are
    /// stable regardless of how the item was captured.
    pub fn title(&self) -> String {
        match self.kind {
            ItemKind::Text => {
                let t = self.text.as_deref().unwrap_or("");
                let line = one_line(t, false);
                if line.is_empty() {
                    "Empty text".to_string()
                } else {
                    truncate_chars(&line, 60)
                }
            }
            ItemKind::Image => {
                let label = if self.is_screenshot {
                    "Screenshot"
                } else {
                    "Image"
                };
                if self.image_width > 0 && self.image_height > 0 {
                    format!("{label} {}×{}", self.image_width, self.image_height)
                } else {
                    label.to_string()
                }
            }
            ItemKind::Files => match self.file_paths.as_slice() {
                [] => "Files".to_string(),
                [one] => Path::new(one)
                    .file_name()
                    .map(|s| s.to_string_lossy().into_owned())
                    .unwrap_or_else(|| one.clone()),
                [first, rest @ ..] => format!(
                    "{} (+{})",
                    Path::new(first)
                        .file_name()
                        .map(|s| s.to_string_lossy().into_owned())
                        .unwrap_or_else(|| first.clone()),
                    rest.len()
                ),
            },
        }
    }

    /// Text searched by exact/fuzzy/regex modes. Includes metadata so users can
    /// find items by source app or by "screenshot".
    pub fn search_text(&self) -> String {
        let mut s = String::new();
        if let Some(t) = &self.text {
            s.push_str(t);
            s.push('\n');
        }
        if self.kind == ItemKind::Image {
            s.push_str(if self.is_screenshot {
                "screenshot image "
            } else {
                "image "
            });
        }
        for p in &self.file_paths {
            s.push_str(p);
            s.push('\n');
        }
        if let Some(app) = &self.source_app {
            s.push_str(app);
        }
        s
    }

    /// Primary line in the popup list (the SwiftUI front end formats its own
    /// display strings; kept for tests and potential other clients).
    #[allow(dead_code)]
    pub fn primary_line(&self, special: bool) -> String {
        match self.kind {
            ItemKind::Text => {
                let raw = self.text.as_deref().unwrap_or("");
                let line = one_line(raw, special);
                if line.is_empty() {
                    "(empty)".into()
                } else {
                    line
                }
            }
            ItemKind::Image => {
                let label = if self.is_screenshot {
                    "Screenshot"
                } else {
                    "Image"
                };
                if self.image_width > 0 && self.image_height > 0 {
                    format!("{label} · {}×{}", self.image_width, self.image_height)
                } else {
                    label.to_string()
                }
            }
            ItemKind::Files => self.title(),
        }
    }

    #[allow(dead_code)]
    pub fn secondary_line(&self, now_ms: i64, special: bool) -> String {
        let mut parts: Vec<String> = Vec::new();
        parts.push(crate::util::relative_time(now_ms, self.last_copied_at));
        if self.copy_count > 1 {
            parts.push(format!("{}×", self.copy_count));
        }
        if self.kind == ItemKind::Files {
            let n = self.file_paths.len();
            parts.push(format!("{n} file{}", if n == 1 { "" } else { "s" }));
        }
        if let Some(app) = &self.source_app {
            if !app.is_empty() {
                parts.push(app.clone());
            }
        } else if self.is_screenshot {
            parts.push("Screenshot".into());
        }
        if self
            .text
            .as_deref()
            .map(|t| parse_hex_color(t).is_some())
            .unwrap_or(false)
        {
            let _ = special;
        }
        parts.join(" · ")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text_item(text: &str) -> Item {
        Item {
            id: 1,
            kind: ItemKind::Text,
            text: Some(text.into()),
            rtf: None,
            html: None,
            image_png: None,
            image_width: 0,
            image_height: 0,
            file_paths: vec![],
            source_app: Some("Safari".into()),
            source_bundle_id: None,
            is_screenshot: false,
            pinned: false,
            created_at: 0,
            last_copied_at: 0,
            copy_count: 1,
            content_hash: "x".into(),
        }
    }

    #[test]
    fn hash_distinguishes_kind_and_content() {
        let a = NewItem {
            kind: Some(ItemKind::Text),
            text: Some("hello".into()),
            ..Default::default()
        };
        let b = NewItem {
            kind: Some(ItemKind::Text),
            text: Some("hello!".into()),
            ..Default::default()
        };
        assert_ne!(a.content_hash(), b.content_hash());
        let shot = NewItem {
            kind: Some(ItemKind::Image),
            image_png: Some(vec![1, 2, 3]),
            is_screenshot: true,
            ..Default::default()
        };
        let img = NewItem {
            kind: Some(ItemKind::Image),
            image_png: Some(vec![1, 2, 3]),
            is_screenshot: false,
            ..Default::default()
        };
        assert_eq!(shot.content_hash(), img.content_hash());
        let other_kind = NewItem {
            kind: Some(ItemKind::Files),
            image_png: Some(vec![1, 2, 3]),
            ..Default::default()
        };
        assert_ne!(img.content_hash(), other_kind.content_hash());
    }

    #[test]
    fn titles_and_lines() {
        let it = text_item("hello\nworld");
        assert_eq!(it.title(), "hello world");
        assert_eq!(it.primary_line(false), "hello world");
        assert_eq!(it.primary_line(true), "hello⏎world");
        let mut img = text_item("");
        img.kind = ItemKind::Image;
        img.is_screenshot = true;
        img.image_width = 800;
        img.image_height = 600;
        assert_eq!(img.primary_line(false), "Screenshot · 800×600");
        let mut files = text_item("");
        files.kind = ItemKind::Files;
        files.file_paths = vec!["/tmp/a.txt".into(), "/tmp/b.txt".into()];
        assert_eq!(files.title(), "a.txt (+1)");
    }
}
