use thiserror::Error;

/// Unified error type for `pp2000-core`.
#[derive(Debug, Error)]
pub enum CoreError {
    #[error("invalid DAM/OPR code: {0}")]
    InvalidDam(String),

    #[error("invalid date: {0}")]
    InvalidDate(String),

    #[error("VCI adapter not connected")]
    NotConnected,

    #[error("invalid adapter URI: {0}")]
    InvalidUri(String),

    #[error("unknown ECU target: {0}")]
    EcuNotFound(String),

    #[error("invalid hex payload: {0}")]
    InvalidHex(String),

    #[error("telecoding error: {0}")]
    Telecoding(String),

    #[error("HAL error: {0}")]
    Hal(#[from] pp2000_hal::HalError),

    #[error("protocol error: {0}")]
    Proto(#[from] pp2000_proto::ProtoError),

    #[error("database error: {0}")]
    Database(#[from] rusqlite::Error),

    #[error("JSON serialization error: {0}")]
    Json(#[from] serde_json::Error),

    #[error("coordinator actor channel closed")]
    ChannelClosed,
}
