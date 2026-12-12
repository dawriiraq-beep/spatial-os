//! Screen capture (Windows DXGI / Linux X11 through `scrap`) paced to a constant frame rate.

use crate::encoder::Encoder;
use anyhow::{anyhow, Result};
use scrap::{Capturer, Display};
use std::io::ErrorKind;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// Size of the capture area (cropped to even dimensions, required by 4:2:0 encoders).
pub fn display_size(index: usize) -> Result<(u32, u32)> {
    let displays = Display::all().map_err(|e| anyhow!("cannot enumerate displays: {e}"))?;
    let display = displays
        .into_iter()
        .nth(index)
        .ok_or_else(|| anyhow!("display {index} not found"))?;
    Ok(((display.width() & !1) as u32, (display.height() & !1) as u32))
}

pub fn list_displays() -> Vec<(usize, usize, usize)> {
    Display::all()
        .map(|all| all.iter().enumerate().map(|(i, d)| (i, d.width(), d.height())).collect())
        .unwrap_or_default()
}

fn open(index: usize) -> Result<Capturer> {
    let displays = Display::all().map_err(|e| anyhow!("cannot enumerate displays: {e}"))?;
    let display = displays
        .into_iter()
        .nth(index)
        .ok_or_else(|| anyhow!("display {index} not found"))?;
    Capturer::new(display).map_err(|e| anyhow!("cannot start capture: {e}"))
}

/// Capture loop. Writes exactly `fps` frames per second to the encoder (repeating the previous frame
/// while the screen is static so the stream never stalls). Returns when `running` turns false, the
/// encoder dies, or `restart` is raised (the caller then creates a fresh encoder).
pub enum LoopExit {
    Stopped,
    EncoderDied,
    RestartRequested,
}

pub fn run(
    display_index: usize,
    fps: u32,
    width: u32,
    height: u32,
    encoder: &mut Encoder,
    running: &AtomicBool,
    restart: &Arc<AtomicBool>,
) -> Result<LoopExit> {
    let mut capturer = open(display_index)?;
    let (w, h) = (width as usize, height as usize);
    let mut packed = vec![0u8; w * h * 4];
    let interval = Duration::from_secs_f64(1.0 / fps.max(1) as f64);
    let mut deadline = Instant::now() + interval;
    let mut have_frame = false;

    while running.load(Ordering::Relaxed) {
        if restart.swap(false, Ordering::AcqRel) {
            return Ok(LoopExit::RestartRequested);
        }
        let full_height = capturer.height().max(1);
        match capturer.frame() {
            Ok(frame) => {
                // The buffer is `stride * full_height` bytes; stride may include row padding.
                let stride = frame.len() / full_height;
                copy_packed(&frame, stride, w, h, &mut packed);
                have_frame = true;
            }
            Err(e) if e.kind() == ErrorKind::WouldBlock => {}
            Err(_) => {
                // Display mode change / lock screen: try to re-open the capturer.
                std::thread::sleep(Duration::from_millis(250));
                if let Ok(c) = open(display_index) {
                    capturer = c;
                }
            }
        }
        if have_frame {
            if encoder.write_frame(&packed).is_err() || !encoder.is_alive() {
                return Ok(LoopExit::EncoderDied);
            }
        }

        // Sleep to the next tick (spin for the last millisecond for accuracy).
        let now = Instant::now();
        if deadline > now {
            let remaining = deadline - now;
            if remaining > Duration::from_millis(2) {
                std::thread::sleep(remaining - Duration::from_millis(1));
            }
            while Instant::now() < deadline {
                std::hint::spin_loop();
            }
            deadline += interval;
        } else if now - deadline > interval * 4 {
            deadline = now + interval; // we fell behind; resync instead of bursting
        } else {
            deadline += interval;
        }
    }
    Ok(LoopExit::Stopped)
}

fn copy_packed(frame: &[u8], stride: usize, w: usize, h: usize, out: &mut [u8]) {
    let row = w * 4;
    for y in 0..h {
        let src = y * stride;
        let dst = y * row;
        if src + row <= frame.len() {
            out[dst..dst + row].copy_from_slice(&frame[src..src + row]);
        }
    }
}
