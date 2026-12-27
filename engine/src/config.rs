//! Persistent user preferences.
//!
//! Maccy stores its settings in `UserDefaults` under `org.p0deje.Maccy`
//! (see `docs/REVERSE_ENGINEERING.md`). Pastey keeps the same concepts in a
//! readable JSON file under Application Support so they can be edited by hand
//! as well as from the in-app Settings panel.

use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Path, PathBuf};

pub const SUPPORT_SUBDIR: &str = "Pastey";
pub const CONFIG_FILE: &str = "config.json";
pub const DB_FILE: &str = "Pastey.sqlite";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SortBy {
    LastCopied,
    FirstCopied,
    Copies,
    Title,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SearchMode {
    Fuzzy,
    Exact,
    Regex,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PopupAt {
    Cursor,
    ScreenCenter,
    MenuIcon,
    LastPosition,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PinTo {
    Top,
    Bottom,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SearchVisibility {
    Always,
    DuringSearch,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Language {
    Auto,
    En,
    Zh,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CaptureMode {
    Region,
    Window,
    FullScreen,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ScreenshotAction {
    Edit,
    Copy,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Appearance {
    System,
    Light,
    Dark,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WindowMaterial {
    Glass,
    Solid,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MenuIcon {
    Pastey,
    Clipboard,
    Camera,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Config {
    // Storage
    pub max_history_items: usize,
    pub sort_by: SortBy,
    pub save_text: bool,
    pub save_images: bool,
    pub save_files: bool,

    // Search / behaviour
    pub search_mode: SearchMode,
    pub paste_automatically: bool,
    pub open_hotkey: String,
    pub screenshot_hotkey: String,
    pub screenshot_mode: CaptureMode,
    pub screenshot_action: ScreenshotAction,

    // Appearance
    pub appearance: Appearance,
    pub window_material: WindowMaterial,
    pub menu_icon: MenuIcon,
    pub show_footer: bool,
    pub search_visibility: SearchVisibility,
    pub show_title_before_search_field: bool,
    pub show_application_icons: bool,
    pub show_special_symbols: bool,
    pub show_hex_color_swatch: bool,
    pub show_recent_copy_in_menu_bar: bool,
    pub pin_to: PinTo,
    pub popup_at: PopupAt,
    /// Maximum thumbnail height in the history list (24–44 px; row is 50 px).
    pub image_height: f64,
    pub play_sound: bool,
    pub language: Language,

    // Ignore rules
    pub ignore_events: bool,
    pub ignore_only_next_event: bool,
    pub ignored_pasteboard_types: Vec<String>,
    pub ignored_apps: Vec<String>,
    pub ignore_all_apps_except_listed: bool,
    pub ignored_regexps: Vec<String>,

    // Advanced
    pub clear_history_on_quit: bool,
    pub clear_system_clipboard: bool,
    pub launch_at_login: bool,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            max_history_items: 200,
            sort_by: SortBy::LastCopied,
            save_text: true,
            save_images: true,
            save_files: true,
            search_mode: SearchMode::Fuzzy,
            paste_automatically: true,
            open_hotkey: "shift+cmd+c".into(),
            screenshot_hotkey: "ctrl+shift+cmd+s".into(),
            screenshot_mode: CaptureMode::Region,
            screenshot_action: ScreenshotAction::Edit,
            appearance: Appearance::System,
            window_material: WindowMaterial::Glass,
            menu_icon: MenuIcon::Pastey,
            show_footer: true,
            search_visibility: SearchVisibility::Always,
            show_title_before_search_field: true,
            show_application_icons: true,
            show_special_symbols: false,
            show_hex_color_swatch: true,
            show_recent_copy_in_menu_bar: false,
            pin_to: PinTo::Top,
            popup_at: PopupAt::Cursor,
            image_height: 40.0,
            play_sound: false,
            language: Language::Auto,
            ignore_events: false,
            ignore_only_next_event: false,
            ignored_pasteboard_types: default_ignored_types(),
            ignored_apps: Vec::new(),
            ignore_all_apps_except_listed: false,
            ignored_regexps: Vec::new(),
            clear_history_on_quit: false,
            clear_system_clipboard: true,
            launch_at_login: false,
        }
    }
}

/// Mirrors Maccy's documented default ignore list (README "Ignore Custom Copy
/// Types" plus the three `org.nspasteboard` markers).
pub fn default_ignored_types() -> Vec<String> {
    [
        "org.nspasteboard.TransientType",
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
        "com.typeit4me.clipping",
        "de.petermaurer.TransientPasteboardType",
        "Pasteboard generator type",
        "net.antelle.keeweb",
    ]
    .iter()
    .map(|s| s.to_string())
    .collect()
}

impl Config {
    pub fn load(path: &Path) -> Self {
        match fs::read_to_string(path) {
            Ok(raw) => match serde_json::from_str::<Config>(&raw) {
                Ok(mut cfg) => {
                    cfg.sanitize();
                    cfg
                }
                Err(err) => {
                    eprintln!(
                        "pastey: invalid config at {}: {err}; using defaults",
                        path.display()
                    );
                    Self::default()
                }
            },
            Err(_) => Self::default(),
        }
    }

    pub fn save(&self, path: &Path) -> std::io::Result<()> {
        if let Some(dir) = path.parent() {
            fs::create_dir_all(dir)?;
        }
        let json = serde_json::to_string_pretty(self)
            .map_err(|e| std::io::Error::new(std::io::ErrorKind::Other, e))?;
        let tmp = path.with_extension("json.tmp");
        fs::write(&tmp, json)?;
        fs::rename(tmp, path)
    }

    pub fn sanitize(&mut self) {
        if !self.image_height.is_finite() {
            self.image_height = 40.0;
        }
        self.image_height = self.image_height.clamp(24.0, 44.0);
    }

    pub fn support_dir() -> PathBuf {
        // PASTEY_DATA_DIR isolates tests/dev runs from the real history.
        if let Some(dir) = std::env::var_os("PASTEY_DATA_DIR") {
            if !dir.is_empty() {
                return PathBuf::from(dir);
            }
        }
        let home = std::env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("."));
        home.join("Library")
            .join("Application Support")
            .join(SUPPORT_SUBDIR)
    }

    pub fn config_path() -> PathBuf {
        Self::support_dir().join(CONFIG_FILE)
    }

    pub fn db_path() -> PathBuf {
        Self::support_dir().join(DB_FILE)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_match_maccy_concepts() {
        let c = Config::default();
        assert_eq!(c.max_history_items, 200);
        assert_eq!(c.search_mode, SearchMode::Fuzzy);
        assert_eq!(c.sort_by, SortBy::LastCopied);
        assert!(c.save_text && c.save_images && c.save_files);
        assert!(c
            .ignored_pasteboard_types
            .iter()
            .any(|t| t == "org.nspasteboard.ConcealedType"));
    }

    #[test]
    fn partial_json_uses_defaults() {
        let c: Config = serde_json::from_str(r#"{"max_history_items": 50}"#).unwrap();
        let c = Config {
            max_history_items: 50,
            ..c
        };
        let mut c = c;
        c.sanitize();
        assert_eq!(c.max_history_items, 50);
        assert_eq!(c.image_height, 40.0);
        assert_eq!(c.screenshot_mode, CaptureMode::Region);
        assert_eq!(c.screenshot_action, ScreenshotAction::Edit);
        assert_eq!(c.appearance, Appearance::System);
        assert_eq!(c.window_material, WindowMaterial::Glass);
        assert_eq!(c.menu_icon, MenuIcon::Pastey);
    }

    #[test]
    fn roundtrip_file() {
        let dir = std::env::temp_dir().join(format!("pastey-test-{}", std::process::id()));
        let path = dir.join("config.json");
        let mut c = Config {
            max_history_items: 12,
            search_mode: SearchMode::Regex,
            ..Default::default()
        };
        c.ignored_regexps.push("^secret".into());
        c.save(&path).unwrap();
        let loaded = Config::load(&path);
        assert_eq!(loaded.max_history_items, 12);
        assert_eq!(loaded.search_mode, SearchMode::Regex);
        assert_eq!(loaded.ignored_regexps, vec!["^secret".to_string()]);
        let _ = fs::remove_dir_all(dir);
    }
}
