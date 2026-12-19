// YourOwnAI core — Rust implementation exposed to Swift via UniFFI.
// Licensed under GPL-3.0-or-later. See LICENSE at the repository root.

// Proc-macro scaffolding (bindings are generated from the compiled library
// by scripts/build-rust.sh via uniffi-bindgen).
uniffi::setup_scaffolding!();

pub mod client;
pub mod config;
pub mod error;
pub mod storage;

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

pub use config::ProviderProfile;
pub use error::YoaError;
use storage::Db;

/// Entry point object owned by Swift. Holds the tokio runtime, the SQLite
/// connection and the registry of in-flight streams so Swift can cancel them.
#[derive(uniffi::Object)]
pub struct YoaCore {
    runtime: tokio::runtime::Runtime,
    db: Arc<Db>,
    streams: Mutex<HashMap<u64, tokio::task::AbortHandle>>,
    next_stream_id: AtomicU64,
}

#[uniffi::export]
impl YoaCore {
    /// `db_path` must point inside the app's Application Support directory
    /// (created by Swift). API keys are never stored here — Swift injects
    /// them per call from the Keychain.
    #[uniffi::constructor]
    pub fn new(db_path: String) -> Result<Arc<Self>, YoaError> {
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .map_err(|e| YoaError::Storage(format!("tokio runtime: {e}")))?;
        let db = Arc::new(Db::open(&db_path)?);
        Ok(Arc::new(Self {
            runtime,
            db,
            streams: Mutex::new(HashMap::new()),
            next_stream_id: AtomicU64::new(1),
        }))
    }

    /// Identity string (used by smoke tests and the About screen).
    pub fn core_version(&self) -> String {
        format!("yoa-core v{}", env!("CARGO_PKG_VERSION"))
    }

    /// Start a streaming chat turn. Loads history from storage (creating the
    /// conversation when `conversation_id` is None), appends the user
    /// message, then streams the assistant reply through `callbacks`.
    /// Returns a stream handle usable with `cancel_stream`.
    pub fn chat_stream(
        &self,
        profile: ProviderProfile,
        conversation_id: Option<String>,
        user_text: String,
        callbacks: Box<dyn StreamCallbacks>,
    ) -> u64 {
        let id = self.next_stream_id.fetch_add(1, Ordering::Relaxed);
        let db = Arc::clone(&self.db);
        let handle = self.runtime.spawn(async move {
            let result =
                run_chat_turn(&db, &profile, conversation_id, &user_text, &*callbacks).await;
            match result {
                Ok(done) => callbacks.on_done(done),
                Err(e) => callbacks.on_error(e.to_string()),
            }
        });
        let abort = handle.abort_handle();
        self.streams.lock().unwrap().insert(id, abort);
        // Reap finished handles opportunistically.
        self.streams.lock().unwrap().retain(|_, h| !h.is_finished());
        id
    }

    /// Abort an in-flight stream. The user message was persisted before the
    /// request started; a partially-streamed reply is discarded (M2 keeps
    /// partials on cancel).
    pub fn cancel_stream(&self, handle_id: u64) {
        if let Some(handle) = self.streams.lock().unwrap().remove(&handle_id) {
            handle.abort();
        }
    }

    /// GET {base_url}/models — used by Settings "fetch models" and by
    /// the test-connection button.
    pub fn fetch_models(&self, profile: ProviderProfile) -> Result<Vec<String>, YoaError> {
        self.runtime.block_on(client::fetch_models(&profile))
    }

    // ---- conversation management (Swift-facing CRUD) ----

    pub fn create_conversation(&self, title: Option<String>) -> Result<String, YoaError> {
        self.db.create_conversation(title)
    }

    pub fn list_conversations(&self) -> Result<Vec<storage::ConversationSummary>, YoaError> {
        self.db.list_conversations()
    }

    pub fn get_messages(
        &self,
        conversation_id: String,
    ) -> Result<Vec<storage::ChatMessage>, YoaError> {
        self.db.get_messages(&conversation_id)
    }

    pub fn rename_conversation(&self, id: String, title: String) -> Result<(), YoaError> {
        self.db.rename_conversation(&id, &title)
    }

    pub fn delete_conversation(&self, id: String) -> Result<(), YoaError> {
        self.db.delete_conversation(&id)
    }

    pub fn set_conversation_pinned(&self, id: String, pinned: bool) -> Result<(), YoaError> {
        self.db.set_pinned(&id, pinned)
    }

    /// Insert a message into an existing conversation (used by Swift for
    /// undo-delete restore, duplicates and imports).
    pub fn append_message(
        &self,
        conversation_id: String,
        role: String,
        content: String,
    ) -> Result<String, YoaError> {
        self.db
            .append_message(&conversation_id, &role, &content, None)
    }
}

#[uniffi::export(callback_interface)]
pub trait StreamCallbacks: Send + Sync {
    /// Called for each incremental text chunk of the assistant reply.
    fn on_delta(&self, text: String);
    /// Tool lifecycle events (M5): kind is "started"/"finished", payload is JSON.
    fn on_tool_event(&self, kind: String, payload_json: String);
    /// Clean completion. payload JSON:
    /// { "conversation_id": str, "message_id": str, "content": str }
    fn on_done(&self, payload_json: String);
    /// Terminal failure. `message` is human-readable; no on_done follows.
    fn on_error(&self, message: String);
}

/// One chat turn: persist user message, stream reply, persist result.
async fn run_chat_turn(
    db: &Db,
    profile: &ProviderProfile,
    conversation_id: Option<String>,
    user_text: &str,
    callbacks: &dyn StreamCallbacks,
) -> Result<String, YoaError> {
    let conv_id = match conversation_id {
        Some(id) => id,
        None => db.create_conversation(None)?,
    };
    let history = {
        db.append_message(&conv_id, "user", user_text, None)?;
        db.get_messages(&conv_id)?
    };

    let mut content = String::new();
    client::stream_chat(profile, &history, &mut content, &CallbackSink(callbacks)).await?;

    let payload = {
        let message_id = db.append_message(&conv_id, "assistant", &content, None)?;
        db.maybe_autotitle(&conv_id)?;
        serde_json::json!({
            "conversation_id": conv_id,
            "message_id": message_id,
            "content": content,
        })
        .to_string()
    };
    Ok(payload)
}

/// Adapts the UniFFI callback trait to the client-layer trait so the HTTP
/// code stays UniFFI-free and unit-testable.
struct CallbackSink<'a>(&'a dyn StreamCallbacks);

impl client::StreamSink for CallbackSink<'_> {
    fn on_delta(&self, text: &str) {
        self.0.on_delta(text.to_string());
    }
}

impl From<rusqlite::Error> for YoaError {
    fn from(e: rusqlite::Error) -> Self {
        YoaError::Storage(e.to_string())
    }
}
