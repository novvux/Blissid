// SPDX-License-Identifier: GPL-3.0-or-later
use thiserror::Error;

#[derive(Debug, Error)]
pub enum CoreError {
    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
    #[error("media error: {0}")]
    Media(String),
    #[error("tag error: {0}")]
    Tag(String),
    #[error("invalid argument: {0}")]
    InvalidArgument(String),
    #[error("external tool failed: {0}")]
    Tool(String),
    #[error("analysis error: {0}")]
    Analysis(String),
}

impl CoreError {
    pub fn media(message: impl Into<String>) -> Self {
        Self::Media(message.into())
    }

    pub fn tool(message: impl Into<String>) -> Self {
        Self::Tool(message.into())
    }
}

pub type CoreResult<T> = Result<T, CoreError>;

/// flutter_rust_bridge exposes errors as Dart exceptions. A flat string keeps the
/// generated API small and readable in the UI.
impl From<CoreError> for String {
    fn from(value: CoreError) -> Self {
        value.to_string()
    }
}
