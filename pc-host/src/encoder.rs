//! HEVC encoding through an `ffmpeg` child process (hardware encoders when available).
//!
//! Raw BGRA frames go into ffmpeg's stdin; Annex-B HEVC comes out of stdout and is split into access
//! units (every unit starts with an access-unit delimiter inserted by the `hevc_metadata` filter) and
//! forwarded to the phone.

use crate::protocol::Sender;
use anyhow::{anyhow, bail, Context, Result};
use std::io::{Read, Write};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::Arc;
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

#[derive(Clone, Debug)]
pub struct EncoderSettings {
    pub ffmpeg: String,
    pub encoder: String,
    /// Size of the raw frames written to the encoder.
    pub width: u32,
    pub height: u32,
    /// Size of the encoded stream (frames are scaled when different).
    pub out_width: u32,
    pub out_height: u32,
    pub fps: u32,
    pub bitrate_mbps: u32,
    /// Frame-timing passthrough flags (`-fps_mode passthrough` on new FFmpeg, `-vsync 0` on old).
    pub passthrough: Vec<String>,
}

/// Chooses the flag spelling understood by the installed FFmpeg for "do not duplicate/drop frames".
pub fn passthrough_flags(ffmpeg: &str) -> Vec<String> {
    let probe = |flag: &[&str]| {
        Command::new(ffmpeg)
            .args(["-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=64x64:rate=5:duration=0.4"])
            .args(flag)
            .args(["-f", "null", "-"])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .map(|s| s.success())
            .unwrap_or(false)
    };
    if probe(&["-fps_mode", "passthrough"]) {
        vec!["-fps_mode".into(), "passthrough".into()]
    } else if probe(&["-vsync", "0"]) {
        vec!["-vsync".into(), "0".into()]
    } else {
        Vec::new()
    }
}

const CANDIDATES: &[&str] = &["hevc_nvenc", "hevc_qsv", "hevc_amf", "hevc_videotoolbox", "libx265"];

fn encoder_args(encoder: &str, fps: u32, bitrate_mbps: u32) -> Vec<String> {
    let gop = fps.max(1).to_string();
    let bitrate = format!("{bitrate_mbps}M");
    let buffer = format!("{}k", (bitrate_mbps * 1000 / fps.max(1)).max(500) * 2);
    let mut a: Vec<String> = Vec::new();
    let mut push = |items: &[&str]| a.extend(items.iter().map(|s| s.to_string()));
    match encoder {
        "hevc_nvenc" => push(&[
            "-c:v", "hevc_nvenc", "-preset", "p1", "-tune", "ull", "-zerolatency", "1", "-rc", "cbr",
            "-b:v", &bitrate, "-maxrate", &bitrate, "-bufsize", &buffer, "-g", &gop, "-bf", "0",
            "-spatial_aq", "0", "-forced-idr", "1",
        ]),
        "hevc_qsv" => push(&[
            "-c:v", "hevc_qsv", "-preset", "veryfast", "-async_depth", "1", "-look_ahead", "0",
            "-b:v", &bitrate, "-maxrate", &bitrate, "-g", &gop, "-bf", "0",
        ]),
        "hevc_amf" => push(&[
            "-c:v", "hevc_amf", "-usage", "ultralowlatency", "-quality", "speed", "-rc", "cbr",
            "-b:v", &bitrate, "-maxrate", &bitrate, "-g", &gop, "-bf", "0",
        ]),
        "hevc_videotoolbox" => push(&[
            "-c:v", "hevc_videotoolbox", "-realtime", "1", "-prio_speed", "1", "-b:v", &bitrate,
            "-g", &gop, "-bf", "0",
        ]),
        _ => {
            let x265 = format!(
                "keyint={gop}:min-keyint={gop}:bframes=0:scenecut=0:rc-lookahead=0:frame-threads=1:repeat-headers=1"
            );
            push(&[
                "-c:v", "libx265", "-preset", "ultrafast", "-tune", "zerolatency", "-b:v", &bitrate,
                "-maxrate", &bitrate, "-bufsize", &buffer, "-x265-params", &x265,
            ]);
        }
    }
    a
}

fn pixel_format(encoder: &str) -> &'static str {
    if encoder == "libx265" { "yuv420p" } else { "nv12" }
}

/// Finds the first encoder that can actually encode a tiny test clip on this machine.
pub fn pick_encoder(ffmpeg: &str, requested: Option<&str>) -> Result<String> {
    let version = Command::new(ffmpeg)
        .arg("-version")
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .with_context(|| format!("could not run `{ffmpeg}` — install FFmpeg and make sure it is on PATH (or pass --ffmpeg)"))?;
    if !version.success() {
        bail!("`{ffmpeg} -version` failed");
    }
    let candidates: Vec<&str> = match requested {
        Some(name) => vec![name],
        None => CANDIDATES.to_vec(),
    };
    for name in candidates {
        let mut args: Vec<String> = vec![
            "-hide_banner".into(), "-loglevel".into(), "error".into(), "-f".into(), "lavfi".into(),
            "-i".into(), "testsrc2=size=1280x720:rate=30".into(), "-frames:v".into(), "5".into(),
            "-vf".into(), format!("format={}", pixel_format(name)),
        ];
        args.extend(encoder_args(name, 30, 8));
        args.extend(["-f".into(), "null".into(), "-".into()]);
        let ok = Command::new(ffmpeg)
            .args(&args)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .map(|s| s.success())
            .unwrap_or(false);
        if ok {
            return Ok(name.to_string());
        }
        if requested.is_some() {
            bail!("encoder `{name}` is not usable on this machine");
        }
    }
    Err(anyhow!("no HEVC encoder available in this FFmpeg build (tried {CANDIDATES:?})"))
}

pub struct Encoder {
    child: Child,
    stdin: Option<ChildStdin>,
    reader: Option<JoinHandle<()>>,
}

impl Encoder {
    pub fn start(settings: &EncoderSettings, sender: Arc<Sender>, started: Instant) -> Result<Self> {
        let mut args: Vec<String> = vec![
            "-hide_banner".into(), "-loglevel".into(), "error".into(), "-nostats".into(),
            "-fflags".into(), "nobuffer".into(),
            "-use_wallclock_as_timestamps".into(), "1".into(),
            "-f".into(), "rawvideo".into(), "-pix_fmt".into(), "bgra".into(),
            "-video_size".into(), format!("{}x{}", settings.width, settings.height),
            "-framerate".into(), settings.fps.to_string(),
            "-i".into(), "pipe:0".into(),
            "-an".into(),
            "-vf".into(),
            format!(
                "scale={}:{}:flags=fast_bilinear:out_color_matrix=bt709:out_range=tv,format={}",
                settings.out_width, settings.out_height, pixel_format(&settings.encoder)
            ),
            "-colorspace".into(), "bt709".into(), "-color_primaries".into(), "bt709".into(),
            "-color_trc".into(), "bt709".into(), "-color_range".into(), "tv".into(),
        ];
        args.extend(encoder_args(&settings.encoder, settings.fps, settings.bitrate_mbps));
        args.extend(settings.passthrough.iter().cloned());
        args.extend([
            "-flush_packets".into(), "1".into(),
            "-bsf:v".into(), "dump_extra=freq=keyframe,hevc_metadata=aud=insert".into(),
            "-f".into(), "hevc".into(), "pipe:1".into(),
        ]);

        let mut child = Command::new(&settings.ffmpeg)
            .args(&args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit())
            .spawn()
            .with_context(|| format!("failed to start {}", settings.ffmpeg))?;
        let stdin = child.stdin.take().ok_or_else(|| anyhow!("ffmpeg stdin unavailable"))?;
        let mut stdout = child.stdout.take().ok_or_else(|| anyhow!("ffmpeg stdout unavailable"))?;

        let reader = std::thread::Builder::new().name("hevc-reader".into()).spawn(move || {
            let mut splitter = AccessUnitSplitter::default();
            let mut chunk = vec![0u8; 256 * 1024];
            loop {
                let n = match stdout.read(&mut chunk) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => n,
                };
                let mut failed = false;
                splitter.push(&chunk[..n], |unit, keyframe| {
                    let pts = started.elapsed().as_micros() as u64;
                    if sender.send_video(pts, keyframe, unit).is_err() {
                        failed = true;
                    }
                });
                if failed {
                    break;
                }
            }
        })?;

        Ok(Self { child, stdin: Some(stdin), reader: Some(reader) })
    }

    /// Feeds one packed BGRA frame. Fails when the encoder process has exited.
    pub fn write_frame(&mut self, bgra: &[u8]) -> std::io::Result<()> {
        match self.stdin.as_mut() {
            Some(stdin) => stdin.write_all(bgra),
            None => Err(std::io::Error::new(std::io::ErrorKind::BrokenPipe, "encoder closed")),
        }
    }

    pub fn is_alive(&mut self) -> bool {
        matches!(self.child.try_wait(), Ok(None))
    }
}

impl Drop for Encoder {
    fn drop(&mut self) {
        self.stdin.take();
        let deadline = Instant::now() + Duration::from_millis(300);
        while Instant::now() < deadline {
            if matches!(self.child.try_wait(), Ok(Some(_))) {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        let _ = self.child.kill();
        let _ = self.child.wait();
        if let Some(handle) = self.reader.take() {
            let _ = handle.join();
        }
    }
}

/// Splits an Annex-B HEVC byte stream into access units at access-unit delimiters (NAL type 35).
#[derive(Default)]
pub struct AccessUnitSplitter {
    buffer: Vec<u8>,
}

impl AccessUnitSplitter {
    pub fn push<F: FnMut(&[u8], bool)>(&mut self, data: &[u8], mut emit: F) {
        self.buffer.extend_from_slice(data);
        let starts = aud_positions(&self.buffer);
        if starts.len() < 2 {
            return;
        }
        for pair in starts.windows(2) {
            let unit = &self.buffer[pair[0]..pair[1]];
            emit(unit, contains_irap(unit));
        }
        let last = *starts.last().unwrap();
        self.buffer.drain(..last);
    }
}

/// Byte offsets (of the start-code prefix) of every access-unit delimiter in `data`.
fn aud_positions(data: &[u8]) -> Vec<usize> {
    let mut positions = Vec::new();
    let mut i = 0;
    while i + 3 < data.len() {
        if data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 1 {
            let nal_type = (data[i + 3] >> 1) & 0x3F;
            if nal_type == 35 {
                // include a leading zero byte of a 4-byte start code
                let start = if i > 0 && data[i - 1] == 0 { i - 1 } else { i };
                positions.push(start);
            }
            i += 3;
        } else {
            i += 1;
        }
    }
    positions
}

fn contains_irap(unit: &[u8]) -> bool {
    let mut i = 0;
    while i + 3 < unit.len() {
        if unit[i] == 0 && unit[i + 1] == 0 && unit[i + 2] == 1 {
            let nal_type = (unit[i + 3] >> 1) & 0x3F;
            if (16..=21).contains(&nal_type) {
                return true;
            }
            i += 3;
        } else {
            i += 1;
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    fn nal(kind: u8, body: &[u8]) -> Vec<u8> {
        let mut v = vec![0, 0, 0, 1, kind << 1, 1];
        v.extend_from_slice(body);
        v
    }

    #[test]
    fn splits_on_aud_and_detects_keyframes() {
        let mut stream = Vec::new();
        stream.extend(nal(35, &[0x50]));
        stream.extend(nal(19, &[1, 2, 3]));
        stream.extend(nal(35, &[0x50]));
        stream.extend(nal(1, &[4, 5]));
        stream.extend(nal(35, &[0x50]));
        let mut splitter = AccessUnitSplitter::default();
        let mut units: Vec<(usize, bool)> = Vec::new();
        splitter.push(&stream[..9], |u, k| units.push((u.len(), k)));
        splitter.push(&stream[9..], |u, k| units.push((u.len(), k)));
        assert_eq!(units.len(), 2);
        assert!(units[0].1);
        assert!(!units[1].1);
    }
}
