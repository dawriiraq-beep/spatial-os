//! Mouse / keyboard injection for events coming from the phone.

use crate::protocol::InputEvent;
use anyhow::{anyhow, Result};
use enigo::{Axis, Button, Coordinate, Direction, Enigo, Key, Keyboard, Mouse, Settings};

pub struct Injector {
    enigo: Enigo,
    origin: (i32, i32),
    size: (u32, u32),
    scroll_x: f64,
    scroll_y: f64,
}

impl Injector {
    /// `origin` is the top-left of the mirrored display in desktop coordinates, `size` its pixel size.
    pub fn new(origin: (i32, i32), size: (u32, u32)) -> Result<Self> {
        let enigo = Enigo::new(&Settings::default()).map_err(|e| anyhow!("input injection unavailable: {e}"))?;
        Ok(Self { enigo, origin, size, scroll_x: 0.0, scroll_y: 0.0 })
    }

    fn absolute(&self, x: f64, y: f64) -> (i32, i32) {
        let px = self.origin.0 + (x.clamp(0.0, 1.0) * (self.size.0.saturating_sub(1)) as f64).round() as i32;
        let py = self.origin.1 + (y.clamp(0.0, 1.0) * (self.size.1.saturating_sub(1)) as f64).round() as i32;
        (px, py)
    }

    pub fn apply(&mut self, event: &InputEvent) {
        let _ = self.try_apply(event);
    }

    fn try_apply(&mut self, event: &InputEvent) -> Result<()> {
        match event.t.as_str() {
            "move" => {
                if let (Some(x), Some(y)) = (event.x, event.y) {
                    let (px, py) = self.absolute(x, y);
                    self.enigo.move_mouse(px, py, Coordinate::Abs).map_err(to_err)?;
                }
            }
            "rel" => {
                let dx = event.dx.unwrap_or(0.0).round() as i32;
                let dy = event.dy.unwrap_or(0.0).round() as i32;
                if dx != 0 || dy != 0 {
                    self.enigo.move_mouse(dx, dy, Coordinate::Rel).map_err(to_err)?;
                }
            }
            "click" => {
                if let (Some(x), Some(y)) = (event.x, event.y) {
                    let (px, py) = self.absolute(x, y);
                    self.enigo.move_mouse(px, py, Coordinate::Abs).map_err(to_err)?;
                }
                let button = map_button(event.b.as_deref());
                for _ in 0..event.n.unwrap_or(1).clamp(1, 3) {
                    self.enigo.button(button, Direction::Click).map_err(to_err)?;
                }
            }
            "button" => {
                let direction = if event.down.unwrap_or(true) { Direction::Press } else { Direction::Release };
                self.enigo.button(map_button(event.b.as_deref()), direction).map_err(to_err)?;
            }
            "scroll" => {
                self.scroll_x += event.dx.unwrap_or(0.0);
                self.scroll_y += event.dy.unwrap_or(0.0);
                let steps_y = self.scroll_y.trunc() as i32;
                let steps_x = self.scroll_x.trunc() as i32;
                if steps_y != 0 {
                    self.scroll_y -= steps_y as f64;
                    self.enigo.scroll(steps_y, Axis::Vertical).map_err(to_err)?;
                }
                if steps_x != 0 {
                    self.scroll_x -= steps_x as f64;
                    self.enigo.scroll(steps_x, Axis::Horizontal).map_err(to_err)?;
                }
            }
            "key" => {
                if let Some(key) = event.code.as_deref().and_then(map_key) {
                    let direction = match event.down {
                        Some(true) => Direction::Press,
                        Some(false) => Direction::Release,
                        None => Direction::Click,
                    };
                    self.enigo.key(key, direction).map_err(to_err)?;
                }
            }
            "text" => {
                if let Some(text) = event.s.as_deref() {
                    self.enigo.text(text).map_err(to_err)?;
                }
            }
            _ => {}
        }
        Ok(())
    }
}

fn to_err<E: std::fmt::Display>(e: E) -> anyhow::Error {
    anyhow!("{e}")
}

fn map_button(name: Option<&str>) -> Button {
    match name.unwrap_or("left") {
        "right" => Button::Right,
        "middle" => Button::Middle,
        _ => Button::Left,
    }
}

fn map_key(code: &str) -> Option<Key> {
    let lower = code.to_ascii_lowercase();
    let key = match lower.as_str() {
        "enter" | "return" => Key::Return,
        "backspace" => Key::Backspace,
        "tab" => Key::Tab,
        "escape" | "esc" => Key::Escape,
        "space" => Key::Space,
        "delete" => Key::Delete,
        "home" => Key::Home,
        "end" => Key::End,
        "pageup" => Key::PageUp,
        "pagedown" => Key::PageDown,
        "left" => Key::LeftArrow,
        "right" => Key::RightArrow,
        "up" => Key::UpArrow,
        "down" => Key::DownArrow,
        "shift" => Key::Shift,
        "ctrl" | "control" => Key::Control,
        "alt" => Key::Alt,
        "meta" | "cmd" | "win" | "super" => Key::Meta,
        "f1" => Key::F1,
        "f2" => Key::F2,
        "f3" => Key::F3,
        "f4" => Key::F4,
        "f5" => Key::F5,
        "f6" => Key::F6,
        "f7" => Key::F7,
        "f8" => Key::F8,
        "f9" => Key::F9,
        "f10" => Key::F10,
        "f11" => Key::F11,
        "f12" => Key::F12,
        other => {
            let mut chars = other.chars();
            match (chars.next(), chars.next()) {
                (Some(c), None) => Key::Unicode(c),
                _ => return None,
            }
        }
    };
    Some(key)
}
