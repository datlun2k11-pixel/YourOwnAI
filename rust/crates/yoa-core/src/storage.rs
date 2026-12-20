// SQLite persistence. Everything except API keys lives here.
// Schema v1: conversations + messages. Memory/personas extend in M3/M4.

use rusqlite::{params, Connection, OptionalExtension};
use std::path::Path;
use std::sync::Mutex;

use crate::error::YoaError;

#[derive(Debug, Clone, uniffi::Record)]
pub struct ConversationSummary {
    pub id: String,
    pub title: String,
    pub created_at: f64,
    pub updated_at: f64,
    pub pinned: bool,
    pub message_count: i64,
    /// Per-conversation model override (pass 4): which provider profile and
    /// model this conversation pins to. None → follow the app default.
    pub profile_id: Option<String>,
    pub model: Option<String>,
    /// Per-conversation thinking mode (pass 4): nil/"low"/"medium"/"high".
    pub thinking: Option<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ChatMessage {
    pub id: String,
    pub conversation_id: String,
    pub role: String,
    pub content: String,
    /// Raw `tool_calls` array from the assistant turn (M5). None otherwise.
    pub tool_calls_json: Option<String>,
    /// For tool-result rows: which assistant tool_call id this answers (M5).
    pub tool_call_id: Option<String>,
    /// Chain-of-thought text the model emitted for this turn (pass 4). Never
    /// sent back to the model in history.
    pub reasoning: Option<String>,
    /// Attachment descriptors for this message (pass 4d), e.g. images as
    /// `[{"kind":"image","dataUrl":"data:image/jpeg;base64,..."}]`. Only
    /// user messages carry them today.
    pub attachments_json: Option<String>,
    pub created_at: f64,
}

/// One long-term memory fact (M4). Injected into the system prompt.
#[derive(Debug, Clone, uniffi::Record)]
pub struct MemoryEntry {
    pub id: String,
    pub content: String,
    pub source_conversation_id: Option<String>,
    pub created_at: f64,
    pub updated_at: f64,
}

/// One cached /models entry (pass 4). `is_new` = appeared since the user
/// last looked at the switcher; `unavailable` = disappeared from the latest
/// listing (kept so conversations pinning it keep working).
#[derive(Debug, Clone, uniffi::Record)]
pub struct CachedModel {
    pub id: String,
    pub owned_by: Option<String>,
    pub fetched_at: f64,
    pub first_seen_at: f64,
    pub is_new: bool,
    pub unavailable: bool,
}

/// Diff outcome of one refresh against the cache.
#[derive(Debug, Clone, uniffi::Record)]
pub struct ModelRefreshResult {
    pub added: Vec<String>,
    pub removed: Vec<String>,
    pub total: i64,
}

/// Effective capabilities for a model: heuristic defaults, overridden by
/// user-set values where present (context_window 0 = unknown).
#[derive(Debug, Clone, uniffi::Record)]
pub struct ModelCaps {
    pub vision: bool,
    pub thinking: bool,
    pub tools: bool,
    pub context_window: u32,
}

pub struct Db {
    conn: Mutex<Connection>,
}

impl Db {
    pub fn open(path: &str) -> Result<Self, YoaError> {
        if let Some(parent) = Path::new(path).parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let conn =
            Connection::open(path).map_err(|e| YoaError::Storage(format!("open {path}: {e}")))?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "synchronous", "NORMAL")?;
        conn.pragma_update(None, "foreign_keys", "ON")?;
        let db = Self {
            conn: Mutex::new(conn),
        };
        db.migrate(path)?;
        Ok(db)
    }

    fn migrate(&self, path: &str) -> Result<(), YoaError> {
        self.conn.lock().unwrap().execute_batch(
            r#"
            CREATE TABLE IF NOT EXISTS conversations (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                pinned INTEGER NOT NULL DEFAULT 0,
                archived INTEGER NOT NULL DEFAULT 0,
                persona_id TEXT,
                system_override TEXT,
                auto_title_done INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE IF NOT EXISTS messages (
                id TEXT PRIMARY KEY,
                conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                role TEXT NOT NULL,
                content TEXT NOT NULL DEFAULT '',
                tool_calls_json TEXT,
                tool_call_id TEXT,
                reasoning TEXT,
                created_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_messages_conv ON messages(conversation_id, created_at);
            CREATE TABLE IF NOT EXISTS memories (
                id TEXT PRIMARY KEY,
                content TEXT NOT NULL,
                source_conversation_id TEXT,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );
            "#,
        )?;
        // Pass-4 columns: per-conversation model override. ALTER TABLE has no
        // IF NOT EXISTS for columns; duplicates on re-open are fine to ignore.
        for sql in [
            "ALTER TABLE conversations ADD COLUMN profile_id TEXT",
            "ALTER TABLE conversations ADD COLUMN model TEXT",
            "ALTER TABLE messages ADD COLUMN reasoning TEXT",
            "ALTER TABLE conversations ADD COLUMN thinking TEXT",
            "ALTER TABLE messages ADD COLUMN attachments_json TEXT",
        ] {
            let _ = self.conn.lock().unwrap().execute(sql, []);
        }
        self.conn.lock().unwrap().execute_batch(
            r#"
            CREATE TABLE IF NOT EXISTS models_cache (
                profile_id TEXT NOT NULL,
                id TEXT NOT NULL,
                owned_by TEXT,
                fetched_at REAL NOT NULL,
                first_seen_at REAL NOT NULL,
                seen INTEGER NOT NULL DEFAULT 0,
                unavailable INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (profile_id, id)
            );
            CREATE TABLE IF NOT EXISTS model_caps (
                profile_id TEXT NOT NULL,
                model TEXT NOT NULL,
                vision INTEGER,
                thinking INTEGER,
                tools INTEGER,
                context_window INTEGER,
                PRIMARY KEY (profile_id, model)
            );
            "#,
        )?;
        self.repair_legacy_tool_rows(path)?;
        Ok(())
    }

    /// Self-healing migration for conversations written by builds where the
    /// tool-result write path stored the call id in `tool_calls_json` and
    /// left `tool_call_id` NULL (those requests fail with HTTP 400 "missing
    /// field tool_call_id"). Moves the id into the right column. The UPDATE
    /// only matches that exact corruption signature, so it is idempotent and
    /// safe to run on every open. The DB file is copied aside first.
    fn repair_legacy_tool_rows(&self, path: &str) -> Result<(), YoaError> {
        let conn = self.conn.lock().unwrap();
        let broken: i64 = conn.query_row(
            "SELECT COUNT(*) FROM messages
             WHERE role = 'tool' AND tool_call_id IS NULL AND tool_calls_json IS NOT NULL",
            [],
            |r| r.get(0),
        )?;
        if broken == 0 {
            return Ok(());
        }
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0);
        let backup = format!("{path}.backup-{stamp}");
        if let Err(e) = conn.execute("VACUUM INTO ?1", params![backup]) {
            eprintln!("[yoa] tool-call-id migration: backup failed, repairing anyway: {e}");
        } else {
            eprintln!(
                "[yoa] tool-call-id migration: backed up to {backup}, repairing {broken} rows"
            );
        }
        conn.execute(
            "UPDATE messages
             SET tool_call_id = tool_calls_json, tool_calls_json = NULL
             WHERE role = 'tool' AND tool_call_id IS NULL AND tool_calls_json IS NOT NULL",
            [],
        )?;
        Ok(())
    }

    fn now() -> f64 {
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs_f64())
            .unwrap_or(0.0)
    }

    pub fn create_conversation(&self, title: Option<String>) -> Result<String, YoaError> {
        let id = uuid_v4();
        let t = Self::now();
        self.conn.lock().unwrap().execute(
            "INSERT INTO conversations (id, title, created_at, updated_at) VALUES (?1, ?2, ?3, ?3)",
            params![id, title.unwrap_or_default(), t],
        )?;
        Ok(id)
    }

    pub fn list_conversations(&self) -> Result<Vec<ConversationSummary>, YoaError> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT c.id, c.title, c.created_at, c.updated_at, c.pinned,
                    (SELECT COUNT(*) FROM messages m WHERE m.conversation_id = c.id),
                    c.profile_id, c.model, c.thinking
             FROM conversations c
             WHERE c.archived = 0
             ORDER BY c.pinned DESC, c.updated_at DESC",
        )?;
        let rows = stmt
            .query_map([], |r| {
                Ok(ConversationSummary {
                    id: r.get(0)?,
                    title: r.get(1)?,
                    created_at: r.get(2)?,
                    updated_at: r.get(3)?,
                    pinned: r.get::<_, i64>(4)? != 0,
                    message_count: r.get(5)?,
                    profile_id: r.get(6)?,
                    model: r.get(7)?,
                    thinking: r.get(8)?,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?;
        Ok(rows)
    }

    pub fn get_messages(&self, conversation_id: &str) -> Result<Vec<ChatMessage>, YoaError> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, conversation_id, role, content, tool_calls_json, tool_call_id, reasoning, attachments_json, created_at
             FROM messages WHERE conversation_id = ?1 ORDER BY created_at, rowid",
        )?;
        let rows = stmt
            .query_map(params![conversation_id], map_message)?
            .collect::<Result<Vec<_>, _>>()?;
        Ok(rows)
    }

    /// Insert a message; returns its id. Touches the conversation's updated_at.
    /// `tool_calls_json` is for assistant rows announcing tool calls,
    /// `tool_call_id` for tool-result rows answering one such call.
    #[allow(clippy::too_many_arguments)]
    pub fn append_message(
        &self,
        conversation_id: &str,
        role: &str,
        content: &str,
        tool_calls_json: Option<&str>,
        tool_call_id: Option<&str>,
        reasoning: Option<&str>,
        attachments_json: Option<&str>,
    ) -> Result<String, YoaError> {
        let id = uuid_v4();
        self.conn.lock().unwrap().execute(
            "INSERT INTO messages (id, conversation_id, role, content, tool_calls_json, tool_call_id, reasoning, attachments_json, created_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![
                id,
                conversation_id,
                role,
                content,
                tool_calls_json,
                tool_call_id,
                reasoning,
                attachments_json,
                Self::now()
            ],
        )?;
        self.conn.lock().unwrap().execute(
            "UPDATE conversations SET updated_at = ?2 WHERE id = ?1",
            params![conversation_id, Self::now()],
        )?;
        Ok(id)
    }

    pub fn rename_conversation(&self, id: &str, title: &str) -> Result<(), YoaError> {
        self.conn.lock().unwrap().execute(
            "UPDATE conversations SET title = ?2 WHERE id = ?1",
            params![id, title],
        )?;
        Ok(())
    }

    pub fn delete_conversation(&self, id: &str) -> Result<(), YoaError> {
        self.conn
            .lock()
            .unwrap()
            .execute("DELETE FROM conversations WHERE id = ?1", params![id])?;
        Ok(())
    }

    pub fn set_pinned(&self, id: &str, pinned: bool) -> Result<(), YoaError> {
        self.conn.lock().unwrap().execute(
            "UPDATE conversations SET pinned = ?2 WHERE id = ?1",
            params![id, pinned as i64],
        )?;
        Ok(())
    }

    /// Per-conversation model override (pass 4). `None`/`None` clears the
    /// override so the conversation follows the app default again.
    pub fn set_conversation_model(
        &self,
        id: &str,
        profile_id: Option<&str>,
        model: Option<&str>,
    ) -> Result<(), YoaError> {
        let clear = profile_id.is_none() && model.is_none();
        self.conn.lock().unwrap().execute(
            "UPDATE conversations SET profile_id = ?2, model = ?3 WHERE id = ?1",
            params![
                id,
                if clear { None } else { profile_id },
                if clear { None } else { model }
            ],
        )?;
        Ok(())
    }

    /// Per-conversation thinking mode (pass 4). `None` clears the override.
    pub fn set_conversation_thinking(
        &self,
        id: &str,
        thinking: Option<&str>,
    ) -> Result<(), YoaError> {
        self.conn.lock().unwrap().execute(
            "UPDATE conversations SET thinking = ?2 WHERE id = ?1",
            params![id, thinking],
        )?;
        Ok(())
    }

    // ---- model cache (pass 4) ----

    /// Diff-and-upsert one /models snapshot. New ids arrive with `seen = 0`
    /// (→ "New" badge); ids missing from the snapshot are flagged
    /// `unavailable`, never deleted.
    pub fn apply_models_snapshot(
        &self,
        profile_id: &str,
        entries: &[(String, Option<String>)],
        now: f64,
    ) -> Result<ModelRefreshResult, YoaError> {
        let conn = self.conn.lock().unwrap();
        let mut added = Vec::new();
        let mut removed = Vec::new();
        for (id, owned_by) in entries {
            let existing: Option<i64> = conn
                .query_row(
                    "SELECT seen FROM models_cache WHERE profile_id = ?1 AND id = ?2",
                    params![profile_id, id],
                    |r| r.get(0),
                )
                .optional()?;
            match existing {
                Some(_) => {
                    conn.execute(
                        "UPDATE models_cache
                         SET owned_by = ?3, fetched_at = ?4, unavailable = 0
                         WHERE profile_id = ?1 AND id = ?2",
                        params![profile_id, id, owned_by, now],
                    )?;
                }
                None => {
                    conn.execute(
                        "INSERT INTO models_cache
                         (profile_id, id, owned_by, fetched_at, first_seen_at, seen, unavailable)
                         VALUES (?1, ?2, ?3, ?4, ?4, 0, 0)",
                        params![profile_id, id, owned_by, now],
                    )?;
                    added.push(id.clone());
                }
            }
        }
        let mut stmt =
            conn.prepare("SELECT id FROM models_cache WHERE profile_id = ?1 AND unavailable = 0")?;
        let cached_ids: Vec<String> = stmt
            .query_map(params![profile_id], |r| r.get(0))?
            .collect::<Result<Vec<_>, _>>()?;
        drop(stmt);
        let fresh: std::collections::HashSet<&str> =
            entries.iter().map(|(id, _)| id.as_str()).collect();
        for id in cached_ids {
            if !fresh.contains(id.as_str()) {
                conn.execute(
                    "UPDATE models_cache SET unavailable = 1 WHERE profile_id = ?1 AND id = ?2",
                    params![profile_id, id],
                )?;
                removed.push(id);
            }
        }
        Ok(ModelRefreshResult {
            added,
            removed,
            total: entries.len() as i64,
        })
    }

    pub fn list_cached_models(&self, profile_id: &str) -> Result<Vec<CachedModel>, YoaError> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, owned_by, fetched_at, first_seen_at, seen, unavailable
             FROM models_cache WHERE profile_id = ?1
             ORDER BY unavailable, id",
        )?;
        let rows = stmt
            .query_map(params![profile_id], |r| {
                Ok(CachedModel {
                    id: r.get(0)?,
                    owned_by: r.get(1)?,
                    fetched_at: r.get(2)?,
                    first_seen_at: r.get(3)?,
                    is_new: r.get::<_, i64>(4)? == 0,
                    unavailable: r.get::<_, i64>(5)? != 0,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?;
        Ok(rows)
    }

    pub fn mark_models_seen(&self, profile_id: &str) -> Result<(), YoaError> {
        self.conn.lock().unwrap().execute(
            "UPDATE models_cache SET seen = 1 WHERE profile_id = ?1",
            params![profile_id],
        )?;
        Ok(())
    }

    /// Time of the most recent successful refresh for the profile
    /// (0.0 = never).
    pub fn last_models_refresh(&self, profile_id: &str) -> f64 {
        self.conn
            .lock()
            .unwrap()
            .query_row(
                "SELECT MAX(fetched_at) FROM models_cache WHERE profile_id = ?1",
                params![profile_id],
                |r| r.get::<_, Option<f64>>(0),
            )
            .optional()
            .ok()
            .flatten()
            .unwrap_or(None)
            .unwrap_or(0.0)
    }

    pub fn set_model_caps(
        &self,
        profile_id: &str,
        model: &str,
        vision: Option<bool>,
        thinking: Option<bool>,
        tools: Option<bool>,
        context_window: Option<u32>,
    ) -> Result<(), YoaError> {
        self.conn.lock().unwrap().execute(
            "INSERT INTO model_caps (profile_id, model, vision, thinking, tools, context_window)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT(profile_id, model) DO UPDATE SET
               vision = COALESCE(?3, vision),
               thinking = COALESCE(?4, thinking),
               tools = COALESCE(?5, tools),
               context_window = COALESCE(?6, context_window)",
            params![
                profile_id,
                model,
                vision.map(|b| b as i64),
                thinking.map(|b| b as i64),
                tools.map(|b| b as i64),
                context_window.map(|w| w as i64)
            ],
        )?;
        Ok(())
    }

    pub fn model_caps(&self, profile_id: &str, model: &str) -> Result<ModelCaps, YoaError> {
        let (mut vision, mut thinking) = caps_for(model);
        let mut tools = true;
        let mut context_window: u32 = 0;
        let conn = self.conn.lock().unwrap();
        if let Ok(row) = conn.query_row(
            "SELECT vision, thinking, tools, context_window
             FROM model_caps WHERE profile_id = ?1 AND model = ?2",
            params![profile_id, model],
            |r| {
                Ok((
                    r.get::<_, Option<i64>>(0)?,
                    r.get::<_, Option<i64>>(1)?,
                    r.get::<_, Option<i64>>(2)?,
                    r.get::<_, Option<i64>>(3)?,
                ))
            },
        ) {
            if let Some(v) = row.0 {
                vision = v != 0;
            }
            if let Some(t) = row.1 {
                thinking = t != 0;
            }
            if let Some(t) = row.2 {
                tools = t != 0;
            }
            if let Some(w) = row.3 {
                context_window = w.max(0) as u32;
            }
        }
        Ok(ModelCaps {
            vision,
            thinking,
            tools,
            context_window,
        })
    }

    // ---- memory engine (M4) ----

    pub fn add_memory(
        &self,
        content: &str,
        source_conversation_id: Option<&str>,
    ) -> Result<String, YoaError> {
        let id = uuid_v4();
        let now = Self::now();
        self.conn.lock().unwrap().execute(
            "INSERT INTO memories (id, content, source_conversation_id, created_at, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?4)",
            params![id, content, source_conversation_id, now],
        )?;
        Ok(id)
    }

    pub fn list_memories(&self) -> Result<Vec<MemoryEntry>, YoaError> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, content, source_conversation_id, created_at, updated_at
             FROM memories ORDER BY created_at",
        )?;
        let rows = stmt
            .query_map([], |r| {
                Ok(MemoryEntry {
                    id: r.get(0)?,
                    content: r.get(1)?,
                    source_conversation_id: r.get(2)?,
                    created_at: r.get(3)?,
                    updated_at: r.get(4)?,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?;
        Ok(rows)
    }

    pub fn update_memory(&self, id: &str, content: &str) -> Result<(), YoaError> {
        self.conn.lock().unwrap().execute(
            "UPDATE memories SET content = ?2, updated_at = ?3 WHERE id = ?1",
            params![id, content, Self::now()],
        )?;
        Ok(())
    }

    pub fn delete_memory(&self, id: &str) -> Result<(), YoaError> {
        self.conn
            .lock()
            .unwrap()
            .execute("DELETE FROM memories WHERE id = ?1", params![id])?;
        Ok(())
    }

    /// Newest-first, capped memory injection block for the system prompt.
    pub fn memory_prompt_block(&self, cap: usize) -> Result<Option<String>, YoaError> {
        let entries = self.list_memories()?;
        if entries.is_empty() {
            return Ok(None);
        }
        let mut lines: Vec<String> = entries
            .iter()
            .rev()
            .take(cap)
            .map(|m| format!("- {}", m.content.replace('\n', " ")))
            .collect();
        lines.sort();
        Ok(Some(format!(
            "Long-term memory about this user (from earlier chats):\n{}",
            lines.join("\n")
        )))
    }

    /// Auto-title: after the first assistant reply, derive a short title from
    /// the first user message. A manual rename later simply overwrites it;
    /// the conversation is marked so we never re-title.
    pub fn maybe_autotitle(&self, conversation_id: &str) -> Result<(), YoaError> {
        let done: Option<i64> = self
            .conn
            .lock()
            .unwrap()
            .query_row(
                "SELECT auto_title_done FROM conversations WHERE id = ?1",
                params![conversation_id],
                |r| r.get(0),
            )
            .optional()?;
        if done.unwrap_or(1) != 0 {
            return Ok(());
        }
        let first_user: Option<String> = self
            .conn
            .lock()
            .unwrap()
            .query_row(
                "SELECT content FROM messages
                 WHERE conversation_id = ?1 AND role = 'user'
                 ORDER BY created_at, rowid LIMIT 1",
                params![conversation_id],
                |r| r.get(0),
            )
            .optional()?;
        let title = first_user
            .map(|t| autotitle_from(&t))
            .unwrap_or_else(|| "New chat".to_string());
        self.conn.lock().unwrap().execute(
            "UPDATE conversations SET title = ?2, auto_title_done = 1 WHERE id = ?1",
            params![conversation_id, title],
        )?;
        Ok(())
    }
}

fn map_message(r: &rusqlite::Row<'_>) -> rusqlite::Result<ChatMessage> {
    Ok(ChatMessage {
        id: r.get(0)?,
        conversation_id: r.get(1)?,
        role: r.get(2)?,
        content: r.get(3)?,
        tool_calls_json: r.get(4)?,
        tool_call_id: r.get(5)?,
        reasoning: r.get(6)?,
        attachments_json: r.get(7)?,
        created_at: r.get(8)?,
    })
}

/// Derive a short title: first line, trimmed, hard-capped (grapheme-safe
/// enough for a title: we cut on char boundaries).
fn autotitle_from(text: &str) -> String {
    let line = text.lines().next().unwrap_or("").trim();
    let mut end = 0;
    for (i, c) in line.char_indices() {
        if i >= 48 {
            break;
        }
        end = i + c.len_utf8();
    }
    let mut title = line[..end].trim_end().to_string();
    if end < line.len() {
        title.push('…');
    }
    if title.is_empty() {
        title = "New chat".to_string();
    }
    title
}

/// Editable-by-default capability heuristics (pass 4): model ids containing
/// vision-ish markers support image input; reasoning-ish markers support a
/// thinking mode. Users override per model via `set_model_caps`.
pub fn caps_for(model_id: &str) -> (bool, bool) {
    let id = model_id.to_ascii_lowercase();
    let vision = [
        "vision", "-vl", "vl-", "omni", "4o", "claude-3", "claude-4", "gemini",
    ]
    .iter()
    .any(|m| id.contains(m));
    let thinking = [
        "reasoning",
        "r1",
        "thinking",
        "-o1",
        "o1-",
        "o3",
        "qwq",
        "deepseek-reasoner",
    ]
    .iter()
    .any(|m| id.contains(m));
    (vision, thinking)
}

/// RFC4122 v4 UUID from OS randomness (getrandom works on iOS/macOS/Linux).
pub(crate) fn uuid_v4() -> String {
    let mut b = [0u8; 16];
    getrandom::getrandom(&mut b).expect("OS randomness unavailable");
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    let h: Vec<String> = b.iter().map(|x| format!("{x:02x}")).collect();
    format!(
        "{}-{}-{}-{}-{}",
        h[0..4].concat(),
        h[4..6].concat(),
        h[6..8].concat(),
        h[8..10].concat(),
        h[10..16].concat()
    )
}
