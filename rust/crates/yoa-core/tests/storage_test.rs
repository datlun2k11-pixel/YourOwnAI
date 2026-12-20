// Storage tests: schema, CRUD, auto-title, cascade delete.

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
    db.append_message(&conv, "user", "first", None).unwrap();
    db.append_message(&conv, "assistant", "reply", None)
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
    )
    .unwrap();
    db.maybe_autotitle(&conv).unwrap();
    let title1 = db.list_conversations().unwrap()[0].title.clone();
    assert!(title1.starts_with("What is the meaning"));
    assert!(title1.chars().count() <= 50);

    db.rename_conversation(&conv, "manual").unwrap();
    db.append_message(&conv, "assistant", "ok", None).unwrap();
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
