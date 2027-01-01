//! 剪贴板历史条目数据模型（完整持久化模型与轻量常驻内存摘要模型）。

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

/// 刚从系统剪贴板捕获、尚未写入数据库的快照。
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
    #[allow(dead_code)]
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
        // 哈希计算故意排除截图标记：相同字节归并到同一条历史，截图标记通过 MAX() 升级。
        format!("{:016x}", fnv1a64(&[kind, text, image, files]))
    }

    /// 判断快照是否包含需要保存的有效内容。
    pub fn is_empty(&self) -> bool {
        let text_empty = self.text.as_deref().map(str::is_empty).unwrap_or(true);
        text_empty && self.image_png.is_none() && self.file_paths.is_empty()
    }
}

/// 搜索与排序所需的统一只读视图接口。
pub trait Searchable {
    fn id(&self) -> i64;
    fn pinned(&self) -> bool;
    fn created_at(&self) -> i64;
    fn last_copied_at(&self) -> i64;
    fn copy_count(&self) -> i64;
    fn title_lower(&self) -> std::borrow::Cow<'_, str>;
    fn search_haystack(&self) -> std::borrow::Cow<'_, str>;
    /// 若已预计算小写文本则直接返回借用，避免搜索时重复分配。
    fn precomputed_lower(&self) -> Option<(&str, &[char])> {
        None
    }
}

/// 构造用于排序的标题字符串。
pub fn build_title(
    kind: ItemKind,
    text: Option<&str>,
    is_screenshot: bool,
    image_width: u32,
    image_height: u32,
    file_paths: &[String],
) -> String {
    match kind {
        ItemKind::Text => {
            let t = text.unwrap_or("");
            let line = one_line(t, false);
            if line.is_empty() {
                "Empty text".to_string()
            } else {
                truncate_chars(&line, 60)
            }
        }
        ItemKind::Image => {
            let label = if is_screenshot { "Screenshot" } else { "Image" };
            if image_width > 0 && image_height > 0 {
                format!("{label} {image_width}×{image_height}")
            } else {
                label.to_string()
            }
        }
        ItemKind::Files => match file_paths {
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

/// 构造包含文本、类型关键词、文件路径和来源应用的检索文本。
pub fn build_search_text(
    kind: ItemKind,
    text: Option<&str>,
    is_screenshot: bool,
    file_paths: &[String],
    source_app: Option<&str>,
) -> String {
    let cap = text.map_or(0, str::len) + file_paths.len() * 32 + 32;
    let mut s = String::with_capacity(cap);
    if let Some(t) = text {
        s.push_str(t);
        s.push('\n');
    }
    if kind == ItemKind::Image {
        s.push_str(if is_screenshot {
            "screenshot image "
        } else {
            "image "
        });
    }
    for p in file_paths {
        s.push_str(p);
        s.push('\n');
    }
    if let Some(app) = source_app {
        s.push_str(app);
    }
    s
}

/// 引擎内存常驻的轻量条目摘要：不持有 PNG / RTF / HTML 二进制大块，并预计算搜索索引。
#[derive(Debug, Clone)]
pub struct CachedItem {
    pub id: i64,
    pub kind: ItemKind,
    pub display_text: Option<String>,
    pub text_chars: usize,
    pub image_width: u32,
    pub image_height: u32,
    pub image_bytes: usize,
    pub file_paths: Vec<String>,
    pub source_app: Option<String>,
    #[allow(dead_code)]
    pub source_bundle_id: Option<String>,
    pub is_screenshot: bool,
    pub pinned: bool,
    pub created_at: i64,
    pub last_copied_at: i64,
    pub copy_count: i64,
    pub size_bytes: u64,
    pub has_rich: bool,
    title_lower_cache: String,
    search_text_cache: String,
    search_lower_cache: String,
    /// 仅在包含非 ASCII 字符（如中文）时预存小写字符序列，纯 ASCII 条目为空以节省内存。
    search_lower_chars_cache: Vec<char>,
}

#[allow(clippy::too_many_arguments)]
impl CachedItem {
    pub fn new(
        id: i64,
        kind: ItemKind,
        raw_text_prefix: Option<String>,
        total_text_chars: usize,
        text_bytes: u64,
        rtf_bytes: u64,
        html_bytes: u64,
        image_bytes: usize,
        image_width: u32,
        image_height: u32,
        file_paths: Vec<String>,
        source_app: Option<String>,
        source_bundle_id: Option<String>,
        is_screenshot: bool,
        pinned: bool,
        created_at: i64,
        last_copied_at: i64,
        copy_count: i64,
        max_display_chars: usize,
    ) -> Self {
        let display_text = raw_text_prefix.map(|mut s| {
            if total_text_chars > max_display_chars {
                let mut cut: String = s.chars().take(max_display_chars).collect();
                cut.push('…');
                cut
            } else {
                if s.chars().count() > max_display_chars {
                    s = s.chars().take(max_display_chars).collect();
                    s.push('…');
                }
                s
            }
        });
        let files_bytes: u64 = file_paths.iter().map(|p| p.len() as u64).sum();
        let size_bytes = text_bytes + rtf_bytes + html_bytes + (image_bytes as u64) + files_bytes;
        let has_rich = rtf_bytes > 0 || html_bytes > 0;

        let title_lower_cache = build_title(
            kind,
            display_text.as_deref(),
            is_screenshot,
            image_width,
            image_height,
            &file_paths,
        )
        .to_lowercase();
        let search_text_cache = build_search_text(
            kind,
            display_text.as_deref(),
            is_screenshot,
            &file_paths,
            source_app.as_deref(),
        );
        let search_lower_cache = search_text_cache.to_lowercase();
        let search_lower_chars_cache = if search_lower_cache.is_ascii() {
            Vec::new()
        } else {
            search_lower_cache.chars().collect()
        };

        Self {
            id,
            kind,
            display_text,
            text_chars: total_text_chars,
            image_width,
            image_height,
            image_bytes,
            file_paths,
            source_app,
            source_bundle_id,
            is_screenshot,
            pinned,
            created_at,
            last_copied_at,
            copy_count,
            size_bytes,
            has_rich,
            title_lower_cache,
            search_text_cache,
            search_lower_cache,
            search_lower_chars_cache,
        }
    }
}

impl Searchable for CachedItem {
    fn id(&self) -> i64 {
        self.id
    }
    fn pinned(&self) -> bool {
        self.pinned
    }
    fn created_at(&self) -> i64 {
        self.created_at
    }
    fn last_copied_at(&self) -> i64 {
        self.last_copied_at
    }
    fn copy_count(&self) -> i64 {
        self.copy_count
    }
    fn title_lower(&self) -> std::borrow::Cow<'_, str> {
        std::borrow::Cow::Borrowed(&self.title_lower_cache)
    }
    fn search_haystack(&self) -> std::borrow::Cow<'_, str> {
        std::borrow::Cow::Borrowed(&self.search_text_cache)
    }
    fn precomputed_lower(&self) -> Option<(&str, &[char])> {
        Some((&self.search_lower_cache, &self.search_lower_chars_cache))
    }
}

/// 包含完整二进制负载的数据库条目（仅在写回剪贴板或单条读取时按需加载）。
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
    #[allow(dead_code)]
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
    #[allow(dead_code)]
    pub fn size_bytes(&self) -> u64 {
        let mut n = 0u64;
        n += self.text.as_ref().map(|v| v.len() as u64).unwrap_or(0);
        n += self.rtf.as_ref().map(|v| v.len() as u64).unwrap_or(0);
        n += self.html.as_ref().map(|v| v.len() as u64).unwrap_or(0);
        n += self.image_png.as_ref().map(|v| v.len() as u64).unwrap_or(0);
        n += self.file_paths.iter().map(|p| p.len() as u64).sum::<u64>();
        n
    }

    pub fn title(&self) -> String {
        build_title(
            self.kind,
            self.text.as_deref(),
            self.is_screenshot,
            self.image_width,
            self.image_height,
            &self.file_paths,
        )
    }

    pub fn search_text(&self) -> String {
        build_search_text(
            self.kind,
            self.text.as_deref(),
            self.is_screenshot,
            &self.file_paths,
            self.source_app.as_deref(),
        )
    }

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

impl Searchable for Item {
    fn id(&self) -> i64 {
        self.id
    }
    fn pinned(&self) -> bool {
        self.pinned
    }
    fn created_at(&self) -> i64 {
        self.created_at
    }
    fn last_copied_at(&self) -> i64 {
        self.last_copied_at
    }
    fn copy_count(&self) -> i64 {
        self.copy_count
    }
    fn title_lower(&self) -> std::borrow::Cow<'_, str> {
        std::borrow::Cow::Owned(self.title().to_lowercase())
    }
    fn search_haystack(&self) -> std::borrow::Cow<'_, str> {
        std::borrow::Cow::Owned(self.search_text())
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
