// End-to-end against a mock OpenAI-compatible server: one turn with two
// parallel tool calls, tool results persisted, then the continuation turn.
// Asserts the second request is valid — every tool message carries the
// tool_call_id of the preceding assistant tool_calls, in order.

use std::io::{Read, Write};
use std::sync::{Arc, Mutex};

use serde_json::{json, Value};

use yoa_core::client::{self, StreamSink};
use yoa_core::config::ProviderProfile;
use yoa_core::storage::Db;

#[derive(Default)]
struct Collector;

impl StreamSink for Collector {
    fn on_delta(&self, _text: &str) {}
}

const SSE_TOOL_CALLS: &str = concat!(
    r#"data: {"choices":[{"index":0,"delta":{"role":"assistant","tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"run_shell","arguments":""}}]}}]}"#,
    "\n\n",
    r#"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"call_b","type":"function","function":{"name":"run_shell","arguments":"{\"co"}}]}}]}"#,
    "\n\n",
    r#"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"command\":\"uname -a\"}"}}]}}]}"#,
    "\n\n",
    r#"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"function":{"arguments":"mmand\":\"df -h\"}"}}]}}]}"#,
    "\n\n",
    r#"data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}"#,
    "\n\n",
    "data: [DONE]\n\n",
);

const SSE_FINAL: &str = concat!(
    r#"data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"Both checks are done."}}]}"#,
    "\n\n",
    r#"data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#,
    "\n\n",
    "data: [DONE]\n\n",
);

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn tool_round_trip_produces_valid_second_request() {
    let requests: Arc<Mutex<Vec<Value>>> = Arc::new(Mutex::new(Vec::new()));
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = listener.local_addr().unwrap();
    let reqs = Arc::clone(&requests);
    let _server = std::thread::spawn(move || {
        for (i, stream) in listener.incoming().enumerate() {
            let mut sock = stream.unwrap();
            let head = {
                let mut buf = Vec::new();
                let mut byte = [0u8; 1];
                loop {
                    match sock.read(&mut byte) {
                        Ok(0) | Err(_) => break,
                        Ok(_) => {
                            buf.push(byte[0]);
                            if buf.ends_with(b"\r\n\r\n") {
                                break;
                            }
                        }
                    }
                }
                String::from_utf8_lossy(&buf).into_owned()
            };
            let len: usize = head
                .lines()
                .find_map(|l| {
                    l.to_ascii_lowercase()
                        .strip_prefix("content-length:")
                        .and_then(|v| v.trim().parse().ok())
                })
                .unwrap_or(0);
            let mut body = vec![0u8; len];
            if len > 0 {
                sock.read_exact(&mut body).ok();
            }
            reqs.lock()
                .unwrap()
                .push(serde_json::from_slice(&body).unwrap_or(Value::Null));
            let sse = if i == 0 { SSE_TOOL_CALLS } else { SSE_FINAL };
            let http = format!(
                "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{}",
                sse.len(),
                sse
            );
            sock.write_all(http.as_bytes()).unwrap();
            sock.flush().unwrap();
        }
    });

    let profile = ProviderProfile {
        id: "p1".into(),
        name: "mock".into(),
        base_url: format!("http://{addr}/v1"),
        model: "mock-model".into(),
        api_key: "sk-test".into(),
        temperature: 0.7,
        top_p: None,
        max_tokens: None,
        system_prompt: None,
        stream: true,
    };

    let db = temp_db();
    let conv = db.create_conversation(None).unwrap();
    db.append_message(&conv, "user", "check cpu and disk", None, None, None, None)
        .unwrap();

    // Turn 1: model asks for two parallel tool calls.
    let history = db.get_messages(&conv).unwrap();
    let collector = Collector;
    let mut content = String::new();
    let mut reasoning = String::new();
    let mut calls = Vec::new();
    client::stream_chat(
        &profile,
        &history,
        &mut content,
        &mut calls,
        &collector,
        Some(&[client::run_shell_tool_spec()]),
        &mut reasoning,
        None,
    )
    .await
    .unwrap();
    assert_eq!(calls.len(), 2);
    assert_eq!(calls[0].id, "call_a");
    assert_eq!(calls[0].arguments_json, r#"{"command":"uname -a"}"#);
    assert_eq!(calls[1].id, "call_b");
    assert_eq!(calls[1].arguments_json, r#"{"command":"df -h"}"#);

    // Persist the assistant tool_calls turn + one tool result per call —
    // exactly what the app does between turns.
    let calls_json = serde_json::to_string(
        &calls
            .iter()
            .map(|c| {
                json!({
                    "id": c.id, "type": "function",
                    "function": {"name": c.name, "arguments": c.arguments_json}
                })
            })
            .collect::<Vec<_>>(),
    )
    .unwrap();
    db.append_message(&conv, "assistant", "", Some(&calls_json), None, None, None)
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

    // Turn 2: the continuation request must be valid.
    let history = db.get_messages(&conv).unwrap();
    let mut calls2 = Vec::new();
    let mut content2 = String::new();
    client::stream_chat(
        &profile,
        &history,
        &mut content2,
        &mut calls2,
        &collector,
        Some(&[client::run_shell_tool_spec()]),
        &mut reasoning,
        None,
    )
    .await
    .unwrap();
    assert!(calls2.is_empty());
    assert_eq!(content2, "Both checks are done.");

    let reqs = requests.lock().unwrap().clone();
    assert_eq!(reqs.len(), 2);
    let msgs0 = reqs[0]["messages"].as_array().unwrap();
    assert!(msgs0.iter().all(|m| m["role"] != "tool"));
    let msgs1 = reqs[1]["messages"].as_array().unwrap();
    let assistant = msgs1
        .iter()
        .position(|m| m["role"] == "assistant" && m.get("tool_calls").is_some())
        .expect("assistant tool_calls turn in second request");
    assert_eq!(msgs1[assistant + 1]["role"], "tool");
    assert_eq!(msgs1[assistant + 1]["tool_call_id"], "call_a");
    assert!(msgs1[assistant + 1]["content"].is_string());
    assert_eq!(msgs1[assistant + 2]["role"], "tool");
    assert_eq!(msgs1[assistant + 2]["tool_call_id"], "call_b");
    // every tool message ids match the assistant's tool_calls
    let ids: Vec<&str> = msgs1[assistant]["tool_calls"]
        .as_array()
        .unwrap()
        .iter()
        .map(|c| c["id"].as_str().unwrap())
        .collect();
    assert_eq!(ids, vec!["call_a", "call_b"]);

    drop(db);
    // the server thread is detached: joining would block forever because
    // the listener loop never returns; the process exit reaps it
}

fn temp_db() -> Db {
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let n = COUNTER.fetch_add(1, Ordering::SeqCst);
    let path = std::env::temp_dir().join(format!(
        "yoa-mock-test-{}-{}-{}.sqlite3",
        std::process::id(),
        n,
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0)
    ));
    Db::open(path.to_str().unwrap()).unwrap()
}
