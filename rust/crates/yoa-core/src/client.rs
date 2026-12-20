// OpenAI-compatible chat client: streaming SSE + models listing.
// Parsing is split into pure functions so it can be unit-tested without
// network or runtime.

use std::time::Duration;

use futures::StreamExt;
use serde_json::{json, Value};

use crate::config::ProviderProfile;
use crate::error::YoaError;
use crate::storage::ChatMessage;

/// Receiver of incremental assistant text. Kept as a trait so both the
/// UniFFI callback adapter and tests can drive it.
pub trait StreamSink: Sync {
    fn on_delta(&self, text: &str);
    /// A reasoning (chain-of-thought) delta, pass 4.
    fn on_reasoning(&self, _text: &str) {}
    /// A tool call the model requested (M5). Fired as soon as assembled.
    fn on_tool_call(&self, _id: &str, _name: &str, _arguments_json: &str) {}
}

// ---------- request building ----------

fn api_messages(history: &[ChatMessage], system_prompt: Option<&str>) -> Vec<Value> {
    let mut out = Vec::new();
    if let Some(sys) = system_prompt {
        if !sys.trim().is_empty() {
            out.push(json!({"role": "system", "content": sys}));
        }
    }
    for m in history {
        match m.role.as_str() {
            "user" | "assistant" => {
                let mut msg = json!({"role": m.role, "content": m.content});
                if let Some(tj) = &m.tool_calls_json {
                    if let Ok(calls) = serde_json::from_str::<Vec<Value>>(tj) {
                        msg["tool_calls"] = Value::Array(calls);
                    }
                }
                out.push(msg);
            }
            "tool" => {
                let mut msg = json!({"role": "tool", "content": m.content});
                if let Some(tc) = &m.tool_call_id {
                    msg["tool_call_id"] = json!(tc);
                }
                out.push(msg);
            }
            _ => {}
        }
    }
    out
}

/// OpenAI-style `run_shell` tool definition (M5). Enabled per request.
pub fn run_shell_tool_spec() -> Value {
    json!({
        "type": "function",
        "function": {
            "name": "run_shell",
            "description": "Run a shell command inside the app's sandboxed Alpine Linux (aarch64, busybox) guest. Use for inspecting files, text processing, and quick computation. Prefer safe, non-destructive commands.",
            "parameters": {
                "type": "object",
                "properties": {
                    "command": {"type": "string", "description": "The /bin/sh command to run"}
                },
                "required": ["command"]
            }
        }
    })
}

fn request_body(
    profile: &ProviderProfile,
    history: &[ChatMessage],
    tools: Option<&[Value]>,
    thinking: Option<&str>,
) -> Value {
    let mut body = json!({
        "model": profile.model,
        "messages": api_messages(history, profile.system_prompt.as_deref()),
        "stream": profile.stream,
        "temperature": profile.temperature,
    });
    if let Some(tp) = profile.top_p {
        body["top_p"] = json!(tp);
    }
    if let Some(mt) = profile.max_tokens {
        body["max_tokens"] = json!(mt);
    }
    if let Some(effort) = thinking {
        // OpenAI-style reasoning effort; providers that ignore it are fine,
        // it is only sent when the user turned thinking on (pass 4).
        body["reasoning_effort"] = json!(effort);
    }
    if let Some(tools) = tools {
        if !tools.is_empty() {
            body["tools"] = json!(tools);
            body["tool_choice"] = json!("auto");
        }
    }
    body
}

fn http_client() -> Result<reqwest::Client, YoaError> {
    reqwest::Client::builder()
        .connect_timeout(Duration::from_secs(15))
        .read_timeout(Duration::from_secs(60))
        .build()
        .map_err(|e| YoaError::Network(e.to_string()))
}

// ---------- SSE parsing (pure) ----------

/// One SSE event: the payload of a `data:` line, or Done for the sentinel.
#[derive(Debug, PartialEq)]
pub enum SseEvent {
    Data(String),
    Done,
}

/// Incremental SSE frame parser. Feed raw bytes; pull complete events.
/// Tolerates CRLF, multi-line data fields, and comment lines (`: keep-alive`).
#[derive(Default)]
pub struct SseParser {
    buffer: String,
    data_lines: Vec<String>,
}

impl SseParser {
    pub fn push(&mut self, chunk: &str) -> Vec<SseEvent> {
        self.buffer.push_str(chunk);
        let mut events = Vec::new();
        while let Some(pos) = find_line_end(&self.buffer) {
            let line: String = self.buffer.drain(..pos).collect();
            let line = line.trim_end_matches(['\r', '\n']);
            if line.is_empty() {
                // blank line dispatches the current event
                if !self.data_lines.is_empty() {
                    let data = self.data_lines.join("\n");
                    self.data_lines.clear();
                    if data.trim() == "[DONE]" {
                        events.push(SseEvent::Done);
                    } else {
                        events.push(SseEvent::Data(data));
                    }
                }
            } else if let Some(rest) = line.strip_prefix("data:") {
                self.data_lines
                    .push(rest.strip_prefix(' ').unwrap_or(rest).to_string());
            }
            // ignore other fields (event:, id:, retry:) and comments (": ping")
        }
        events
    }
}

fn find_line_end(s: &str) -> Option<usize> {
    s.find('\n').map(|i| i + 1)
}

/// A parsed chat.completion.chunk delta (subset we care about).
#[derive(Debug, Default, PartialEq)]
pub struct ChunkDelta {
    pub content: Option<String>,
    /// Chain-of-thought delta: `reasoning_content` (DeepSeek) or `reasoning`
    /// (OpenRouter-style).
    pub reasoning: Option<String>,
    pub role: Option<String>,
    pub finish_reason: Option<String>,
    pub tool_calls: Vec<ToolCallDelta>,
}

/// One incremental tool_calls entry from a streaming delta.
#[derive(Debug, Default, PartialEq)]
pub struct ToolCallDelta {
    pub index: usize,
    pub id: Option<String>,
    pub name: Option<String>,
    pub arguments: Option<String>,
}

/// A fully assembled tool call requested by the model (M5).
#[derive(Debug, Clone, PartialEq)]
pub struct ToolCallRequest {
    pub id: String,
    pub name: String,
    pub arguments_json: String,
}

/// Parse one `data:` payload into a delta. Returns Ok(None) for frames with
/// no choices (usage frames, ping frames, some proxies send those).
pub fn parse_chunk(data: &str) -> Result<Option<ChunkDelta>, YoaError> {
    let v: Value = serde_json::from_str(data)
        .map_err(|e| YoaError::Api(format!("bad chunk JSON: {e}: {data:.100}")))?;
    if let Some(err) = v.get("error") {
        let msg = err
            .get("message")
            .and_then(|m| m.as_str())
            .unwrap_or("unknown error");
        return Err(YoaError::Api(msg.to_string()));
    }
    let Some(choices) = v.get("choices").and_then(|c| c.as_array()) else {
        return Ok(None);
    };
    let first = choices.first();
    let Some(first) = first else {
        return Ok(None);
    };
    let delta = first.get("delta");
    let content = delta
        .and_then(|d| d.get("content"))
        .and_then(|c| c.as_str())
        .map(|s| s.to_string());
    let reasoning = delta
        .and_then(|d| d.get("reasoning_content").or_else(|| d.get("reasoning")))
        .and_then(|c| c.as_str())
        .map(|s| s.to_string());
    let role = delta
        .and_then(|d| d.get("role"))
        .and_then(|r| r.as_str())
        .map(|s| s.to_string());
    let finish_reason = first
        .get("finish_reason")
        .and_then(|f| f.as_str())
        .map(|s| s.to_string());
    let tool_calls = delta
        .and_then(|d| d.get("tool_calls"))
        .and_then(|t| t.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|t| {
                    let index = t.get("index").and_then(|i| i.as_u64()).unwrap_or(0) as usize;
                    let id = t.get("id").and_then(|i| i.as_str()).map(|s| s.to_string());
                    let function = t.get("function");
                    let name = function
                        .and_then(|f| f.get("name"))
                        .and_then(|n| n.as_str())
                        .map(|s| s.to_string());
                    let arguments = function
                        .and_then(|f| f.get("arguments"))
                        .and_then(|a| a.as_str())
                        .map(|s| s.to_string());
                    if id.is_none() && name.is_none() && arguments.is_none() {
                        None
                    } else {
                        Some(ToolCallDelta {
                            index,
                            id,
                            name,
                            arguments,
                        })
                    }
                })
                .collect::<Vec<_>>()
        })
        .unwrap_or_default();
    if content.is_none()
        && reasoning.is_none()
        && role.is_none()
        && finish_reason.is_none()
        && tool_calls.is_empty()
    {
        return Ok(None);
    }
    Ok(Some(ChunkDelta {
        content,
        reasoning,
        role,
        finish_reason,
        tool_calls,
    }))
}

// ---------- streaming call ----------

#[allow(clippy::too_many_arguments)]
pub async fn stream_chat(
    profile: &ProviderProfile,
    history: &[ChatMessage],
    content_out: &mut String,
    tool_calls_out: &mut Vec<ToolCallRequest>,
    sink: &dyn StreamSink,
    tools: Option<&[Value]>,
    reasoning_out: &mut String,
    thinking: Option<&str>,
) -> Result<(), YoaError> {
    profile.validate()?;
    let client = http_client()?;

    if !profile.stream {
        // Non-streaming mode: one request, deliver as a single delta.
        let body = request_body(profile, history, tools, thinking);
        let resp = client
            .post(profile.completions_url())
            .bearer_auth(&profile.api_key)
            .json(&body)
            .send()
            .await
            .map_err(|e| YoaError::Network(e.to_string()))?;
        let status = resp.status();
        let text = resp
            .text()
            .await
            .map_err(|e| YoaError::Network(e.to_string()))?;
        if !status.is_success() {
            return Err(YoaError::Api(format!(
                "HTTP {status}: {}",
                truncate(&text, 400)
            )));
        }
        let v: Value = serde_json::from_str(&text)
            .map_err(|e| YoaError::Api(format!("bad response JSON: {e}")))?;
        let message = v.pointer("/choices/0/message");
        let content = message
            .and_then(|m| m.get("content"))
            .and_then(|c| c.as_str())
            .unwrap_or_default()
            .to_string();
        if let Some(reasoning) = message
            .and_then(|m| m.get("reasoning_content"))
            .and_then(|c| c.as_str())
        {
            sink.on_reasoning(reasoning);
            reasoning_out.push_str(reasoning);
        }
        if let Some(calls) = message
            .and_then(|m| m.get("tool_calls"))
            .and_then(|t| t.as_array())
        {
            for call in calls {
                if let Some(req) = assemble_tool_call(
                    call.get("id").and_then(|i| i.as_str()).unwrap_or(""),
                    call.pointer("/function/name").and_then(|n| n.as_str()),
                    call.pointer("/function/arguments").and_then(|a| a.as_str()),
                ) {
                    sink.on_tool_call(&req.id, &req.name, &req.arguments_json);
                    tool_calls_out.push(req);
                }
            }
        }
        let mut think = ThinkTagState::default();
        let mut clean = String::new();
        let mut reason = String::new();
        for out in think.feed(&content) {
            match out {
                ThinkOut::Reasoning(r) => reason.push_str(&r),
                ThinkOut::Content(c) => clean.push_str(&c),
            }
        }
        for out in think.finish() {
            match out {
                ThinkOut::Reasoning(r) => reason.push_str(&r),
                ThinkOut::Content(c) => clean.push_str(&c),
            }
        }
        if !reason.is_empty() {
            sink.on_reasoning(&reason);
            reasoning_out.push_str(&reason);
        }
        sink.on_delta(&clean);
        *content_out = clean;
        return Ok(());
    }

    let body = request_body(profile, history, tools, thinking);
    let resp = client
        .post(profile.completions_url())
        .bearer_auth(&profile.api_key)
        .header("accept", "text/event-stream")
        .json(&body)
        .send()
        .await
        .map_err(|e| YoaError::Network(e.to_string()))?;

    let status = resp.status();
    if !status.is_success() {
        let text = resp
            .text()
            .await
            .unwrap_or_else(|_| "<unreadable body>".into());
        return Err(YoaError::Api(format!(
            "HTTP {status}: {}",
            truncate(&text, 400)
        )));
    }

    // Accumulates streaming tool_calls deltas keyed by their index.
    let mut pending_tools: Vec<(usize, Option<String>, Option<String>, String)> = Vec::new();
    // Strips inline <think>...</think> blocks emitted by models that ignore
    // reasoning_content (qwen3, deepseek-r1 templates...).
    let mut think_state = ThinkTagState::default();
    let mut stream = resp.bytes_stream();
    let mut parser = SseParser::default();
    'outer: while let Some(item) = stream.next().await {
        let bytes = item.map_err(|e| YoaError::Network(e.to_string()))?;
        let chunk = String::from_utf8_lossy(&bytes);
        for event in parser.push(&chunk) {
            match event {
                SseEvent::Done => break 'outer,
                SseEvent::Data(data) => {
                    if let Some(delta) = parse_chunk(&data)? {
                        if let Some(text) = &delta.reasoning {
                            if !text.is_empty() {
                                sink.on_reasoning(text);
                                reasoning_out.push_str(text);
                            }
                        }
                        if let Some(text) = &delta.content {
                            if !text.is_empty() {
                                for out in think_state.feed(text) {
                                    if let ThinkOut::Reasoning(r) = out {
                                        if !r.is_empty() {
                                            sink.on_reasoning(&r);
                                            reasoning_out.push_str(&r);
                                        }
                                    } else if let ThinkOut::Content(c) = out {
                                        if !c.is_empty() {
                                            sink.on_delta(&c);
                                            content_out.push_str(&c);
                                        }
                                    }
                                }
                            }
                        }
                        for tc in &delta.tool_calls {
                            match pending_tools.iter_mut().find(|(i, _, _, _)| *i == tc.index) {
                                Some(entry) => {
                                    if entry.1.is_none() {
                                        entry.1 = tc.id.clone();
                                    }
                                    if entry.2.is_none() {
                                        entry.2 = tc.name.clone();
                                    }
                                    entry.3.push_str(tc.arguments.as_deref().unwrap_or(""));
                                }
                                None => pending_tools.push((
                                    tc.index,
                                    tc.id.clone(),
                                    tc.name.clone(),
                                    tc.arguments.clone().unwrap_or_default(),
                                )),
                            }
                        }
                        if delta.finish_reason.is_some() {
                            // Most providers send [DONE] after; if they don't,
                            // the stream simply ends and we return Ok.
                        }
                    }
                }
            }
        }
    }
    for out in think_state.finish() {
        match out {
            ThinkOut::Reasoning(r) => {
                if !r.is_empty() {
                    sink.on_reasoning(&r);
                    reasoning_out.push_str(&r);
                }
            }
            ThinkOut::Content(c) => {
                if !c.is_empty() {
                    sink.on_delta(&c);
                    content_out.push_str(&c);
                }
            }
        }
    }
    for (_, id, name, args) in pending_tools {
        if let Some(req) = assemble_tool_call(&id.unwrap_or_default(), name.as_deref(), Some(&args))
        {
            sink.on_tool_call(&req.id, &req.name, &req.arguments_json);
            tool_calls_out.push(req);
        }
    }
    Ok(())
}

/// Builds a ToolCallRequest from id/name/arguments, skipping empty calls.
fn assemble_tool_call(
    id: &str,
    name: Option<&str>,
    arguments: Option<&str>,
) -> Option<ToolCallRequest> {
    let name = name?.to_string();
    Some(ToolCallRequest {
        id: if id.is_empty() {
            format!(
                "call_{}",
                std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .map(|d| d.subsec_nanos())
                    .unwrap_or(0)
            )
        } else {
            id.to_string()
        },
        name,
        arguments_json: arguments.unwrap_or("{}").to_string(),
    })
}

// ---------- models ----------

/// One /models entry: id plus optional owner metadata.
#[derive(Debug, Clone, PartialEq)]
pub struct ModelEntry {
    pub id: String,
    pub owned_by: Option<String>,
}

pub async fn fetch_model_entries(profile: &ProviderProfile) -> Result<Vec<ModelEntry>, YoaError> {
    profile.validate()?;
    let client = http_client()?;
    let resp = client
        .get(profile.models_url())
        .bearer_auth(&profile.api_key)
        .timeout(Duration::from_secs(10))
        .send()
        .await
        .map_err(|e| YoaError::Network(e.to_string()))?;
    let status = resp.status();
    let text = resp
        .text()
        .await
        .map_err(|e| YoaError::Network(e.to_string()))?;
    if !status.is_success() {
        return Err(YoaError::Api(format!(
            "HTTP {status}: {}",
            truncate(&text, 400)
        )));
    }
    let v: Value =
        serde_json::from_str(&text).map_err(|e| YoaError::Api(format!("bad models JSON: {e}")))?;
    // OpenAI shape: {"data": [{"id": ...}]}; some proxies return bare arrays.
    let arr = v
        .get("data")
        .and_then(|d| d.as_array())
        .or_else(|| v.as_array())
        .cloned()
        .unwrap_or_default();
    let entries: Vec<ModelEntry> = arr
        .iter()
        .filter_map(|m| {
            let id = m.get("id").and_then(|i| i.as_str())?.to_string();
            let owned_by = m
                .get("owned_by")
                .and_then(|o| o.as_str())
                .map(|s| s.to_string());
            Some(ModelEntry { id, owned_by })
        })
        .collect();
    Ok(entries)
}

pub async fn fetch_models(profile: &ProviderProfile) -> Result<Vec<String>, YoaError> {
    Ok(fetch_model_entries(profile)
        .await?
        .into_iter()
        .map(|e| e.id)
        .collect())
}

/// One-shot (non-streaming) summarization for the memory engine (M4).
pub async fn summarize_conversation(
    profile: &ProviderProfile,
    history: &[ChatMessage],
) -> Result<String, YoaError> {
    profile.validate()?;
    let client = http_client()?;
    let mut body = request_body(profile, history, None, None);
    let mut msgs = body["messages"].as_array().cloned().unwrap_or_default();
    msgs.insert(
        0,
        json!({"role": "system", "content": "Summarize the durable facts and preferences about the user from this conversation as short bullet points, one fact per line starting with '- '. Omit trivia, greetings and one-off task details. Output only the bullet list."}),
    );
    body["messages"] = Value::Array(msgs);
    body["stream"] = json!(false);
    let resp = client
        .post(profile.completions_url())
        .bearer_auth(&profile.api_key)
        .json(&body)
        .send()
        .await
        .map_err(|e| YoaError::Network(e.to_string()))?;
    let status = resp.status();
    let text = resp
        .text()
        .await
        .map_err(|e| YoaError::Network(e.to_string()))?;
    if !status.is_success() {
        return Err(YoaError::Api(format!(
            "HTTP {status}: {}",
            truncate(&text, 400)
        )));
    }
    let v: Value =
        serde_json::from_str(&text).map_err(|e| YoaError::Api(format!("bad JSON: {e}")))?;
    Ok(v.pointer("/choices/0/message/content")
        .and_then(|c| c.as_str())
        .unwrap_or_default()
        .to_string())
}

fn truncate(s: &str, max: usize) -> String {
    if s.len() <= max {
        s.to_string()
    } else {
        let mut end = max;
        while end > 0 && !s.is_char_boundary(end) {
            end -= 1;
        }
        format!("{}…", &s[..end])
    }
}

// ---------- inline think-tag stripper (pass 4) ----------

const THINK_OPEN: &str = concat!("<th", "inking>");
const THINK_CLOSE: &str = concat!("</th", "inking>");

/// Strips inline think-tag blocks from content deltas of models that emit
/// chain-of-thought inside the content stream instead of a dedicated
/// reasoning field. Feed content chunks; yields reclassified pieces.
/// Tags split across chunk boundaries are held back and flushed at stream end.
#[derive(Default)]
pub struct ThinkTagState {
    inside: bool,
    buffer: String,
}

/// Reclassified output piece from ThinkTagState.
#[derive(Debug, PartialEq)]
pub enum ThinkOut {
    Reasoning(String),
    Content(String),
}

impl ThinkTagState {
    pub fn feed(&mut self, text: &str) -> Vec<ThinkOut> {
        self.buffer.push_str(text);
        let mut out = Vec::new();
        loop {
            if self.inside {
                match self.buffer.find(THINK_CLOSE) {
                    Some(end) => {
                        let reasoning: String = self.buffer.drain(..end).collect();
                        if !reasoning.is_empty() {
                            out.push(ThinkOut::Reasoning(reasoning));
                        }
                        self.buffer.drain(..THINK_CLOSE.len());
                        self.inside = false;
                    }
                    None => {
                        let hold = partial_suffix_len(&self.buffer, THINK_CLOSE);
                        let keep = self.buffer.len().saturating_sub(hold);
                        let rest: String = self.buffer.drain(..keep).collect();
                        if !rest.is_empty() {
                            out.push(ThinkOut::Reasoning(rest));
                        }
                        break;
                    }
                }
            } else {
                match self.buffer.find(THINK_OPEN) {
                    Some(pos) => {
                        let content: String = self.buffer.drain(..pos).collect();
                        if !content.is_empty() {
                            out.push(ThinkOut::Content(content));
                        }
                        self.buffer.drain(..THINK_OPEN.len());
                        self.inside = true;
                    }
                    None => {
                        let hold = partial_suffix_len(&self.buffer, THINK_OPEN);
                        let keep = self.buffer.len().saturating_sub(hold);
                        let rest: String = self.buffer.drain(..keep).collect();
                        if !rest.is_empty() {
                            out.push(ThinkOut::Content(rest));
                        }
                        break;
                    }
                }
            }
        }
        out
    }

    /// Flush trailing buffered text at stream end.
    pub fn finish(&mut self) -> Vec<ThinkOut> {
        if self.buffer.is_empty() {
            self.inside = false;
            return Vec::new();
        }
        let was_inside = self.inside;
        let rest = std::mem::take(&mut self.buffer);
        self.inside = false;
        vec![if was_inside {
            ThinkOut::Reasoning(rest)
        } else {
            ThinkOut::Content(rest)
        }]
    }
}

/// Length of the longest suffix of `s` that is a prefix of `tag` (so a tag
/// split across chunk boundaries is not emitted early).
fn partial_suffix_len(s: &str, tag: &str) -> usize {
    let bytes = s.as_bytes();
    let max = tag.len().saturating_sub(1).min(bytes.len());
    for n in (1..=max).rev() {
        if s.ends_with(&tag[..n]) {
            return n;
        }
    }
    0
}

// ---------- tests ----------

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::ProviderProfile;

    fn profile() -> ProviderProfile {
        ProviderProfile {
            id: "p1".into(),
            name: "Test".into(),
            base_url: "https://example.com/v1".into(),
            model: "gpt-test".into(),
            api_key: "sk-test".into(),
            temperature: 0.7,
            top_p: None,
            max_tokens: None,
            system_prompt: Some("You are helpful.".into()),
            stream: true,
        }
    }

    #[test]
    fn request_body_shape() {
        let history = vec![ChatMessage {
            id: "1".into(),
            conversation_id: "c".into(),
            role: "user".into(),
            content: "hi".into(),
            tool_calls_json: None,
            tool_call_id: None,
            reasoning: None,
            created_at: 1.0,
        }];
        let body = request_body(&profile(), &history, None, None);
        assert_eq!(body["model"], "gpt-test");
        assert_eq!(body["stream"], true);
        let msgs = body["messages"].as_array().unwrap();
        assert_eq!(msgs.len(), 2);
        assert_eq!(msgs[0]["role"], "system");
        assert_eq!(msgs[1]["content"], "hi");
    }

    #[test]
    fn sse_parses_incremental_and_multiline() {
        let mut p = SseParser::default();
        // split mid-frame across pushes
        let e1 = p.push("data: {\"a\":1}\n\ndata: [DO");
        assert_eq!(e1, vec![SseEvent::Data("{\"a\":1}".to_string())]);
        let e2 = p.push("NE]\n\n: keep-alive\n\n");
        assert_eq!(e2, vec![SseEvent::Done]);
    }

    #[test]
    fn sse_handles_crlf_and_comments() {
        let mut p = SseParser::default();
        let events = p.push(": ping\r\n\r\ndata: {\"x\":true}\r\n\r\n");
        assert_eq!(events, vec![SseEvent::Data("{\"x\":true}".to_string())]);
    }

    #[test]
    fn sse_data_field_space_optional() {
        let mut p = SseParser::default();
        let events = p.push("data:abc\n\n");
        assert_eq!(events, vec![SseEvent::Data("abc".to_string())]);
    }

    #[test]
    fn chunk_parse_content_delta() {
        let d = r#"{"id":"1","choices":[{"index":0,"delta":{"content":"Hello"},"finish_reason":null}]}"#;
        let c = parse_chunk(d).unwrap().unwrap();
        assert_eq!(c.content.as_deref(), Some("Hello"));
    }

    #[test]
    fn chunk_parse_role_only() {
        let d = r#"{"choices":[{"delta":{"role":"assistant"},"finish_reason":null}]}"#;
        let c = parse_chunk(d).unwrap().unwrap();
        assert_eq!(c.role.as_deref(), Some("assistant"));
    }

    #[test]
    fn chunk_parse_empty_frame_is_none() {
        let d = r#"{"choices":[],"usage":{"total_tokens":10}}"#;
        assert!(parse_chunk(d).unwrap().is_none());
    }

    #[test]
    fn chunk_parse_api_error() {
        let d = r#"{"error":{"message":"bad key"}}"#;
        let err = parse_chunk(d).unwrap_err();
        assert!(err.to_string().contains("bad key"));
    }

    #[test]
    fn profile_validation_rejects_bad_url() {
        let mut p = profile();
        p.base_url = "example.com".into();
        assert!(p.validate().is_err());
        p.base_url = "https://example.com/v1".into();
        p.model = String::new();
        assert!(p.validate().is_err());
    }

    #[test]
    fn urls_are_trimmed() {
        let mut p = profile();
        p.base_url = "https://example.com/v1/".into();
        assert_eq!(
            p.completions_url(),
            "https://example.com/v1/chat/completions"
        );
        assert_eq!(p.models_url(), "https://example.com/v1/models");
    }

    #[test]
    fn parse_chunk_extracts_tool_call_deltas() {
        let d = r#"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1","function":{"name":"run_shell","arguments":"{\"co"}}]}}]}"#;
        let delta = parse_chunk(d).unwrap().unwrap();
        assert_eq!(delta.tool_calls.len(), 1);
        assert_eq!(delta.tool_calls[0].id.as_deref(), Some("call_1"));
        assert_eq!(delta.tool_calls[0].name.as_deref(), Some("run_shell"));
        assert_eq!(delta.tool_calls[0].arguments.as_deref(), Some("{\"co"));
    }

    #[test]
    fn api_messages_includes_tool_roundtrip() {
        let history = vec![
            ChatMessage {
                id: "1".into(),
                conversation_id: "c".into(),
                role: "assistant".into(),
                content: String::new(),
                tool_calls_json: Some(
                    r#"[{"id":"call_1","type":"function","function":{"name":"run_shell","arguments":"{\"command\":\"ls\"}"}}]"#
                        .into(),
                ),
                tool_call_id: None,
                reasoning: None,
                created_at: 1.0,
            },
            ChatMessage {
                id: "2".into(),
                conversation_id: "c".into(),
                role: "tool".into(),
                content: "total 0".into(),
                tool_calls_json: None,
                tool_call_id: Some("call_1".into()),
                reasoning: None,
                created_at: 2.0,
            },
        ];
        let msgs = api_messages(&history, None);
        assert_eq!(msgs.len(), 2);
        assert_eq!(msgs[0]["tool_calls"][0]["id"], "call_1");
        assert_eq!(msgs[1]["role"], "tool");
        assert_eq!(msgs[1]["tool_call_id"], "call_1");
    }

    #[test]
    fn run_shell_tool_spec_is_well_formed() {
        let spec = run_shell_tool_spec();
        assert_eq!(spec["type"], "function");
        assert_eq!(spec["function"]["name"], "run_shell");
        assert_eq!(spec["function"]["parameters"]["required"][0], "command");
    }

    #[test]
    fn parse_chunk_extracts_reasoning_delta() {
        let d = r#"{"choices":[{"index":0,"delta":{"reasoning_content":"step by step"}}]}"#;
        let delta = parse_chunk(d).unwrap().unwrap();
        assert_eq!(delta.reasoning.as_deref(), Some("step by step"));
        assert!(delta.content.is_none());

        let d = r#"{"choices":[{"index":0,"delta":{"reasoning":"deepseek style"}}]}"#;
        let delta = parse_chunk(d).unwrap().unwrap();
        assert_eq!(delta.reasoning.as_deref(), Some("deepseek style"));
    }

    #[test]
    fn think_tag_state_splits_reasoning_from_content() {
        let mut st = ThinkTagState::default();
        assert_eq!(
            st.feed("hello <thinking>"),
            vec![ThinkOut::Content("hello ".into())]
        );
        assert_eq!(
            st.feed("thoughts</thinking>"),
            vec![ThinkOut::Reasoning("thoughts".into())]
        );
        assert_eq!(
            st.feed(" trailing"),
            vec![ThinkOut::Content(" trailing".into())]
        );
        assert!(st.finish().is_empty());
    }

    #[test]
    fn think_tag_state_holds_split_tags_across_feeds() {
        let mut st = ThinkTagState::default();
        assert_eq!(st.feed("he<"), vec![ThinkOut::Content("he".into())]);
        assert_eq!(
            st.feed("thinking>reasoning here</th"),
            vec![ThinkOut::Reasoning("reasoning here".into())]
        );
        assert_eq!(
            st.feed("inking> after"),
            vec![ThinkOut::Content(" after".into())]
        );
        assert!(st.finish().is_empty());
    }

    #[test]
    fn think_tag_state_finishes_inside_reasoning() {
        let mut st = ThinkTagState::default();
        assert_eq!(
            st.feed("plain<thinking>unfinished"),
            vec![
                ThinkOut::Content("plain".into()),
                ThinkOut::Reasoning("unfinished".into()),
            ]
        );
        assert!(st.finish().is_empty());
        // a close tag split at the very end of the stream is flushed too
        let mut st2 = ThinkTagState::default();
        assert_eq!(
            st2.feed("<thinking>z</th"),
            vec![ThinkOut::Reasoning("z".into())]
        );
        assert_eq!(st2.finish(), vec![ThinkOut::Reasoning("</th".into())]);
    }

    #[test]
    fn think_tag_state_multiple_pairs_in_one_feed() {
        let mut st = ThinkTagState::default();
        assert_eq!(
            st.feed("a<thinking>1</thinking>b<thinking>2</thinking>c"),
            vec![
                ThinkOut::Content("a".into()),
                ThinkOut::Reasoning("1".into()),
                ThinkOut::Content("b".into()),
                ThinkOut::Reasoning("2".into()),
                ThinkOut::Content("c".into()),
            ]
        );
    }
}
