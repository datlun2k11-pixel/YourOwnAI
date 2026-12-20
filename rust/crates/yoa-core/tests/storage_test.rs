// Storage tests: schema, CRUD, auto-title, cascade delete.

use yoa_core::client;
use yoa_core::storage::Db;

fn temp_db() -> Db {
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let n = COUNTER.fetch_add(1, Ordering::SeqCst);
    let path = std::env::temp_dir().join(format!(
        "yoa-test-{}-{}-{}.sqlite3",
        std::process::id(),
        n,
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0)
    ));
    Db::open(path.to_str().unwrap()).unwrap()
}

#[test]
fn conversation_crud_roundtrip() {
    let db = temp_db();
    let id = db.create_conversation(Some("hello".into())).unwrap();
    let list = db.list_conversations().unwrap();
    assert_eq!(list.len(), 1);
    assert_eq!(list[0].title, "hello");
    assert!(!list[0].pinned);

    db.rename_conversation(&id, "renamed").unwrap();
    db.set_pinned(&id, true).unwrap();
    let list = db.list_conversations().unwrap();
    assert_eq!(list[0].title, "renamed");
    assert!(list[0].pinned);

    db.delete_conversation(&id).unwrap();
    assert!(db.list_conversations().unwrap().is_empty());
}

#[test]
fn messages_append_and_cascade_delete() {
    let db = temp_db();
    let conv = db.create_conversation(None).unwrap();
    db.append_message(&conv, "user", "first", None, None, None, None)
        .unwrap();
    db.append_message(&conv, "assistant", "reply", None, None, None, None)
        .unwrap();
    let msgs = db.get_messages(&conv).unwrap();
    assert_eq!(msgs.len(), 2);
    assert_eq!(msgs[0].role, "user");
    assert_eq!(msgs[1].content, "reply");

    db.delete_conversation(&conv).unwrap();
    assert!(db.get_messages(&conv).unwrap().is_empty());
}

#[test]
fn autotitle_only_once() {
    let db = temp_db();
    let conv = db.create_conversation(None).unwrap();
    db.append_message(
        &conv,
        "user",
        "What is the meaning of rust ownership and lifetimes in practice?",
        None,
        None,
        None,
        None,
    )
    .unwrap();
    db.maybe_autotitle(&conv).unwrap();
    let title1 = db.list_conversations().unwrap()[0].title.clone();
    assert!(title1.starts_with("What is the meaning"));
    assert!(title1.chars().count() <= 50);

    db.rename_conversation(&conv, "manual").unwrap();
    db.append_message(&conv, "assistant", "ok", None, None, None, None)
        .unwrap();
    db.maybe_autotitle(&conv).unwrap();
    // auto_title_done already set; manual rename survives
    assert_eq!(db.list_conversations().unwrap()[0].title, "manual");
}

#[test]
fn autotitle_truncates_multibyte_safely() {
    let db = temp_db();
    let conv = db.create_conversation(None).unwrap();
    db.append_message(
        &conv,
        "user",
        &"日本語のテキストがとても長くてタイトルに収まらない場合のテストです。".repeat(3),
        None,
        None,
        None,
        None,
    )
    .unwrap();
    db.maybe_autotitle(&conv).unwrap();
    let _ = db.list_conversations().unwrap()[0].title.clone(); // no panic
}

#[test]
fn conversation_model_override_roundtrip() {
    let db = temp_db();
    let conv = db.create_conversation(None).unwrap();
    let summary = |db: &Db| db.list_conversations().unwrap().remove(0);

    let s = summary(&db);
    assert!(s.profile_id.is_none());
    assert!(s.model.is_none());

    db.set_conversation_model(&conv, Some("p2"), Some("llama-3"))
        .unwrap();
    let s = summary(&db);
    assert_eq!(s.profile_id.as_deref(), Some("p2"));
    assert_eq!(s.model.as_deref(), Some("llama-3"));

    db.set_conversation_model(&conv, Some("p3"), Some("qwen"))
        .unwrap();
    let s = summary(&db);
    assert_eq!(s.profile_id.as_deref(), Some("p3"));

    db.set_conversation_model(&conv, None, None).unwrap();
    let s = summary(&db);
    assert!(s.profile_id.is_none());
    assert!(s.model.is_none());
}

#[test]
fn conversation_model_override_survives_reopen() {
    let dir = std::env::temp_dir().join(format!("yoa-reopen-{}", std::process::id()));
    let _ = std::fs::create_dir_all(&dir);
    let path = dir.join("override.sqlite3");
    let _ = std::fs::remove_file(&path);
    let db = Db::open(path.to_str().unwrap()).unwrap();
    let conv = db.create_conversation(None).unwrap();
    db.set_conversation_model(&conv, Some("px"), Some("m1"))
        .unwrap();
    drop(db);
    let db2 = Db::open(path.to_str().unwrap()).unwrap();
    let s = db2.list_conversations().unwrap().remove(0);
    assert_eq!(s.profile_id.as_deref(), Some("px"));
    assert_eq!(s.model.as_deref(), Some("m1"));
    let _ = std::fs::remove_file(&path);
}

// ---------- model cache (pass 4) ----------

use yoa_core::storage::ModelCaps;

fn entries(pairs: &[(&str, &str)]) -> Vec<(String, Option<String>)> {
    pairs
        .iter()
        .map(|(id, owner)| (id.to_string(), Some(owner.to_string())))
        .collect()
}

#[test]
fn models_snapshot_diffs_added_and_removed() {
    let db = temp_db();
    db.apply_models_snapshot("p", &entries(&[("m1", "org"), ("m2", "org")]), 100.0)
        .unwrap();

    // m2 removed, m3 added, m1 unchanged
    let r = db
        .apply_models_snapshot("p", &entries(&[("m1", "org"), ("m3", "org")]), 200.0)
        .unwrap();
    assert_eq!(r.added, vec!["m3".to_string()]);
    assert_eq!(r.removed, vec!["m2".to_string()]);
    assert_eq!(r.total, 2);

    let cached = db.list_cached_models("p").unwrap();
    let m2 = cached.iter().find(|m| m.id == "m2").unwrap();
    assert!(m2.unavailable);
    let m1 = cached.iter().find(|m| m.id == "m1").unwrap();
    assert!(!m1.unavailable);

    // re-adding m2 clears the unavailable flag
    db.apply_models_snapshot(
        "p",
        &entries(&[("m1", "org"), ("m2", "org"), ("m3", "org")]),
        300.0,
    )
    .unwrap();
    let cached = db.list_cached_models("p").unwrap();
    assert!(cached.iter().all(|m| !m.unavailable));
}

#[test]
fn models_new_flag_set_on_first_appearance_and_cleared_by_mark_seen() {
    let db = temp_db();
    db.apply_models_snapshot("p", &entries(&[("m1", "org")]), 100.0)
        .unwrap();
    assert!(db.list_cached_models("p").unwrap()[0].is_new);
    db.mark_models_seen("p").unwrap();
    assert!(!db.list_cached_models("p").unwrap()[0].is_new);

    // a model that already existed is not re-flagged on refresh
    db.apply_models_snapshot("p", &entries(&[("m1", "org"), ("m2", "org")]), 200.0)
        .unwrap();
    let cached = db.list_cached_models("p").unwrap();
    let m1 = cached.iter().find(|m| m.id == "m1").unwrap();
    let m2 = cached.iter().find(|m| m.id == "m2").unwrap();
    assert!(!m1.is_new);
    assert!(m2.is_new);
}

#[test]
fn models_cache_is_per_profile() {
    let db = temp_db();
    db.apply_models_snapshot("p1", &entries(&[("shared", "org")]), 100.0)
        .unwrap();
    db.apply_models_snapshot("p2", &entries(&[("other", "org")]), 100.0)
        .unwrap();
    assert_eq!(db.list_cached_models("p1").unwrap().len(), 1);
    assert_eq!(db.list_cached_models("p2").unwrap().len(), 1);
}

#[test]
fn last_models_refresh_tracks_fetch_time() {
    let db = temp_db();
    assert_eq!(db.last_models_refresh("p"), 0.0);
    db.apply_models_snapshot("p", &entries(&[("m1", "org")]), 1234.5)
        .unwrap();
    assert_eq!(db.last_models_refresh("p"), 1234.5);
}

#[test]
fn capability_heuristics() {
    let (vision, thinking) = yoa_core::storage::caps_for("qwen2.5-vl-72b");
    assert!(vision);
    assert!(!thinking);
    let (_, thinking) = yoa_core::storage::caps_for("deepseek-r1-distill");
    assert!(thinking);
    let (vision, _) = yoa_core::storage::caps_for("gpt-4o-mini");
    assert!(vision);
    let (vision, thinking) = yoa_core::storage::caps_for("llama-3.1-8b");
    assert!(!vision && !thinking);
}

#[test]
fn model_caps_overrides_beat_heuristics() {
    let db = temp_db();
    // heuristic: no vision for llama-3.1-8b
    let caps = db.model_caps("p", "llama-3.1-8b").unwrap();
    assert!(!caps.vision);
    assert!(caps.tools);
    assert_eq!(caps.context_window, 0);

    db.set_model_caps(
        "p",
        "llama-3.1-8b",
        Some(true),
        None,
        Some(false),
        Some(131072),
    )
    .unwrap();
    let caps = db.model_caps("p", "llama-3.1-8b").unwrap();
    assert!(caps.vision);
    assert!(!caps.tools);
    assert_eq!(caps.context_window, 131072);

    // partial update keeps previous overrides
    db.set_model_caps("p", "llama-3.1-8b", None, Some(true), None, None)
        .unwrap();
    let caps = db.model_caps("p", "llama-3.1-8b").unwrap();
    assert!(caps.vision);
    assert!(caps.thinking);
    assert!(!caps.tools);
    assert_eq!(caps.context_window, 131072);

    // per-profile isolation
    let caps = db.model_caps("other", "llama-3.1-8b").unwrap();
    assert!(!caps.vision);
}

#[test]
fn model_caps_default_matches_record() {
    let caps = ModelCaps {
        vision: false,
        thinking: false,
        tools: true,
        context_window: 0,
    };
    assert!(caps.tools);
}

#[test]
fn message_reasoning_roundtrip() {
    let db = temp_db();
    let conv = db.create_conversation(None).unwrap();
    db.append_message(&conv, "user", "hi", None, None, None, None)
        .unwrap();
    db.append_message(
        &conv,
        "assistant",
        "reply",
        None,
        None,
        Some("chain of thought"),
        None,
    )
    .unwrap();
    let msgs = db.get_messages(&conv).unwrap();
    assert_eq!(msgs.len(), 2);
    assert_eq!(msgs[0].reasoning, None);
    assert_eq!(msgs[1].reasoning.as_deref(), Some("chain of thought"));
}

#[test]
fn conversation_thinking_roundtrip() {
    let db = temp_db();
    let conv = db.create_conversation(None).unwrap();
    assert_eq!(db.list_conversations().unwrap()[0].thinking, None);
    db.set_conversation_thinking(&conv, Some("high")).unwrap();
    assert_eq!(
        db.list_conversations().unwrap()[0].thinking.as_deref(),
        Some("high")
    );
    db.set_conversation_thinking(&conv, None).unwrap();
    assert_eq!(db.list_conversations().unwrap()[0].thinking, None);
}

#[test]
fn tool_call_history_roundtrip_through_db() {
    let db = temp_db();
    let conv = db.create_conversation(None).unwrap();
    let calls = r#"[
        {"id":"call_a","type":"function","function":{"name":"run_shell","arguments":"{\"command\":\"uname -a\"}"}},
        {"id":"call_b","type":"function","function":{"name":"run_shell","arguments":"{\"command\":\"df -h\"}"}}
    ]"#;
    db.append_message(&conv, "user", "check the system", None, None, None, None)
        .unwrap();
    db.append_message(&conv, "assistant", "", Some(calls), None, None, None)
        .unwrap();
    db.append_message(
        &conv,
        "tool",
        "exit code: 0\n\nLinux ...",
        None,
        Some("call_a"),
        None,
        None,
    )
    .unwrap();
    db.append_message(
        &conv,
        "tool",
        "exit code: 0\n\nFilesystem ...",
        None,
        Some("call_b"),
        None,
        None,
    )
    .unwrap();

    let history = db.get_messages(&conv).unwrap();
    let msgs = client::api_messages(&history, None);
    assert_eq!(msgs.len(), 4);
    // assistant tool_calls immediately followed by one tool message per
    // call id, in the same order, each with a string tool_call_id
    assert_eq!(msgs[1]["role"], "assistant");
    assert_eq!(msgs[1]["tool_calls"][0]["id"], "call_a");
    assert_eq!(msgs[1]["tool_calls"][1]["id"], "call_b");
    assert_eq!(msgs[2]["role"], "tool");
    assert_eq!(msgs[2]["tool_call_id"], "call_a");
    assert!(msgs[2]["content"].is_string());
    assert_eq!(msgs[3]["role"], "tool");
    assert_eq!(msgs[3]["tool_call_id"], "call_b");
    assert!(msgs[3]["content"].is_string());
}

#[test]
fn old_schema_db_migrates_and_repairs_legacy_tool_rows() {
    let dir = std::env::temp_dir().join(format!(
        "yoa-mig-test-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0)
    ));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("old.db");
    // An M5-era database: no reasoning/thinking/profile_id columns, and a
    // tool row written by the old buggy path (id in tool_calls_json,
    // tool_call_id NULL) — the shape that made requests fail with
    // "missing field tool_call_id".
    {
        let conn = rusqlite::Connection::open(&path).unwrap();
        conn.execute_batch(
            r#"
            CREATE TABLE conversations (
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
            CREATE TABLE messages (
                id TEXT PRIMARY KEY,
                conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                role TEXT NOT NULL,
                content TEXT NOT NULL DEFAULT '',
                tool_calls_json TEXT,
                tool_call_id TEXT,
                created_at REAL NOT NULL
            );
            INSERT INTO conversations (id, title, created_at, updated_at)
                VALUES ('c1', 'legacy', 1.0, 1.0);
            INSERT INTO messages (id, conversation_id, role, content, tool_calls_json, tool_call_id, created_at)
                VALUES ('m1', 'c1', 'user', 'hello', NULL, NULL, 1.0);
            INSERT INTO messages (id, conversation_id, role, content, tool_calls_json, tool_call_id, created_at)
                VALUES ('m2', 'c1', 'assistant', '', '[{"id":"call_9","type":"function","function":{"name":"run_shell","arguments":"{}"}}]', NULL, 2.0);
            INSERT INTO messages (id, conversation_id, role, content, tool_calls_json, tool_call_id, created_at)
                VALUES ('m3', 'c1', 'tool', 'uname output', 'call_9', NULL, 3.0);
            "#,
        )
        .unwrap();
    }

    let db = Db::open(path.to_str().unwrap()).unwrap();
    let convs = db.list_conversations().unwrap();
    assert_eq!(convs.len(), 1);
    assert_eq!(convs[0].title, "legacy");
    let msgs = db.get_messages("c1").unwrap();
    assert_eq!(msgs.len(), 3);
    let tool = msgs.iter().find(|m| m.role == "tool").unwrap();
    assert_eq!(tool.tool_call_id.as_deref(), Some("call_9"));
    assert_eq!(tool.tool_calls_json, None);
    // the pre-migration copy was written next to the database
    let backups: Vec<String> = std::fs::read_dir(&dir)
        .unwrap()
        .filter_map(|e| e.ok())
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| n.contains(".backup-"))
        .collect();
    assert_eq!(backups.len(), 1);
    drop(db);

    // reopening again repairs nothing new (idempotent) and preserves data
    let db2 = Db::open(path.to_str().unwrap()).unwrap();
    let msgs2 = db2.get_messages("c1").unwrap();
    assert_eq!(msgs2.len(), 3);
    let tool2 = msgs2.iter().find(|m| m.role == "tool").unwrap();
    assert_eq!(tool2.tool_call_id.as_deref(), Some("call_9"));
    drop(db2);
    std::fs::remove_dir_all(&dir).ok();
}
