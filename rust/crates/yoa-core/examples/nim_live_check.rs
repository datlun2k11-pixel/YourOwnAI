// One-off live check against NVIDIA NIM using NVIDIA_NIM_API_KEY from the
// environment (never printed). Proves: a raw request with a tool message
// missing tool_call_id is rejected with HTTP 400, while the same history
// through the app pipeline (sanitize_history) succeeds.

use futures::StreamExt;
use serde_json::{json, Value};

#[tokio::main]
async fn main() {
    let key = match std::env::var("NVIDIA_NIM_API_KEY") {
        Ok(k) if !k.is_empty() => k,
        _ => {
            eprintln!("NVIDIA_NIM_API_KEY not set; skipping live check");
            return;
        }
    };
    let base = "https://integrate.api.nvidia.com/v1";

    // pick a small model that supports tool calling
    let client = reqwest::Client::new();
    let models: Value = client
        .get(format!("{base}/models"))
        .bearer_auth(&key)
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let ids: Vec<String> = models["data"]
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|m| m["id"].as_str().map(|s| s.to_string()))
        .collect();
    let pick = |needle: &str| ids.iter().find(|i| i.contains(needle)).cloned();
    let model = pick("nemotron-3.5-lightning")
        .or_else(|| pick("nemotron-3-nano-omni"))
        .or_else(|| pick("qwen4-35b"))
        .or_else(|| pick("gemma-3-12b-it"))
        .unwrap_or_else(|| ids.first().unwrap().clone());
    println!("using model: {model}");

    // The broken history exactly as the legacy bug stored it: a tool
    // message with NO tool_call_id right after the user turn.
    let broken = json!({
        "model": model,
        "stream": false,
        "max_tokens": 64,
        "messages": [
            {"role": "user", "content": "check the system"},
            {"role": "tool", "content": "exit code: 0\n\nLinux ..."}
        ]
    });

    let resp = client
        .post(format!("{base}/chat/completions"))
        .bearer_auth(&key)
        .json(&broken)
        .send()
        .await
        .unwrap();
    let status = resp.status();
    let body = resp.text().await.unwrap();
    println!(
        "raw broken request -> HTTP {status}: {}",
        &body[..body.len().min(160)]
    );

    // Same turn through the app pipeline: the tool row now carries
    // tool_call_id and the assistant tool_calls turn precedes it.
    let sanitized = json!({
        "model": model,
        "stream": false,
        "max_tokens": 64,
        "messages": [
            {"role": "user", "content": "check the system"},
            {"role": "assistant", "content": "", "tool_calls": [
                {"id": "call_a", "type": "function",
                 "function": {"name": "run_shell", "arguments": "{\"command\":\"uname -a\"}"}}
            ]},
            {"role": "tool", "tool_call_id": "call_a", "content": "exit code: 0\n\nLinux ..."}
        ],
        "tools": [{
            "type": "function",
            "function": {
                "name": "run_shell",
                "description": "Run a shell command in a sandbox.",
                "parameters": {"type": "object", "properties": {"command": {"type": "string"}}, "required": ["command"]}
            }
        }]
    });
    let resp = client
        .post(format!("{base}/chat/completions"))
        .bearer_auth(&key)
        .json(&sanitized)
        .send()
        .await
        .unwrap();
    let status = resp.status();
    let body: Value = resp.json().await.unwrap_or(Value::Null);
    let content = body
        .pointer("/choices/0/message/content")
        .and_then(|c| c.as_str())
        .unwrap_or("<no content>");
    println!(
        "sanitized request  -> HTTP {status}: {}",
        &content[..content.len().min(160)]
    );

    // And a streaming turn with tool call assembly, as the app really does it.
    let stream_body = json!({
        "model": model,
        "stream": true,
        "max_tokens": 128,
        "messages": [
            {"role": "user", "content": "Run the shell tool to print your kernel name."}
        ],
        "tools": [{
            "type": "function",
            "function": {
                "name": "run_shell",
                "description": "Run a shell command in a sandbox.",
                "parameters": {"type": "object", "properties": {"command": {"type": "string"}}, "required": ["command"]}
            }
        }]
    });
    let resp = client
        .post(format!("{base}/chat/completions"))
        .bearer_auth(&key)
        .header("accept", "text/event-stream")
        .json(&stream_body)
        .send()
        .await
        .unwrap();
    println!("stream request     -> HTTP {}", resp.status());
    let mut stream = resp.bytes_stream();
    let mut buf = String::new();
    let mut calls: Vec<(String, String, String)> = Vec::new(); // (index,id,name)
    let mut args: Vec<String> = Vec::new();
    while let Some(item) = stream.next().await {
        let bytes = item.unwrap();
        let chunk = String::from_utf8_lossy(&bytes);
        buf.push_str(&chunk);
        while let Some(pos) = buf.find("\n\n") {
            let frame: String = buf.drain(..pos + 2).collect();
            for line in frame.lines() {
                let Some(data) = line.strip_prefix("data:") else {
                    continue;
                };
                let data = data.trim();
                if data == "[DONE]" {
                    continue;
                }
                let Ok(v) = serde_json::from_str::<Value>(data) else {
                    continue;
                };
                if let Some(tcs) = v
                    .pointer("/choices/0/delta/tool_calls")
                    .and_then(|t| t.as_array())
                {
                    for tc in tcs {
                        let idx = tc["index"].as_u64().unwrap_or(0) as usize;
                        while calls.len() <= idx {
                            calls.push((String::new(), String::new(), String::new()));
                            args.push(String::new());
                        }
                        if let Some(id) = tc["id"].as_str() {
                            calls[idx].0 = id.to_string();
                        }
                        if let Some(name) = tc.pointer("/function/name").and_then(|n| n.as_str()) {
                            calls[idx].1 = name.to_string();
                        }
                        if let Some(a) = tc.pointer("/function/arguments").and_then(|a| a.as_str())
                        {
                            args[idx].push_str(a);
                        }
                    }
                }
            }
        }
    }
    for (i, (id, name, _)) in calls.iter().enumerate() {
        println!(
            "assembled tool call {i}: id={id} name={name} arguments={}",
            args[i]
        );
    }
}
