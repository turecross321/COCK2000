use crate::traits::{ByteStream, HalError};
use async_trait::async_trait;
use std::time::Duration;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;

/// Raw TCP byte stream for Wi-Fi ELM327 / STN adapters (e.g., `192.168.0.10:35000`).
pub struct TcpByteStream {
    stream: TcpStream,
}

impl TcpByteStream {
    /// Connect to a TCP diagnostic adapter with the given connection timeout.
    pub async fn connect(addr: &str, timeout: Duration) -> Result<Self, HalError> {
        let stream = tokio::time::timeout(timeout, TcpStream::connect(addr))
            .await
            .map_err(|_| HalError::Timeout(timeout))?
            .map_err(HalError::Io)?;

        // Disable Nagle's algorithm to minimize round-trip latency for short AT/OBD frames.
        let _ = stream.set_nodelay(true);

        Ok(Self { stream })
    }
}

#[async_trait]
impl ByteStream for TcpByteStream {
    async fn write_all(&mut self, data: &[u8]) -> Result<(), HalError> {
        self.stream.write_all(data).await.map_err(HalError::Io)
    }

    async fn read_some(&mut self, buf: &mut [u8], timeout: Duration) -> Result<usize, HalError> {
        let n = tokio::time::timeout(timeout, self.stream.read(buf))
            .await
            .map_err(|_| HalError::Timeout(timeout))?
            .map_err(HalError::Io)?;

        if n == 0 {
            return Err(HalError::Disconnected);
        }

        Ok(n)
    }

    async fn flush(&mut self) -> Result<(), HalError> {
        self.stream.flush().await.map_err(HalError::Io)
    }
}
