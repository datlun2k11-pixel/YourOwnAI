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
    #[allow(clippy::too_many_arguments)]
    pub fn chat_stream(
        &self,
        profile: ProviderProfile,
        conversation_id: Option<String>,
        user_text: String,
        tools_enabled: bool,
        thinking: Option<String>,
        attachments_json: Option<String>,
        callbacks: Box<dyn StreamCallbacks>,
    ) -> u64 {
        let id = self.next_stream_id.fetch_add(1, Ordering::Relaxed);
        let db = Arc::clone(&self.db);
        let handle = self.runtime.spawn(async move {
            let result = run_chat_turn(
                &db,
                &profile,
                conversation_id,
                &user_text,
                tools_enabled,
                thinking,
                attachments_json,
                &*callbacks,
            )
            .await;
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

    /// Continue a conversation after tool results were appended (M5 agent
    /// loop). Same streaming behaviour as `chat_stream` but no user message.
    pub fn continue_stream(
        &self,
        profile: ProviderProfile,
        conversation_id: String,
        tools_enabled: bool,
        thinking: Option<String>,
        callbacks: Box<dyn StreamCallbacks>,
    ) -> u64 {
        let id = self.next_stream_id.fetch_add(1, Ordering::Relaxed);
        let db = Arc::clone(&self.db);
        let handle = self.runtime.spawn(async move {
            let result = run_continue(
                &db,
                &profile,
                &conversation_id,
                tools_enabled,
                thinking,
                &*callbacks,
            )
            .await;
            match result {
                Ok(done) => callbacks.on_done(done),
                Err(e) => callbacks.on_error(e.to_string()),
            }
        });
        let abort = handle.abort_handle();
        self.streams.lock().unwrap().insert(id, abort);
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

    // ---- model cache (pass 4) ----

    /// Fetch /models and diff against the cache. Returns the added/removed
    /// ids so Swift can badge "New" models and announce the diff. Blocks the
    /// calling thread — Swift must call from a background task.
    pub fn refresh_models(
        &self,
        profile: ProviderProfile,
    ) -> Result<storage::ModelRefreshResult, YoaError> {
        let db = Arc::clone(&self.db);
        self.runtime.block_on(async move {
            let entries = client::fetch_model_entries(&profile).await?;
            let now = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_secs_f64())
                .unwrap_or(0.0);
            let pairs: Vec<(String, Option<String>)> =
                entries.into_iter().map(|e| (e.id, e.owned_by)).collect();
            db.apply_models_snapshot(&profile.id, &pairs, now)
        })
    }

    pub fn list_cached_models(
        &self,
        profile_id: String,
    ) -> Result<Vec<storage::CachedModel>, YoaError> {
        self.db.list_cached_models(&profile_id)
    }

    pub fn mark_models_seen(&self, profile_id: String) -> Result<(), YoaError> {
        self.db.mark_models_seen(&profile_id)
    }

    pub fn last_models_refresh(&self, profile_id: String) -> f64 {
        self.db.last_models_refresh(&profile_id)
    }

    pub fn model_capabilities(
        &self,
        profile_id: String,
        model: String,
    ) -> Result<storage::ModelCaps, YoaError> {
        self.db.model_caps(&profile_id, &model)
    }

    /// Per-model user overrides; `None` fields keep the current value
    /// (heuristic default when unset). `context_window` 0 = unknown.
    pub fn set_model_capabilities(
        &self,
        profile_id: String,
        model: String,
        vision: Option<bool>,
        thinking: Option<bool>,
        tools: Option<bool>,
        context_window: Option<u32>,
    ) -> Result<(), YoaError> {
        self.db
            .set_model_caps(&profile_id, &model, vision, thinking, tools, context_window)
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

    /// Pin a conversation to a specific provider profile + model (pass 4
    /// model switcher). Clearing both follows the app default again.
    pub fn set_conversation_model(
        &self,
        conversation_id: String,
        profile_id: Option<String>,
        model: Option<String>,
    ) -> Result<(), YoaError> {
        self.db
            .set_conversation_model(&conversation_id, profile_id.as_deref(), model.as_deref())
    }

    /// Per-conversation thinking mode (pass 4). `None` clears the override.
    pub fn set_conversation_thinking(
        &self,
        conversation_id: String,
        thinking: Option<String>,
    ) -> Result<(), YoaError> {
        self.db
            .set_conversation_thinking(&conversation_id, thinking.as_deref())
    }

    /// Insert a message into an existing conversation (used by Swift for
    /// undo-delete restore, duplicates, imports and tool results).
    pub fn append_message(
        &self,
        conversation_id: String,
        role: String,
        content: String,
        tool_call_id: Option<String>,
        attachments_json: Option<String>,
    ) -> Result<String, YoaError> {
        self.db.append_message(
            &conversation_id,
            &role,
            &content,
            None,
            tool_call_id.as_deref(),
            None,
            attachments_json.as_deref(),
        )
    }

    // ---- memory engine (M4) ----

    pub fn add_memory(
        &self,
        content: String,
        source_conversation_id: Option<String>,
    ) -> Result<String, YoaError> {
        self.db
            .add_memory(&content, source_conversation_id.as_deref())
    }

    pub fn list_memories(&self) -> Result<Vec<storage::MemoryEntry>, YoaError> {
        self.db.list_memories()
    }

    pub fn update_memory(&self, id: String, content: String) -> Result<(), YoaError> {
        self.db.update_memory(&id, &content)
    }

    pub fn delete_memory(&self, id: String) -> Result<(), YoaError> {
        self.db.delete_memory(&id)
    }

    /// One-shot (non-streaming) LLM summary of a conversation, suggested as
    /// memory facts. Swift decides whether to store it via `add_memory`.
    pub fn summarize_conversation(
        &self,
        profile: ProviderProfile,
        conversation_id: String,
    ) -> Result<String, YoaError> {
        let db = Arc::clone(&self.db);
        self.runtime.block_on(async move {
            let history = db.get_messages(&conversation_id)?;
            client::summarize_conversation(&profile, &history).await
        })
    }
}

#[uniffi::export(callback_interface)]
pub trait StreamCallbacks: Send + Sync {
    /// Called for each incremental text chunk of the assistant reply.
    fn on_delta(&self, text: String);
    /// A reasoning (chain-of-thought) delta (pass 4).
    fn on_reasoning(&self, text: String);
    /// Tool lifecycle events (M5): kind is "requested"; payload is JSON
    /// { "id": str, "name": str, "arguments": str }.
    fn on_tool_event(&self, kind: String, payload_json: String);
    /// Clean completion. payload JSON:
    /// { "conversation_id": str, "message_id": str, "content": str,
    ///   "finish_reason": "stop"|"tool_calls",
    ///   "tool_calls": [ { "id": str, "name": str, "arguments": str } ] }
    fn on_done(&self, payload_json: String);
    /// Terminal failure. `message` is human-readable; no on_done follows.
    fn on_error(&self, message: String);
}

/// Options for one streaming turn.
struct TurnOptions {
    tools_enabled: bool,
    thinking: Option<String>,
}

fn tools_arg(enabled: bool) -> Option<Vec<serde_json::Value>> {
    if enabled {
        Some(vec![client::run_shell_tool_spec()])
    } else {
        None
    }
}

/// One chat turn: persist user message, stream reply, persist result.
/// When the model requests tools, the assistant tool_calls message is
/// persisted and returned to Swift for execution (agent loop continues
/// via `continue_stream`).
#[allow(clippy::too_many_arguments)]
async fn run_chat_turn(
    db: &Db,
    profile: &ProviderProfile,
    conversation_id: Option<String>,
    user_text: &str,
    tools_enabled: bool,
    thinking: Option<String>,
    attachments_json: Option<String>,
    callbacks: &dyn StreamCallbacks,
) -> Result<String, YoaError> {
    let conv_id = match conversation_id {
        Some(id) => id,
        None => db.create_conversation(None)?,
    };
    let history = {
        db.append_message(
            &conv_id,
            "user",
            user_text,
            None,
            None,
            None,
            attachments_json.as_deref(),
        )?;
        db.get_messages(&conv_id)?
    };
    stream_assistant(
        db,
        profile,
        &conv_id,
        &history,
        TurnOptions {
            tools_enabled,
            thinking,
        },
        callbacks,
    )
    .await
}

/// Agent-loop continuation: history (incl. tool results) already persisted.
async fn run_continue(
    db: &Db,
    profile: &ProviderProfile,
    conversation_id: &str,
    tools_enabled: bool,
    thinking: Option<String>,
    callbacks: &dyn StreamCallbacks,
) -> Result<String, YoaError> {
    let history = db.get_messages(conversation_id)?;
    stream_assistant(
        db,
        profile,
        conversation_id,
        &history,
        TurnOptions {
            tools_enabled,
            thinking,
        },
        callbacks,
    )
    .await
}

/// Streams one assistant turn for an existing conversation and persists it.
/// Memory facts are composed into the system prompt by Swift (so the toggle
/// is instant and needs no Rust round-trip).
async fn stream_assistant(
    db: &Db,
    profile: &ProviderProfile,
    conv_id: &str,
    history: &[storage::ChatMessage],
    options: TurnOptions,
    callbacks: &dyn StreamCallbacks,
) -> Result<String, YoaError> {
    let mut content = String::new();
    let mut reasoning = String::new();
    let mut tool_calls = Vec::new();
    client::stream_chat(
        profile,
        history,
        &mut content,
        &mut tool_calls,
        &CallbackSink(callbacks),
        tools_arg(options.tools_enabled).as_deref(),
        &mut reasoning,
        options.thinking.as_deref(),
    )
    .await?;

    if tool_calls.is_empty() {
        let payload = {
            let message_id =
                db.append_message(conv_id, "assistant", &content, None, None, None, None)?;
            db.maybe_autotitle(conv_id)?;
            serde_json::json!({
                "conversation_id": conv_id,
                "message_id": message_id,
                "content": content,
                "reasoning": reasoning,
                "finish_reason": "stop",
                "tool_calls": [],
            })
            .to_string()
        };
        return Ok(payload);
    }

    // Persist the assistant tool_calls turn, then hand the calls to Swift.
    let calls_json = serde_json::to_string(
        &tool_calls
            .iter()
            .map(|c| {
                serde_json::json!({
                    "id": c.id, "type": "function",
                    "function": {"name": c.name, "arguments": c.arguments_json}
                })
            })
            .collect::<Vec<_>>(),
    )
    .map_err(|e| YoaError::Storage(format!("tool_calls json: {e}")))?;
    let message_id = db.append_message(
        conv_id,
        "assistant",
        &content,
        Some(&calls_json),
        None,
        None,
        None,
    )?;
    let payload = serde_json::json!({
        "conversation_id": conv_id,
        "message_id": message_id,
        "content": content,
        "reasoning": reasoning,
        "finish_reason": "tool_calls",
        "tool_calls": tool_calls.iter().map(|c| serde_json::json!({
            "id": c.id, "name": c.name, "arguments": c.arguments_json
        })).collect::<Vec<_>>(),
    })
    .to_string();
    Ok(payload)
}

/// Adapts the UniFFI callback trait to the client-layer trait so the HTTP
/// code stays UniFFI-free and unit-testable.
struct CallbackSink<'a>(&'a dyn StreamCallbacks);

impl client::StreamSink for CallbackSink<'_> {
    fn on_delta(&self, text: &str) {
        self.0.on_delta(text.to_string());
    }

    fn on_reasoning(&self, text: &str) {
        self.0.on_reasoning(text.to_string());
    }

    fn on_tool_call(&self, id: &str, name: &str, arguments_json: &str) {
        let payload = serde_json::json!({
            "id": id, "name": name, "arguments": arguments_json
        })
        .to_string();
        self.0.on_tool_event("requested".to_string(), payload);
    }
}

impl From<rusqlite::Error> for YoaError {
    fn from(e: rusqlite::Error) -> Self {
        YoaError::Storage(e.to_string())
    }
}
