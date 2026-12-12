//! Wire protocol shared with the SpatialOS iOS app (`Sources/SpatialOS/Mirror/MirrorProtocol.swift`).
//!
//! Every message is `[type: u8][length: u32 big-endian][payload]`.

use serde::{Deserialize, Serialize};
use std::io::{self, Read, Write};
use std::net::TcpStream;
use std::sync::Mutex;

pub const MSG_CLIENT_HELLO: u8 = 0x01;
pub const MSG_HOST_HELLO: u8 = 0x02;
pub const MSG_VIDEO: u8 = 0x03;
pub const MSG_INPUT: u8 = 0x04;
pub const MSG_CLIPBOARD: u8 = 0x05;
pub const MSG_PING: u8 = 0x06;
pub const MSG_PONG: u8 = 0x07;
pub const MSG_REQUEST_KEYFRAME: u8 = 0x08;
pub const MSG_BYE: u8 = 0x09;

/// Upper bound for a single payload (protects against corrupt length prefixes).
pub const MAX_PAYLOAD: usize = 64 * 1024 * 1024;

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClientHello {
    pub token: String,
    pub name: String,
    #[serde(default)]
    pub max_width: u32,
    #[serde(default)]
    pub max_height: u32,
    #[serde(default)]
    pub fps: u32,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HostHello {
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    pub codec: &'static str,
    pub host_name: String,
}

/// Input event from the phone. Coordinates for `move` / `click` / `button` are normalized (0…1) over
/// the mirrored display; `rel` carries pixel deltas for trackpad mode.
#[derive(Debug, Deserialize, Default)]
pub struct InputEvent {
    pub t: String,
    pub x: Option<f64>,
    pub y: Option<f64>,
    pub dx: Option<f64>,
    pub dy: Option<f64>,
    pub b: Option<String>,
    pub n: Option<u32>,
    pub code: Option<String>,
    pub down: Option<bool>,
    pub s: Option<String>,
}

pub fn read_message<R: Read>(reader: &mut R) -> io::Result<(u8, Vec<u8>)> {
    let mut header = [0u8; 5];
    reader.read_exact(&mut header)?;
    let kind = header[0];
    let len = u32::from_be_bytes([header[1], header[2], header[3], header[4]]) as usize;
    if len > MAX_PAYLOAD {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "oversized payload"));
    }
    let mut payload = vec![0u8; len];
    reader.read_exact(&mut payload)?;
    Ok((kind, payload))
}

/// Thread-safe writer half of the connection. Writes of one message are never interleaved.
pub struct Sender {
    stream: Mutex<TcpStream>,
}

impl Sender {
    pub fn new(stream: TcpStream) -> Self {
        Self { stream: Mutex::new(stream) }
    }

    pub fn send(&self, kind: u8, payload: &[u8]) -> io::Result<()> {
        let mut header = [0u8; 5];
        header[0] = kind;
        header[1..5].copy_from_slice(&(payload.len() as u32).to_be_bytes());
        let mut stream = self.stream.lock().map_err(|_| io::Error::other("poisoned"))?;
        stream.write_all(&header)?;
        stream.write_all(payload)?;
        Ok(())
    }

    /// Sends one Annex-B access unit: `[pts_us: u64 BE][flags: u8 (bit0 = keyframe)][data]`.
    pub fn send_video(&self, pts_us: u64, keyframe: bool, access_unit: &[u8]) -> io::Result<()> {
        let mut header = [0u8; 14];
        header[0] = MSG_VIDEO;
        header[1..5].copy_from_slice(&((access_unit.len() + 9) as u32).to_be_bytes());
        header[5..13].copy_from_slice(&pts_us.to_be_bytes());
        header[13] = u8::from(keyframe);
        let mut stream = self.stream.lock().map_err(|_| io::Error::other("poisoned"))?;
        stream.write_all(&header)?;
        stream.write_all(access_unit)?;
        Ok(())
    }

    pub fn shutdown(&self) {
        if let Ok(stream) = self.stream.lock() {
            let _ = stream.shutdown(std::net::Shutdown::Both);
        }
    }
}

/// Constant-time token comparison.
pub fn tokens_match(a: &str, b: &str) -> bool {
    let (a, b) = (a.as_bytes(), b.as_bytes());
    let mut diff = (a.len() ^ b.len()) as u8;
    for i in 0..a.len().max(b.len()) {
        let x = a.get(i).copied().unwrap_or(0);
        let y = b.get(i).copied().unwrap_or(0);
        diff |= x ^ y;
    }
    diff == 0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn token_comparison() {
        assert!(tokens_match("abc", "abc"));
        assert!(!tokens_match("abc", "abd"));
        assert!(!tokens_match("abc", "abcd"));
    }

    #[test]
    fn input_event_parses_swift_json() {
        let json = r#"{"t":"click","b":"left","n":1}"#;
        let event: InputEvent = serde_json::from_str(json).unwrap();
        assert_eq!(event.t, "click");
        assert_eq!(event.b.as_deref(), Some("left"));
        assert_eq!(event.n, Some(1));
    }
}
