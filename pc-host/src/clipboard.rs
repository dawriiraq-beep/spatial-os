//! Two-way clipboard synchronisation.

use crate::protocol::{Sender, MSG_CLIPBOARD};
use arboard::Clipboard;
use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Duration;

fn hash_text(text: &str) -> u64 {
    let mut hasher = DefaultHasher::new();
    text.hash(&mut hasher);
    hasher.finish()
}

/// Shared state that prevents echoing a clipboard value back to where it came from.
#[derive(Clone, Default)]
pub struct ClipboardState {
    last_hash: Arc<AtomicU64>,
}

impl ClipboardState {
    /// Applies text received from the phone to the PC clipboard.
    pub fn apply_remote(&self, text: &str) {
        self.last_hash.store(hash_text(text), Ordering::Relaxed);
        if let Ok(mut clipboard) = Clipboard::new() {
            let _ = clipboard.set_text(text.to_owned());
        }
    }
}

/// Polls the PC clipboard and pushes changes to the phone until `running` becomes false.
pub fn spawn_watcher(state: ClipboardState, sender: Arc<Sender>, running: Arc<AtomicBool>) -> std::thread::JoinHandle<()> {
    std::thread::spawn(move || {
        let Ok(mut clipboard) = Clipboard::new() else { return };
        if let Ok(text) = clipboard.get_text() {
            state.last_hash.store(hash_text(&text), Ordering::Relaxed);
        }
        while running.load(Ordering::Relaxed) {
            std::thread::sleep(Duration::from_millis(400));
            let Ok(text) = clipboard.get_text() else { continue };
            if text.is_empty() || text.len() > 1_000_000 {
                continue;
            }
            let h = hash_text(&text);
            if h != state.last_hash.load(Ordering::Relaxed) {
                state.last_hash.store(h, Ordering::Relaxed);
                if sender.send(MSG_CLIPBOARD, text.as_bytes()).is_err() {
                    break;
                }
            }
        }
    })
}
