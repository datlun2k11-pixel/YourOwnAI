// Provider profile — connection settings for one OpenAI-compatible endpoint.
// The API key travels through this struct transiently (Swift injects it from
// the Keychain per call) but is never persisted by the Rust core.

use crate::error::YoaError;

#[derive(Debug, Clone, uniffi::Record)]
pub struct ProviderProfile {
    pub id: String,
    pub name: String,
    /// e.g. "https://api.openai.com/v1" — no trailing slash required.
    pub base_url: String,
    /// Model identifier sent as `model` in the request body.
    pub model: String,
    /// Injected from the Keychain at call time. Never logged, never stored.
    pub api_key: String,
    pub temperature: f64,
    pub top_p: Option<f64>,
    pub max_tokens: Option<u32>,
    /// Extra system prompt for this profile (M3 replaces this with the
    /// full instructions/persona stack).
    pub system_prompt: Option<String>,
    /// When false, requests are sent non-streaming (stream=false) and the
    /// reply is delivered as a single delta.
    pub stream: bool,
}

impl ProviderProfile {
    pub fn completions_url(&self) -> String {
        format!("{}/chat/completions", self.base_url.trim_end_matches('/'))
    }

    pub fn models_url(&self) -> String {
        format!("{}/models", self.base_url.trim_end_matches('/'))
    }

    /// Total message payload budget guard: reject absurd configs early.
    pub fn validate(&self) -> Result<(), YoaError> {
        if self.base_url.trim().is_empty() {
            return Err(YoaError::Config("base URL is empty".into()));
        }
        if !self.base_url.starts_with("http://") && !self.base_url.starts_with("https://") {
            return Err(YoaError::Config(
                "base URL must start with http(s)://".into(),
            ));
        }
        if self.model.trim().is_empty() {
            return Err(YoaError::Config("model name is empty".into()));
        }
        if !(0.0..=2.0).contains(&self.temperature) {
            return Err(YoaError::Config("temperature must be in [0, 2]".into()));
        }
        Ok(())
    }
}
