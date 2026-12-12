//! SpatialOS PC host.
//!
//! Captures the screen (Windows / Linux), encodes it to H.265/HEVC through FFmpeg (NVENC, QuickSync,
//! AMF or x265), streams it over TCP to the SpatialOS iPhone app and injects the phone's mouse /
//! keyboard / clipboard input. A pairing QR code is printed in the terminal.

mod capture;
mod clipboard;
mod encoder;
mod input;
mod protocol;

use anyhow::{anyhow, bail, Context, Result};
use clap::Parser;
use protocol::*;
use qrcode::{render::unicode, QrCode};
use rand::RngCore;
use std::net::{IpAddr, Ipv4Addr, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

#[derive(Parser, Debug, Clone)]
#[command(name = "spatialos-host", version, about = "Stream this PC's screen to the SpatialOS iPhone app")]
struct Args {
    /// TCP port to listen on.
    #[arg(long, default_value_t = 47800)]
    port: u16,
    /// Capture / encode frame rate.
    #[arg(long, default_value_t = 60)]
    fps: u32,
    /// Video bitrate in Mbit/s (default: derived from resolution and frame rate).
    #[arg(long)]
    bitrate: Option<u32>,
    /// Index of the display to mirror (see --list-displays).
    #[arg(long, default_value_t = 0)]
    display: usize,
    /// Top-left position of the mirrored display on the desktop, "X,Y" (for mouse mapping on secondary displays).
    #[arg(long, default_value = "0,0")]
    origin: String,
    /// Output scale in percent (e.g. 50 halves the resolution).
    #[arg(long, default_value_t = 100)]
    scale: u32,
    /// Force an FFmpeg HEVC encoder (hevc_nvenc, hevc_qsv, hevc_amf, libx265 …).
    #[arg(long)]
    encoder: Option<String>,
    /// Path to the ffmpeg executable.
    #[arg(long, default_value = "ffmpeg")]
    ffmpeg: String,
    /// Draw the QR code for light terminal backgrounds.
    #[arg(long)]
    light_terminal: bool,
    /// Do not inject mouse / keyboard input from the phone.
    #[arg(long)]
    no_input: bool,
    /// Do not synchronise the clipboard.
    #[arg(long)]
    no_clipboard: bool,
    /// Print the available displays and exit.
    #[arg(long)]
    list_displays: bool,
}

struct Config {
    args: Args,
    encoder: String,
    token: String,
    host_name: String,
    origin: (i32, i32),
    passthrough: Vec<String>,
}

fn main() -> Result<()> {
    let args = Args::parse();
    if args.list_displays {
        for (index, w, h) in capture::list_displays() {
            println!("display {index}: {w}x{h}");
        }
        return Ok(());
    }
    if !(1..=240).contains(&args.fps) {
        bail!("--fps must be between 1 and 240");
    }
    if !(10..=200).contains(&args.scale) {
        bail!("--scale must be between 10 and 200");
    }

    let encoder = encoder::pick_encoder(&args.ffmpeg, args.encoder.as_deref())?;
    let (width, height) = capture::display_size(args.display)?;
    let origin = parse_origin(&args.origin)?;

    let mut token_bytes = [0u8; 16];
    rand::rngs::OsRng.fill_bytes(&mut token_bytes);
    let token: String = token_bytes.iter().map(|b| format!("{b:02x}")).collect();
    let host_name = host_name();

    let listener = TcpListener::bind((Ipv4Addr::UNSPECIFIED, args.port))
        .with_context(|| format!("cannot listen on port {} (already in use?)", args.port))?;

    let addresses = local_addresses();
    if addresses.is_empty() {
        bail!("no local network address found — connect this PC to the same Wi-Fi / LAN as your iPhone");
    }
    let url = format!(
        "spatialos://connect?h={}&p={}&k={}&n={}",
        addresses.iter().map(|a| a.to_string()).collect::<Vec<_>>().join(","),
        args.port,
        token,
        percent_encode(&host_name)
    );

    println!("SpatialOS host — {host_name}");
    println!("  display {} : {width}x{height}  ·  {} fps  ·  encoder {encoder}", args.display, args.fps);
    println!("  listening  : {}", addresses.iter().map(|a| format!("{a}:{}", args.port)).collect::<Vec<_>>().join(", "));
    println!();
    print_qr(&url, args.light_terminal)?;
    println!();
    println!("Open SpatialOS on your iPhone → PC Mirror → scan this code.");
    println!("(Allow the app through the firewall if prompted. Press Ctrl+C to quit.)");
    println!();

    let passthrough = encoder::passthrough_flags(&args.ffmpeg);
    let config = Arc::new(Config { args, encoder, token, host_name, origin, passthrough });

    for incoming in listener.incoming() {
        match incoming {
            Ok(stream) => {
                let peer = stream.peer_addr().map(|a| a.to_string()).unwrap_or_default();
                println!("[{peer}] connected");
                match handle_client(stream, &config) {
                    Ok(()) => println!("[{peer}] disconnected"),
                    Err(e) => eprintln!("[{peer}] session ended: {e:#}"),
                }
            }
            Err(e) => eprintln!("accept failed: {e}"),
        }
    }
    Ok(())
}

fn handle_client(stream: TcpStream, config: &Arc<Config>) -> Result<()> {
    stream.set_nodelay(true)?;
    let mut reader = stream.try_clone()?;
    reader.set_read_timeout(Some(Duration::from_secs(5)))?;

    let (kind, payload) = read_message(&mut reader).context("no hello from client")?;
    if kind != MSG_CLIENT_HELLO {
        bail!("unexpected first message {kind:#x}");
    }
    let hello: ClientHello = serde_json::from_slice(&payload).context("invalid client hello")?;
    let sender = Arc::new(Sender::new(stream));
    if !tokens_match(&hello.token, &config.token) {
        let _ = sender.send(MSG_BYE, b"invalid pairing code");
        sender.shutdown();
        bail!("client '{}' presented a wrong pairing code", hello.name);
    }
    println!("  paired with '{}'", hello.name);

    let args = &config.args;
    let (capture_w, capture_h) = capture::display_size(args.display)?;
    let mut out_w = (capture_w as u64 * args.scale as u64 / 100) as u32;
    let mut out_h = (capture_h as u64 * args.scale as u64 / 100) as u32;
    if hello.max_width > 0 && hello.max_height > 0 && (out_w > hello.max_width || out_h > hello.max_height) {
        let ratio = (hello.max_width as f64 / out_w as f64).min(hello.max_height as f64 / out_h as f64);
        out_w = (out_w as f64 * ratio) as u32;
        out_h = (out_h as f64 * ratio) as u32;
    }
    out_w &= !1;
    out_h &= !1;
    let fps = if hello.fps > 0 { args.fps.min(hello.fps) } else { args.fps };
    let bitrate = args
        .bitrate
        .unwrap_or_else(|| ((out_w as f64 * out_h as f64 * fps as f64 * 0.07) / 1_000_000.0).round().clamp(6.0, 150.0) as u32);

    let host_hello = HostHello {
        width: out_w,
        height: out_h,
        fps,
        codec: "hevc",
        host_name: config.host_name.clone(),
    };
    sender.send(MSG_HOST_HELLO, &serde_json::to_vec(&host_hello)?)?;
    println!("  streaming {out_w}x{out_h} @ {fps} fps, {bitrate} Mbit/s");

    let running = Arc::new(AtomicBool::new(true));
    let restart = Arc::new(AtomicBool::new(false));

    // --- capture + encode thread -------------------------------------------------------------
    let settings = encoder::EncoderSettings {
        ffmpeg: args.ffmpeg.clone(),
        encoder: config.encoder.clone(),
        width: capture_w,
        height: capture_h,
        out_width: out_w,
        out_height: out_h,
        fps,
        bitrate_mbps: bitrate,
        passthrough: config.passthrough.clone(),
    };
    let capture_thread = {
        let sender = Arc::clone(&sender);
        let running = Arc::clone(&running);
        let restart = Arc::clone(&restart);
        let display = args.display;
        std::thread::Builder::new().name("capture".into()).spawn(move || {
            let started = Instant::now();
            let mut failures = 0u32;
            while running.load(Ordering::Relaxed) {
                let mut enc = match encoder::Encoder::start(&settings, Arc::clone(&sender), started) {
                    Ok(e) => e,
                    Err(e) => {
                        eprintln!("encoder start failed: {e:#}");
                        break;
                    }
                };
                let run_started = Instant::now();
                match capture::run(display, fps, capture_w, capture_h, &mut enc, &running, &restart) {
                    Ok(capture::LoopExit::Stopped) => break,
                    Ok(capture::LoopExit::RestartRequested) => {}
                    Ok(capture::LoopExit::EncoderDied) => {
                        eprintln!("encoder exited unexpectedly");
                        failures = if run_started.elapsed() > Duration::from_secs(10) { 1 } else { failures + 1 };
                    }
                    Err(e) => {
                        eprintln!("capture error: {e:#}");
                        failures += 1;
                    }
                }
                drop(enc);
                if failures >= 4 {
                    let _ = sender.send(MSG_BYE, b"capture or encoder failure on the PC");
                    break;
                }
                if failures > 0 {
                    std::thread::sleep(Duration::from_millis(500));
                }
            }
            running.store(false, Ordering::Relaxed);
            sender.shutdown();
        })?
    };

    // --- clipboard ---------------------------------------------------------------------------
    let clip_state = clipboard::ClipboardState::default();
    let clip_thread = (!args.no_clipboard)
        .then(|| clipboard::spawn_watcher(clip_state.clone(), Arc::clone(&sender), Arc::clone(&running)));

    // --- input -------------------------------------------------------------------------------
    let mut injector = if args.no_input {
        None
    } else {
        match input::Injector::new(config.origin, (capture_w, capture_h)) {
            Ok(i) => Some(i),
            Err(e) => {
                eprintln!("input injection disabled: {e:#}");
                None
            }
        }
    };

    // --- receive loop (this thread) ----------------------------------------------------------
    reader.set_read_timeout(Some(Duration::from_secs(15)))?;
    let mut last_keyframe_request = Instant::now() - Duration::from_secs(10);
    let result: Result<()> = loop {
        if !running.load(Ordering::Relaxed) {
            break Ok(());
        }
        let (kind, payload) = match read_message(&mut reader) {
            Ok(m) => m,
            Err(e) => break Err(anyhow!("connection lost: {e}")),
        };
        match kind {
            MSG_INPUT => {
                if let Some(injector) = injector.as_mut() {
                    if let Ok(event) = serde_json::from_slice::<InputEvent>(&payload) {
                        injector.apply(&event);
                    }
                }
            }
            MSG_CLIPBOARD => {
                if !args.no_clipboard {
                    if let Ok(text) = String::from_utf8(payload) {
                        clip_state.apply_remote(&text);
                    }
                }
            }
            MSG_PING => {
                if sender.send(MSG_PONG, &payload).is_err() {
                    break Err(anyhow!("connection lost"));
                }
            }
            MSG_REQUEST_KEYFRAME => {
                if last_keyframe_request.elapsed() > Duration::from_millis(1500) {
                    last_keyframe_request = Instant::now();
                    restart.store(true, Ordering::Release);
                }
            }
            MSG_BYE => break Ok(()),
            _ => {}
        }
    };

    running.store(false, Ordering::Relaxed);
    sender.shutdown();
    let _ = capture_thread.join();
    if let Some(t) = clip_thread {
        let _ = t.join();
    }
    result
}

fn print_qr(url: &str, light_terminal: bool) -> Result<()> {
    let code = QrCode::new(url.as_bytes()).context("could not build QR code")?;
    let (dark, light) = if light_terminal {
        (unicode::Dense1x2::Dark, unicode::Dense1x2::Light)
    } else {
        (unicode::Dense1x2::Light, unicode::Dense1x2::Dark)
    };
    let rendered = code
        .render::<unicode::Dense1x2>()
        .dark_color(dark)
        .light_color(light)
        .quiet_zone(true)
        .build();
    println!("{rendered}");
    println!("{url}");
    Ok(())
}

fn local_addresses() -> Vec<Ipv4Addr> {
    let mut found: Vec<Ipv4Addr> = local_ip_address::list_afinet_netifas()
        .map(|list| {
            list.into_iter()
                .filter_map(|(_, ip)| match ip {
                    IpAddr::V4(v4) if !v4.is_loopback() && !v4.is_link_local() && !v4.is_unspecified() => Some(v4),
                    _ => None,
                })
                .collect()
        })
        .unwrap_or_default();
    found.sort_by_key(|ip| match ip.octets() {
        [192, 168, ..] => 0,
        [10, ..] => 1,
        [172, b, ..] if (16..32).contains(&b) => 2,
        _ => 3,
    });
    found.dedup();
    found
}

fn host_name() -> String {
    std::env::var("COMPUTERNAME")
        .or_else(|_| std::env::var("HOSTNAME"))
        .ok()
        .filter(|s| !s.is_empty())
        .or_else(|| {
            std::fs::read_to_string("/etc/hostname")
                .ok()
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
        })
        .unwrap_or_else(|| "PC".to_string())
}

fn parse_origin(text: &str) -> Result<(i32, i32)> {
    let (x, y) = text
        .split_once(',')
        .ok_or_else(|| anyhow!("--origin must look like X,Y"))?;
    Ok((x.trim().parse()?, y.trim().parse()?))
}

fn percent_encode(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for byte in text.bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => out.push(byte as char),
            _ => out.push_str(&format!("%{byte:02X}")),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn percent_encoding() {
        assert_eq!(percent_encode("My PC"), "My%20PC");
        assert_eq!(percent_encode("abc-1"), "abc-1");
    }

    #[test]
    fn origin_parsing() {
        assert_eq!(parse_origin("1920, 0").unwrap(), (1920, 0));
        assert!(parse_origin("nope").is_err());
    }
}
