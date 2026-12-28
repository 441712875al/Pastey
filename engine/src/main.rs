//! Pastey engine: a headless Rust process that owns clipboard monitoring,
//! SQLite history, search/sorting, de-duplication and configuration.
//!
//! The SwiftUI frontend talks to this process over newline-delimited JSON on
//! stdin/stdout:
//!   frontend -> engine: {"cmd":"...", ...}
//!   engine -> frontend: {"ok":true,"state":{...}} or {"event":"state","state":{...}}
//!
//! All AppKit work stays on the engine's main thread; a tiny reader thread
//! only splits stdin into lines and forwards them over a channel.

mod clipboard;
mod config;
mod model;
mod search;
mod store;
mod util;

use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
use config::Config;
use model::{Item, ItemKind, NewItem};
use serde::Serialize;
use serde_json::{json, Value};
use std::io::{self, BufRead, BufWriter, Write};
use std::path::PathBuf;
use std::sync::mpsc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use store::Store;

const MAX_DISPLAY_CHARS: usize = 20_000;
const SCREENSHOT_TIMEOUT: Duration = Duration::from_secs(180);
const CLIPBOARD_POLL_INTERVAL: Duration = Duration::from_millis(60);

/// Valid 1x1 PNG for `PASTEY_DEMO=1` seeding and protocol tests.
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
    text: Option<String>,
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
    visible: Vec<i64>,
    screenshot_pending: bool,
    config_path: String,
    data_dir: String,
}

struct PollResult {
    screenshot_saved: bool,
}

struct Engine {
    config: Config,
    config_path: PathBuf,
    data_dir: PathBuf,
    store: Store,
    items: Vec<Item>,
    visible: Vec<i64>,
    query: String,
    last_change_count: isize,
    pending_screenshot: Option<Instant>,
    prepared: bool,
}

impl Engine {
    fn new() -> Result<Self, String> {
        let config_path = Config::config_path();
        let data_dir = Config::support_dir();
        let mut config = Config::load(&config_path);
        config.sanitize();
        let db_path = Config::db_path();
        let store =
            Store::open(&db_path).map_err(|e| format!("open {}: {e}", db_path.display()))?;
        let mut engine = Self {
            config,
            config_path,
            data_dir,
            store,
            items: Vec::new(),
            visible: Vec::new(),
            query: String::new(),
            last_change_count: clipboard::pasteboard_change_count(),
            pending_screenshot: None,
            prepared: false,
        };
        if std::env::var_os("PASTEY_DEMO").is_some() {
            engine.seed_demo_if_empty();
        }
        engine.reload();
        Ok(engine)
    }

    fn reload(&mut self) {
        self.items = self.store.all().unwrap_or_else(|e| {
            eprintln!("pastey-engine: failed to load history: {e}");
            Vec::new()
        });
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

    fn bounded_text(&self, item: &Item) -> (Option<String>, usize) {
        let Some(text) = item.text.as_deref() else {
            return (None, 0);
        };
        let chars = text.chars().count();
        if chars <= MAX_DISPLAY_CHARS {
            (Some(text.to_string()), chars)
        } else {
            let mut cut: String = text.chars().take(MAX_DISPLAY_CHARS).collect();
            cut.push('…');
            (Some(cut), chars)
        }
    }

    fn state(&self) -> StatePayload<'_> {
        let items = self
            .items
            .iter()
            .map(|item| {
                let (text, text_chars) = self.bounded_text(item);
                ItemView {
                    id: item.id,
                    kind: item.kind.as_str(),
                    text,
                    text_chars,
                    image_width: item.image_width,
                    image_height: item.image_height,
                    image_bytes: item.image_png.as_ref().map(|v| v.len()).unwrap_or(0),
                    file_paths: &item.file_paths,
                    source_app: &item.source_app,
                    source_bundle_id: &item.source_bundle_id,
                    is_screenshot: item.is_screenshot,
                    pinned: item.pinned,
                    created_at: item.created_at,
                    last_copied_at: item.last_copied_at,
                    copy_count: item.copy_count,
                    size_bytes: item.size_bytes(),
                    has_rich: item.rtf.is_some() || item.html.is_some(),
                }
            })
            .collect();
        StatePayload {
            config: &self.config,
            query: &self.query,
            items,
            visible: self.visible.clone(),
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
            let _ = self.store.upsert(&item, ts, 200);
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
        let _ = self.store.upsert(&shot, now - 30_000, 200);
        if let Ok(items) = self.store.all() {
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
                clipboard::clear_system_clipboard();
            }
        }
        let _ = self.config.save(&self.config_path);
    }

    /// Poll the pasteboard. Returns Some when frontend-visible state changed.
    fn poll(&mut self) -> Option<PollResult> {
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

        // Pausing suppresses incidental copies, but an explicit screenshot
        // action still goes through.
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

        let Some(new_item) = clipboard::read_clipboard(&self.config, screenshot_pending) else {
            return None;
        };
        if screenshot_pending && new_item.kind() != ItemKind::Image {
            return None;
        }
        // A poll can see clearContents before the image is published. Keep
        // watching that change count until a screenshot image is readable.
        self.last_change_count = cc;
        let now = now_ms();
        match self
            .store
            .upsert(&new_item, now, self.config.max_history_items)
        {
            Ok(_) => {
                if screenshot_pending {
                    self.pending_screenshot = None;
                }
                self.reload();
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

    fn err(msg: &str) -> Value {
        json!({"ok": false, "error": msg})
    }

    fn ok_state(&self) -> Value {
        json!({"ok": true, "state": self.state()})
    }

    /// Handle one command line. Returns (response, should_exit).
    fn handle(&mut self, line: &str) -> (Value, bool) {
        let value: Value = match serde_json::from_str(line) {
            Ok(v) => v,
            Err(e) => return (Self::err(&format!("invalid json: {e}")), false),
        };
        let cmd = value.get("cmd").and_then(Value::as_str).unwrap_or("");
        match cmd {
            "get_state" => (self.ok_state(), false),
            "set_query" => {
                self.query = value
                    .get("query")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string();
                self.recompute_visible();
                (self.ok_state(), false)
            }
            "copy" => {
                let Some(id) = value.get("id").and_then(Value::as_i64) else {
                    return (Self::err("missing id"), false);
                };
                let plain = value.get("plain").and_then(Value::as_bool).unwrap_or(false);
                let Some(item) = self.items.iter().find(|i| i.id == id).cloned() else {
                    return (Self::err("item not found"), false);
                };
                let cc = clipboard::write_item(&item, plain);
                self.last_change_count = cc;
                let _ = self.store.mark_used(id, now_ms());
                self.reload();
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
                self.reload();
                (self.ok_state(), false)
            }
            "delete" => {
                let Some(id) = value.get("id").and_then(Value::as_i64) else {
                    return (Self::err("missing id"), false);
                };
                if let Err(e) = self.store.delete(id) {
                    return (Self::err(&format!("delete failed: {e}")), false);
                }
                self.reload();
                (self.ok_state(), false)
            }
            "clear" => {
                let include_pinned = value
                    .get("include_pinned")
                    .and_then(Value::as_bool)
                    .unwrap_or(false);
                if include_pinned && self.config.clear_system_clipboard {
                    clipboard::clear_system_clipboard();
                    self.last_change_count = clipboard::pasteboard_change_count();
                }
                if let Err(e) = self.store.clear(include_pinned) {
                    return (Self::err(&format!("clear failed: {e}")), false);
                }
                self.reload();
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
                self.config = cfg;
                if let Err(e) = self.store.trim(self.config.max_history_items) {
                    eprintln!("pastey-engine: trim failed: {e}");
                }
                self.reload();
                (self.ok_state(), false)
            }
            "get_image" => {
                let Some(id) = value.get("id").and_then(Value::as_i64) else {
                    return (Self::err("missing id"), false);
                };
                let Some(item) = self.items.iter().find(|i| i.id == id) else {
                    return (Self::err("item not found"), false);
                };
                match &item.image_png {
                    Some(png) => (json!({"ok": true, "png": B64.encode(png), "id": id}), false),
                    None => (Self::err("item has no image"), false),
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
    loop {
        match rx.recv_timeout(Duration::from_millis(20)) {
            Ok(line) => {
                if line.trim().is_empty() {
                    continue;
                }
                let (response, exit) = engine.handle(&line);
                write_line(&mut out, &response);
                if exit {
                    break;
                }
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => {
                engine.prepare_for_terminate();
                break;
            }
        }

        if last_poll.elapsed() >= CLIPBOARD_POLL_INTERVAL {
            last_poll = Instant::now();
            if let Some(result) = engine.poll() {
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
