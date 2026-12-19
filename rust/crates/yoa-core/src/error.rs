// Unified error type crossing the UniFFI boundary.

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum YoaError {
    #[error("network error: {0}")]
    Network(String),
    #[error("api error: {0}")]
    Api(String),
    #[error("storage error: {0}")]
    Storage(String),
    #[error("invalid configuration: {0}")]
    Config(String),
    #[error("cancelled: {0}")]
    Cancelled(String),
}
