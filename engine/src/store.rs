//! SQLite-backed clipboard history.
//!
//! Maccy 2.8 uses SwiftData with a `Storage.sqlite` store (see the embedded
//! `Storage.sqlite` string and SwiftData linkage in `docs/REVERSE_ENGINEERING.md`).
//! Pastey keeps the same model — history items with multiple typed contents —
//! in a small explicit SQLite schema.

use crate::model::{Item, ItemKind, NewItem};
use rusqlite::{params, Connection, OptionalExtension, Row};
use std::path::Path;

#[allow(dead_code)]
#[derive(Debug)]
pub enum UpsertOutcome {
    Inserted(Item),
    Updated(Item),
}

#[allow(dead_code)]
impl UpsertOutcome {
    pub fn item(&self) -> &Item {
        match self {
            UpsertOutcome::Inserted(i) | UpsertOutcome::Updated(i) => i,
        }
    }
}

pub struct Store {
    conn: Connection,
}

impl Store {
    pub fn open(path: &Path) -> rusqlite::Result<Self> {
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let conn = Connection::open(path)?;
        let _ = conn.pragma_update(None, "journal_mode", "WAL");
        let _ = conn.pragma_update(None, "synchronous", "NORMAL");
        let store = Self { conn };
        store.migrate()?;
        Ok(store)
    }

    #[cfg(test)]
    pub fn open_in_memory() -> rusqlite::Result<Self> {
        let store = Self {
            conn: Connection::open_in_memory()?,
        };
        store.migrate()?;
        Ok(store)
    }

    fn migrate(&self) -> rusqlite::Result<()> {
        self.conn.execute_batch(
            r#"
            CREATE TABLE IF NOT EXISTS items (
                id                INTEGER PRIMARY KEY AUTOINCREMENT,
                kind              TEXT NOT NULL,
                text              TEXT,
                rtf               BLOB,
                html              BLOB,
                image_png         BLOB,
                image_width       INTEGER NOT NULL DEFAULT 0,
                image_height      INTEGER NOT NULL DEFAULT 0,
                file_paths        TEXT NOT NULL DEFAULT '[]',
                source_app        TEXT,
                source_bundle_id  TEXT,
                is_screenshot     INTEGER NOT NULL DEFAULT 0,
                pinned            INTEGER NOT NULL DEFAULT 0,
                created_at        INTEGER NOT NULL,
                last_copied_at    INTEGER NOT NULL,
                copy_count        INTEGER NOT NULL DEFAULT 1,
                content_hash      TEXT NOT NULL UNIQUE
            );
            CREATE INDEX IF NOT EXISTS idx_items_last_copied
                ON items(last_copied_at DESC);
            CREATE INDEX IF NOT EXISTS idx_items_pinned
                ON items(pinned);
            "#,
        )
    }

    fn row_to_item(row: &Row<'_>) -> rusqlite::Result<Item> {
        let kind: String = row.get("kind")?;
        let file_paths_json: String = row.get("file_paths")?;
        let file_paths: Vec<String> = serde_json::from_str(&file_paths_json).unwrap_or_default();
        Ok(Item {
            id: row.get("id")?,
            kind: ItemKind::parse(&kind),
            text: row.get("text")?,
            rtf: row.get("rtf")?,
            html: row.get("html")?,
            image_png: row.get("image_png")?,
            image_width: row.get::<_, i64>("image_width")? as u32,
            image_height: row.get::<_, i64>("image_height")? as u32,
            file_paths,
            source_app: row.get("source_app")?,
            source_bundle_id: row.get("source_bundle_id")?,
            is_screenshot: row.get::<_, i64>("is_screenshot")? != 0,
            pinned: row.get::<_, i64>("pinned")? != 0,
            created_at: row.get("created_at")?,
            last_copied_at: row.get("last_copied_at")?,
            copy_count: row.get("copy_count")?,
            content_hash: row.get("content_hash")?,
        })
    }

    pub fn all(&self) -> rusqlite::Result<Vec<Item>> {
        let mut stmt = self.conn.prepare(
            "SELECT id, kind, text, rtf, html, image_png, image_width, image_height,
                    file_paths, source_app, source_bundle_id, is_screenshot, pinned,
                    created_at, last_copied_at, copy_count, content_hash
             FROM items",
        )?;
        let rows = stmt.query_map([], Self::row_to_item)?;
        rows.collect()
    }

    pub fn get(&self, id: i64) -> rusqlite::Result<Option<Item>> {
        self.conn
            .query_row(
                "SELECT id, kind, text, rtf, html, image_png, image_width, image_height,
                        file_paths, source_app, source_bundle_id, is_screenshot, pinned,
                        created_at, last_copied_at, copy_count, content_hash
                 FROM items WHERE id = ?1",
                params![id],
                Self::row_to_item,
            )
            .optional()
    }

    /// Insert a new clipboard snapshot or bump an existing identical one.
    /// Existing pinned state and first-copy time are preserved.
    pub fn upsert(
        &mut self,
        item: &NewItem,
        now_ms: i64,
        max_items: usize,
    ) -> rusqlite::Result<UpsertOutcome> {
        let hash = item.content_hash();
        let kind = item.kind().as_str();
        let files_json = serde_json::to_string(&item.file_paths).unwrap_or_else(|_| "[]".into());
        let tx = self.conn.transaction()?;
        let existing: Option<i64> = tx
            .query_row(
                "SELECT id FROM items WHERE content_hash = ?1",
                params![hash],
                |r| r.get(0),
            )
            .optional()?;

        let (id, inserted) = if let Some(id) = existing {
            tx.execute(
                "UPDATE items SET
                    last_copied_at = ?1,
                    copy_count = copy_count + 1,
                    source_app = COALESCE(?2, source_app),
                    source_bundle_id = COALESCE(?3, source_bundle_id),
                    is_screenshot = MAX(is_screenshot, ?4)
                 WHERE id = ?5",
                params![
                    now_ms,
                    item.source_app,
                    item.source_bundle_id,
                    item.is_screenshot as i64,
                    id
                ],
            )?;
            (id, false)
        } else {
            tx.execute(
                "INSERT INTO items (
                    kind, text, rtf, html, image_png, image_width, image_height,
                    file_paths, source_app, source_bundle_id, is_screenshot, pinned,
                    created_at, last_copied_at, copy_count, content_hash
                 ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, 0, ?12, ?12, 1, ?13)",
                params![
                    kind,
                    item.text,
                    item.rtf,
                    item.html,
                    item.image_png,
                    item.image_width as i64,
                    item.image_height as i64,
                    files_json,
                    item.source_app,
                    item.source_bundle_id,
                    item.is_screenshot as i64,
                    now_ms,
                    hash,
                ],
            )?;
            (tx.last_insert_rowid(), true)
        };

        if max_items > 0 {
            tx.execute(
                "DELETE FROM items
                 WHERE pinned = 0 AND id NOT IN (
                     SELECT id FROM items WHERE pinned = 0
                     ORDER BY last_copied_at DESC, id DESC LIMIT ?1
                 )",
                params![max_items as i64],
            )?;
        }
        tx.commit()?;

        let saved = self.get(id)?.expect("row just written");
        Ok(if inserted {
            UpsertOutcome::Inserted(saved)
        } else {
            UpsertOutcome::Updated(saved)
        })
    }

    /// Trim unpinned items to at most `max_items` (0 = unlimited).
    pub fn trim(&self, max_items: usize) -> rusqlite::Result<()> {
        if max_items == 0 {
            return Ok(());
        }
        self.conn.execute(
            "DELETE FROM items
             WHERE pinned = 0 AND id NOT IN (
                 SELECT id FROM items WHERE pinned = 0
                 ORDER BY last_copied_at DESC, id DESC LIMIT ?1
             )",
            params![max_items as i64],
        )?;
        Ok(())
    }

    pub fn set_pinned(&self, id: i64, pinned: bool) -> rusqlite::Result<()> {
        self.conn.execute(
            "UPDATE items SET pinned = ?1 WHERE id = ?2",
            params![pinned as i64, id],
        )?;
        Ok(())
    }

    /// Selecting an item from history promotes it to the top and increments
    /// its copy count, matching the "sort by last copy" behaviour.
    pub fn mark_used(&self, id: i64, now_ms: i64) -> rusqlite::Result<()> {
        self.conn.execute(
            "UPDATE items SET last_copied_at = ?1, copy_count = copy_count + 1 WHERE id = ?2",
            params![now_ms, id],
        )?;
        Ok(())
    }

    pub fn delete(&self, id: i64) -> rusqlite::Result<bool> {
        Ok(self
            .conn
            .execute("DELETE FROM items WHERE id = ?1", params![id])?
            > 0)
    }

    /// Delete unpinned items, or everything when `include_pinned` is true.
    pub fn clear(&self, include_pinned: bool) -> rusqlite::Result<usize> {
        if include_pinned {
            self.conn.execute("DELETE FROM items", [])
        } else {
            self.conn.execute("DELETE FROM items WHERE pinned = 0", [])
        }
    }

    pub fn count(&self) -> rusqlite::Result<i64> {
        self.conn
            .query_row("SELECT COUNT(*) FROM items", [], |r| r.get(0))
    }

    #[allow(dead_code)]
    pub fn total_storage_bytes(&self) -> rusqlite::Result<u64> {
        let total: i64 = self.conn.query_row(
            "SELECT COALESCE(SUM(
                COALESCE(LENGTH(text), 0) + COALESCE(LENGTH(rtf), 0) +
                COALESCE(LENGTH(html), 0) + COALESCE(LENGTH(image_png), 0) +
                LENGTH(file_paths)
             ), 0) FROM items",
            [],
            |r| r.get(0),
        )?;
        Ok(total.max(0) as u64)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text(s: &str) -> NewItem {
        NewItem {
            kind: Some(ItemKind::Text),
            text: Some(s.into()),
            source_app: Some("Notes".into()),
            ..Default::default()
        }
    }

    #[test]
    fn insert_dedup_bump_and_pin() {
        let mut store = Store::open_in_memory().unwrap();
        let a = store.upsert(&text("hello"), 100, 200).unwrap();
        assert!(matches!(a, UpsertOutcome::Inserted(_)));
        let id = a.item().id;
        store.set_pinned(id, true).unwrap();
        let b = store.upsert(&text("hello"), 200, 200).unwrap();
        assert!(matches!(b, UpsertOutcome::Updated(_)));
        assert_eq!(b.item().id, id);
        assert_eq!(b.item().copy_count, 2);
        assert_eq!(b.item().created_at, 100);
        assert_eq!(b.item().last_copied_at, 200);
        assert!(b.item().pinned);
        assert_eq!(store.count().unwrap(), 1);
    }

    #[test]
    fn trims_unpinned_only() {
        let mut store = Store::open_in_memory().unwrap();
        let pinned = store.upsert(&text("pinned"), 1, 2).unwrap().item().id;
        store.set_pinned(pinned, true).unwrap();
        for i in 0..5 {
            store
                .upsert(&text(&format!("item {i}")), 10 + i, 2)
                .unwrap();
        }
        assert_eq!(store.count().unwrap(), 3);
        let items = store.all().unwrap();
        assert!(items.iter().any(|i| i.pinned));
    }

    #[test]
    fn clear_and_mark_used() {
        let mut store = Store::open_in_memory().unwrap();
        let a = store.upsert(&text("a"), 10, 0).unwrap().item().id;
        let b = store.upsert(&text("b"), 20, 0).unwrap().item().id;
        store.set_pinned(a, true).unwrap();
        store.mark_used(b, 30).unwrap();
        let b_item = store.get(b).unwrap().unwrap();
        assert_eq!(b_item.copy_count, 2);
        assert_eq!(b_item.last_copied_at, 30);
        assert_eq!(store.clear(false).unwrap(), 1);
        assert_eq!(store.count().unwrap(), 1);
        assert_eq!(store.clear(true).unwrap(), 1);
        assert_eq!(store.count().unwrap(), 0);
    }

    #[test]
    fn image_and_files_roundtrip() {
        let mut store = Store::open_in_memory().unwrap();
        let shot = NewItem {
            kind: Some(ItemKind::Image),
            image_png: Some(vec![137, 80, 78, 71]),
            image_width: 640,
            image_height: 480,
            is_screenshot: true,
            source_app: Some("Screenshot".into()),
            ..Default::default()
        };
        let id = store.upsert(&shot, 50, 10).unwrap().item().id;
        let got = store.get(id).unwrap().unwrap();
        assert_eq!(got.kind, ItemKind::Image);
        assert_eq!(got.image_png.as_deref(), Some(&[137, 80, 78, 71][..]));
        assert_eq!((got.image_width, got.image_height), (640, 480));
        assert!(got.is_screenshot);

        let files = NewItem {
            kind: Some(ItemKind::Files),
            file_paths: vec!["/tmp/a.txt".into(), "/tmp/b c.txt".into()],
            ..Default::default()
        };
        let fid = store.upsert(&files, 60, 10).unwrap().item().id;
        assert_eq!(store.get(fid).unwrap().unwrap().file_paths.len(), 2);
        assert!(store.total_storage_bytes().unwrap() > 0);
    }
}
