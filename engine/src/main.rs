//! Pastey 核心引擎：常驻后台的轻量 Rust 进程，负责剪贴板监听、SQLite 持久化、低延迟检索排序与配置管理。
//!
//! 前端通过标准输入输出上的换行分隔 JSON 与引擎通信。
//! 内存中仅保留轻量条目元数据与预计算检索索引，所有图片/富文本 BLOB 按需从 SQLite 单条读取；
//! AppKit 调用均由 `autoreleasepool` 包裹以避免无 RunLoop 线程的临时对象驻留。

mod clipboard;
mod config;
mod model;
mod search;
mod store;
mod util;

use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
use clipboard::CompiledRules;
use config::Config;
use model::{CachedItem, ItemKind, NewItem};
use objc2::rc::autoreleasepool;
use serde::Serialize;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::io::{self, BufRead, BufWriter, Write};
use std::path::PathBuf;
use std::sync::mpsc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use store::Store;

const MAX_DISPLAY_CHARS: usize = 20_000;
const SCREENSHOT_TIMEOUT: Duration = Duration::from_secs(180);
/// 截图等待期轮询间隔：快速响应系统截图写入。
const SCREENSHOT_POLL_INTERVAL: Duration = Duration::from_millis(50);
/// 活跃窗口期轮询间隔：近期有操作或剪贴板变化时保持高灵敏度。
const ACTIVE_POLL_INTERVAL: Duration = Duration::from_millis(80);
/// 静默后台期轮询间隔：空闲 15 秒后自动退避，大幅降低后台空闲唤醒次数。
const IDLE_POLL_INTERVAL: Duration = Duration::from_millis(250);
const ACTIVE_WINDOW: Duration = Duration::from_secs(15);
const MAX_THUMB_CACHE_ENTRIES: usize = 128;

/// 用于 `PASTEY_DEMO=1` 示例填充与协议测试的 1x1 合法 PNG。
const DEMO_PNG: &[u8] = &[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
    0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0xF0,
    0x1F, 0x00, 0x05, 0x00, 0x01, 0xFF, 0x89, 0x99, 0x3D, 0x1D, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45,
    0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
];

pub fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

#[derive(Serialize)]
struct ItemView<'a> {
    id: i64,
    kind: &'a str,
    text: &'a Option<String>,
    text_chars: usize,
    image_width: u32,
    image_height: u32,
    image_bytes: usize,
    file_paths: &'a [String],
    source_app: &'a Option<String>,
    source_bundle_id: &'a Option<String>,
    is_screenshot: bool,
    pinned: bool,
    created_at: i64,
    last_copied_at: i64,
    copy_count: i64,
    size_bytes: u64,
    has_rich: bool,
}

#[derive(Serialize)]
struct StatePayload<'a> {
    config: &'a Config,
    query: &'a str,
    items: Vec<ItemView<'a>>,
    visible: &'a [i64],
    screenshot_pending: bool,
    config_path: String,
    data_dir: String,
}

struct PollResult {
    screenshot_saved: bool,
}

struct Engine {
    config: Config,
    rules: CompiledRules,
    config_path: PathBuf,
    data_dir: PathBuf,
    store: Store,
    items: Vec<CachedItem>,
    visible: Vec<i64>,
    query: String,
    last_change_count: isize,
    pending_screenshot: Option<Instant>,
    thumb_cache: HashMap<(i64, u32), String>,
    prepared: bool,
}

impl Engine {
    fn new() -> Result<Self, String> {
        let config_path = Config::config_path();
        let data_dir = Config::support_dir();
        let mut config = Config::load(&config_path);
        config.sanitize();
        let rules = CompiledRules::from_config(&config);
        let db_path = Config::db_path();
        let store =
            Store::open(&db_path).map_err(|e| format!("open {}: {e}", db_path.display()))?;
        let last_change_count = autoreleasepool(|_| clipboard::pasteboard_change_count());
        let mut engine = Self {
            config,
            rules,
            config_path,
            data_dir,
            store,
            items: Vec::new(),
            visible: Vec::new(),
            query: String::new(),
            last_change_count,
            pending_screenshot: None,
            thumb_cache: HashMap::new(),
            prepared: false,
        };
        if std::env::var_os("PASTEY_DEMO").is_some() {
            engine.seed_demo_if_empty();
        }
        engine.reload();
        Ok(engine)
    }

    fn reload(&mut self) {
        self.items = self
            .store
            .all_cached(MAX_DISPLAY_CHARS)
            .unwrap_or_else(|e| {
                eprintln!("pastey-engine: failed to load history: {e}");
                Vec::new()
            });
        let valid_ids: HashSet<i64> = self.items.iter().map(|i| i.id).collect();
        self.thumb_cache.retain(|&(id, _), _| valid_ids.contains(&id));
        self.recompute_visible();
    }

    /// 内存增量裁剪未固定条目，使其与 SQLite `trim(max_history_items)` 结果严格一致。
    fn trim_in_memory(&mut self) {
        let max_items = self.config.max_history_items;
        if max_items == 0 {
            return;
        }
        let mut unpinned: Vec<(i64, i64)> = self
            .items
            .iter()
            .filter(|i| !i.pinned)
            .map(|i| (i.last_copied_at, i.id))
            .collect();
        if unpinned.len() <= max_items {
            return;
        }
        unpinned.sort_unstable_by(|a, b| b.0.cmp(&a.0).then_with(|| b.1.cmp(&a.1)));
        let keep_cutoff = unpinned[max_items - 1];
        self.items
            .retain(|i| i.pinned || (i.last_copied_at, i.id) >= keep_cutoff);
        let valid_ids: HashSet<i64> = self.items.iter().map(|i| i.id).collect();
        self.thumb_cache.retain(|&(id, _), _| valid_ids.contains(&id));
    }

    fn apply_upserted_item(&mut self, item: CachedItem) {
        if let Some(slot) = self.items.iter_mut().find(|i| i.id == item.id) {
            *slot = item;
        } else {
            self.items.push(item);
        }
        self.trim_in_memory();
        self.recompute_visible();
    }

    fn recompute_visible(&mut self) {
        let indices = search::visible_indices(
            &self.items,
            &self.query,
            self.config.search_mode,
            self.config.sort_by,
            self.config.pin_to,
        );
        self.visible = indices
            .into_iter()
            .filter_map(|i| self.items.get(i).map(|it| it.id))
            .collect();
    }

    fn state(&self) -> StatePayload<'_> {
        let items = self
            .items
            .iter()
            .map(|item| ItemView {
                id: item.id,
                kind: item.kind.as_str(),
                text: &item.display_text,
                text_chars: item.text_chars,
                image_width: item.image_width,
                image_height: item.image_height,
                image_bytes: item.image_bytes,
                file_paths: &item.file_paths,
                source_app: &item.source_app,
                source_bundle_id: &item.source_bundle_id,
                is_screenshot: item.is_screenshot,
                pinned: item.pinned,
                created_at: item.created_at,
                last_copied_at: item.last_copied_at,
                copy_count: item.copy_count,
                size_bytes: item.size_bytes,
                has_rich: item.has_rich,
            })
            .collect();
        StatePayload {
            config: &self.config,
            query: &self.query,
            items,
            visible: &self.visible,
            screenshot_pending: self
                .pending_screenshot
                .map(|t| t.elapsed() < SCREENSHOT_TIMEOUT)
                .unwrap_or(false),
            config_path: self.config_path.to_string_lossy().into_owned(),
            data_dir: self.data_dir.to_string_lossy().into_owned(),
        }
    }

    fn seed_demo_if_empty(&mut self) {
        if self.store.count().unwrap_or(0) > 0 {
            return;
        }
        let now = now_ms();
        let examples: [(&str, Option<&str>, Option<&str>); 6] = [
            (
                "https://github.com/441712875al/Pastey",
                Some("Safari"),
                Some("com.apple.Safari"),
            ),
            (
                "SELECT id, kind, text FROM items WHERE pinned = 1 ORDER BY last_copied_at DESC;",
                Some("Terminal"),
                Some("com.apple.Terminal"),
            ),
            (
                "Hello from Pastey — a Rust engine with a native SwiftUI front end.",
                Some("Notes"),
                Some("com.apple.Notes"),
            ),
            ("#0A84FF", Some("Figma"), Some("com.figma.Desktop")),
            (
                "会议纪要：下周三上午 10 点评审截图功能与剪贴板搜索。",
                Some("WeChat"),
                Some("com.tencent.xinWeChat"),
            ),
            (
                "Clipboard history item with a pinned flag",
                Some("Xcode"),
                Some("com.apple.dt.Xcode"),
            ),
        ];
        for (i, (text, app, bundle)) in examples.iter().enumerate() {
            let item = NewItem {
                kind: Some(ItemKind::Text),
                text: Some((*text).to_string()),
                source_app: app.map(|s| s.to_string()),
                source_bundle_id: bundle.map(|s| s.to_string()),
                ..Default::default()
            };
            let ts = now - (i as i64) * 95_000;
            let _ = self.store.upsert_cached(&item, ts, 200, MAX_DISPLAY_CHARS);
        }
        let shot = NewItem {
            kind: Some(ItemKind::Image),
            image_png: Some(DEMO_PNG.to_vec()),
            image_width: 2880,
            image_height: 1800,
            is_screenshot: true,
            source_app: Some("Screenshot".into()),
            source_bundle_id: Some("dev.pastey.Pastey".into()),
            ..Default::default()
        };
        let _ = self
            .store
            .upsert_cached(&shot, now - 30_000, 200, MAX_DISPLAY_CHARS);
        if let Ok(items) = self.store.all_cached(MAX_DISPLAY_CHARS) {
            if let Some(it) = items
                .iter()
                .find(|i| i.source_app.as_deref() == Some("Xcode"))
            {
                let _ = self.store.set_pinned(it.id, true);
            }
        }
    }

    fn prepare_for_terminate(&mut self) {
        if self.prepared {
            return;
        }
        self.prepared = true;
        if self.config.clear_history_on_quit {
            let _ = self.store.clear(false);
            if self.config.clear_system_clipboard {
                autoreleasepool(|_| clipboard::clear_system_clipboard());
            }
        }
        let _ = self.config.save(&self.config_path);
    }

    /// 轮询系统剪贴板。前端可见状态发生变化时返回 `Some`。
    fn poll(&mut self) -> Option<PollResult> {
        autoreleasepool(|_| self.poll_inner())
    }

    fn poll_inner(&mut self) -> Option<PollResult> {
        if let Some(started) = self.pending_screenshot {
            if started.elapsed() > SCREENSHOT_TIMEOUT {
                self.pending_screenshot = None;
            }
        }
        let cc = clipboard::pasteboard_change_count();
        if cc == self.last_change_count {
            return None;
        }
        let screenshot_pending = self.pending_screenshot.is_some();
        if !screenshot_pending {
            self.last_change_count = cc;
        }

        if self.config.ignore_events && !screenshot_pending {
            return None;
        }
        if self.config.ignore_only_next_event && !screenshot_pending {
            self.config.ignore_only_next_event = false;
            let _ = self.config.save(&self.config_path);
            return Some(PollResult {
                screenshot_saved: false,
            });
        }

        let Some(new_item) =
            clipboard::read_clipboard(&self.config, &self.rules, screenshot_pending)
        else {
            return None;
        };
        if screenshot_pending && new_item.kind() != ItemKind::Image {
            return None;
        }
        self.last_change_count = cc;
        let now = now_ms();
        match self.store.upsert_cached(
            &new_item,
            now,
            self.config.max_history_items,
            MAX_DISPLAY_CHARS,
        ) {
            Ok(outcome) => {
                if screenshot_pending {
                    self.pending_screenshot = None;
                }
                self.apply_upserted_item(outcome.into_item());
                Some(PollResult {
                    screenshot_saved: screenshot_pending,
                })
            }
            Err(e) => {
                eprintln!("pastey-engine: failed to store clipboard item: {e}");
                None
            }
        }
    }

    fn poll_interval(&self, last_activity: Instant) -> Duration {
        if self.pending_screenshot.is_some() {
            SCREENSHOT_POLL_INTERVAL
        } else if last_activity.elapsed() < ACTIVE_WINDOW {
            ACTIVE_POLL_INTERVAL
        } else {
            IDLE_POLL_INTERVAL
        }
    }

    fn err(msg: &str) -> Value {
        json!({"ok": false, "error": msg})
    }

    fn ok_state(&self) -> Value {
        json!({"ok": true, "state": self.state()})
    }

    /// 处理单行前端命令，返回 `(响应 JSON, 是否退出)`。
    fn handle(&mut self, line: &str) -> (Value, bool) {
        let value: Value = match serde_json::from_str(line) {
            Ok(v) => v,
            Err(e) => return (Self::err(&format!("invalid json: {e}")), false),
        };
        let cmd = value.get("cmd").and_then(Value::as_str).unwrap_or("");
        match cmd {
            "get_state" => {
                let _ = self.poll();
                (self.ok_state(), false)
            }
            "poll_now" => {
                if let Some(res) = self.poll() {
                    (
                        json!({
                            "ok": true,
                            "changed": true,
                            "screenshot_saved": res.screenshot_saved,
                            "state": self.state()
                        }),
                        false,
                    )
                } else {
                    (json!({"ok": true, "changed": false}), false)
                }
            }
            "set_query" => {
                self.query = value
                    .get("query")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string();
                let fast = value.get("fast").and_then(Value::as_bool).unwrap_or(false);
                self.recompute_visible();
                if fast {
                    (
                        json!({
                            "ok": true,
                            "query": self.query,
                            "visible": self.visible,
                        }),
                        false,
                    )
                } else {
                    (self.ok_state(), false)
                }
            }
            "copy" => {
                let Some(id) = value.get("id").and_then(Value::as_i64) else {
                    return (Self::err("missing id"), false);
                };
                let plain = value.get("plain").and_then(Value::as_bool).unwrap_or(false);
                let Some(full_item) = self.store.get(id).ok().flatten() else {
                    return (Self::err("item not found"), false);
                };
                let cc = autoreleasepool(|_| clipboard::write_item(&full_item, plain));
                self.last_change_count = cc;
                let now = now_ms();
                let _ = self.store.mark_used(id, now);
                if let Some(cached) = self.items.iter_mut().find(|i| i.id == id) {
                    cached.last_copied_at = now;
                    cached.copy_count += 1;
                }
                self.recompute_visible();
                (self.ok_state(), false)
            }
            "pin" => {
                let Some(id) = value.get("id").and_then(Value::as_i64) else {
                    return (Self::err("missing id"), false);
                };
                let Some(pinned) = value.get("pinned").and_then(Value::as_bool) else {
                    return (Self::err("missing pinned"), false);
                };
                if let Err(e) = self.store.set_pinned(id, pinned) {
                    return (Self::err(&format!("pin failed: {e}")), false);
                }
                if let Some(cached) = self.items.iter_mut().find(|i| i.id == id) {
                    cached.pinned = pinned;
                }
                self.recompute_visible();
                (self.ok_state(), false)
            }
            "delete" => {
                let Some(id) = value.get("id").and_then(Value::as_i64) else {
                    return (Self::err("missing id"), false);
                };
                if let Err(e) = self.store.delete(id) {
                    return (Self::err(&format!("delete failed: {e}")), false);
                }
                self.items.retain(|i| i.id != id);
                self.visible.retain(|&v| v != id);
                self.thumb_cache.retain(|&(k, _), _| k != id);
                (self.ok_state(), false)
            }
            "clear" => {
                let include_pinned = value
                    .get("include_pinned")
                    .and_then(Value::as_bool)
                    .unwrap_or(false);
                if include_pinned && self.config.clear_system_clipboard {
                    autoreleasepool(|_| {
                        clipboard::clear_system_clipboard();
                        self.last_change_count = clipboard::pasteboard_change_count();
                    });
                }
                if let Err(e) = self.store.clear(include_pinned) {
                    return (Self::err(&format!("clear failed: {e}")), false);
                }
                if include_pinned {
                    self.items.clear();
                    self.visible.clear();
                    self.thumb_cache.clear();
                } else {
                    self.items.retain(|i| i.pinned);
                    let valid_ids: HashSet<i64> = self.items.iter().map(|i| i.id).collect();
                    self.visible.retain(|v| valid_ids.contains(v));
                    self.thumb_cache.retain(|&(k, _), _| valid_ids.contains(&k));
                }
                (self.ok_state(), false)
            }
            "update_config" => {
                let Some(cfg_value) = value.get("config") else {
                    return (Self::err("missing config"), false);
                };
                let mut cfg: Config = match serde_json::from_value(cfg_value.clone()) {
                    Ok(c) => c,
                    Err(e) => return (Self::err(&format!("invalid config: {e}")), false),
                };
                cfg.sanitize();
                if let Err(e) = cfg.save(&self.config_path) {
                    return (Self::err(&format!("save config failed: {e}")), false);
                }
                let max_reduced = cfg.max_history_items > 0
                    && (self.config.max_history_items == 0
                        || cfg.max_history_items < self.config.max_history_items);
                self.rules = CompiledRules::from_config(&cfg);
                self.config = cfg;
                if max_reduced {
                    if let Err(e) = self.store.trim(self.config.max_history_items) {
                        eprintln!("pastey-engine: trim failed: {e}");
                    }
                    self.trim_in_memory();
                }
                self.recompute_visible();
                (self.ok_state(), false)
            }
            "get_image" => {
                let Some(id) = value.get("id").and_then(Value::as_i64) else {
                    return (Self::err("missing id"), false);
                };
                let max_px = value
                    .get("max_px")
                    .and_then(Value::as_u64)
                    .unwrap_or(0)
                    .min(2048) as u32;
                if max_px > 0 {
                    if let Some(cached_b64) = self.thumb_cache.get(&(id, max_px)) {
                        return (
                            json!({"ok": true, "png": cached_b64, "id": id, "thumb": true}),
                            false,
                        );
                    }
                }
                let Some(png) = self.store.get_image_png(id).ok().flatten() else {
                    return (Self::err("item has no image"), false);
                };
                if max_px > 0 {
                    let b64 = autoreleasepool(|_| {
                        clipboard::thumbnail_png_from_png(&png, max_px)
                            .map(|thumb| B64.encode(&thumb))
                            .unwrap_or_else(|| B64.encode(&png))
                    });
                    if self.thumb_cache.len() >= MAX_THUMB_CACHE_ENTRIES {
                        self.thumb_cache.clear();
                    }
                    self.thumb_cache.insert((id, max_px), b64.clone());
                    (json!({"ok": true, "png": b64, "id": id, "thumb": true}), false)
                } else {
                    (json!({"ok": true, "png": B64.encode(&png), "id": id}), false)
                }
            }
            "arm_screenshot" => {
                self.pending_screenshot = Some(Instant::now());
                (self.ok_state(), false)
            }
            "cancel_screenshot" => {
                self.pending_screenshot = None;
                (self.ok_state(), false)
            }
            "shutdown" => {
                self.prepare_for_terminate();
                (json!({"ok": true}), true)
            }
            other => (Self::err(&format!("unknown command: {other}")), false),
        }
    }
}

fn write_line(out: &mut impl Write, value: &Value) {
    if writeln!(out, "{value}").is_err() {
        return;
    }
    let _ = out.flush();
}

fn main() {
    let mut engine = match Engine::new() {
        Ok(e) => e,
        Err(err) => {
            eprintln!("pastey-engine: failed to start: {err}");
            std::process::exit(1);
        }
    };

    let (tx, rx) = mpsc::channel::<String>();
    std::thread::spawn(move || {
        let stdin = io::stdin();
        for line in stdin.lock().lines() {
            match line {
                Ok(l) => {
                    if tx.send(l).is_err() {
                        break;
                    }
                }
                Err(_) => break,
            }
        }
    });

    let stdout = io::stdout();
    let mut out = BufWriter::new(stdout.lock());
    write_line(
        &mut out,
        &json!({"event": "ready", "state": engine.state()}),
    );

    let mut last_poll = Instant::now();
    let mut last_activity = Instant::now();

    loop {
        let interval = engine.poll_interval(last_activity);
        let wait = interval.saturating_sub(last_poll.elapsed());

        match rx.recv_timeout(wait) {
            Ok(first_line) => {
                last_activity = Instant::now();
                let mut should_exit = false;
                // 连续排空通道中已到达的所有命令，确保快速输入时零排队等待。
                for line in std::iter::once(first_line).chain(rx.try_iter()) {
                    if line.trim().is_empty() {
                        continue;
                    }
                    let (response, exit) = engine.handle(&line);
                    write_line(&mut out, &response);
                    if exit {
                        should_exit = true;
                        break;
                    }
                }
                if should_exit {
                    break;
                }
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => {
                engine.prepare_for_terminate();
                break;
            }
        }

        let interval = engine.poll_interval(last_activity);
        if last_poll.elapsed() >= interval {
            last_poll = Instant::now();
            if let Some(result) = engine.poll() {
                last_activity = Instant::now();
                write_line(
                    &mut out,
                    &json!({"event": "state", "state": engine.state()}),
                );
                if result.screenshot_saved {
                    write_line(&mut out, &json!({"event": "screenshot_saved"}));
                }
            }
        }
    }
}
