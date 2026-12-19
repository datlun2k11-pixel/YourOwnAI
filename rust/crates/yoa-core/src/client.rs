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
            // tool rows are M5; skip them in v1 requests
            "user" | "assistant" => {
                out.push(json!({"role": m.role, "content": m.content}));
            }
            _ => {}
        }
    }
    out
}

fn request_body(profile: &ProviderProfile, history: &[ChatMessage]) -> Value {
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

/// A parsed chat.completion.chunk delta (subset we care about in M1).
#[derive(Debug, Default, PartialEq)]
pub struct ChunkDelta {
    pub content: Option<String>,
    pub role: Option<String>,
    pub finish_reason: Option<String>,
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
    let role = delta
        .and_then(|d| d.get("role"))
        .and_then(|r| r.as_str())
        .map(|s| s.to_string());
    let finish_reason = first
        .get("finish_reason")
        .and_then(|f| f.as_str())
        .map(|s| s.to_string());
    if content.is_none() && role.is_none() && finish_reason.is_none() {
        return Ok(None);
    }
    Ok(Some(ChunkDelta {
        content,
        role,
        finish_reason,
    }))
}

// ---------- streaming call ----------

pub async fn stream_chat(
    profile: &ProviderProfile,
    history: &[ChatMessage],
    content_out: &mut String,
    sink: &dyn StreamSink,
) -> Result<(), YoaError> {
    profile.validate()?;
    let client = http_client()?;

    if !profile.stream {
        // Non-streaming mode: one request, deliver as a single delta.
        let body = request_body(profile, history);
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
        let content = v
            .pointer("/choices/0/message/content")
            .and_then(|c| c.as_str())
            .unwrap_or_default()
            .to_string();
        sink.on_delta(&content);
        *content_out = content;
        return Ok(());
    }

    let body = request_body(profile, history);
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

    let mut stream = resp.bytes_stream();
    let mut parser = SseParser::default();
    while let Some(item) = stream.next().await {
        let bytes = item.map_err(|e| YoaError::Network(e.to_string()))?;
        let chunk = String::from_utf8_lossy(&bytes);
        for event in parser.push(&chunk) {
            match event {
                SseEvent::Done => return Ok(()),
                SseEvent::Data(data) => {
                    if let Some(delta) = parse_chunk(&data)? {
                        if let Some(text) = &delta.content {
                            if !text.is_empty() {
                                sink.on_delta(text);
                                content_out.push_str(text);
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
    Ok(())
}

// ---------- models ----------

pub async fn fetch_models(profile: &ProviderProfile) -> Result<Vec<String>, YoaError> {
    profile.validate()?;
    let client = http_client()?;
    let resp = client
        .get(profile.models_url())
        .bearer_auth(&profile.api_key)
        .timeout(Duration::from_secs(20))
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
    let ids: Vec<String> = if let Some(arr) = v.get("data").and_then(|d| d.as_array()) {
        arr.iter()
            .filter_map(|m| m.get("id").and_then(|i| i.as_str()).map(|s| s.to_string()))
            .collect()
    } else if let Some(arr) = v.as_array() {
        arr.iter()
            .filter_map(|m| m.get("id").and_then(|i| i.as_str()).map(|s| s.to_string()))
            .collect()
    } else {
        Vec::new()
    };
    Ok(ids)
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
            created_at: 1.0,
        }];
        let body = request_body(&profile(), &history);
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
}
