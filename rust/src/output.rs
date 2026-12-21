//! Output channel. Default: human-readable Chinese on stdout. With `--json`:
//! stdout carries only one-JSON-object-per-line events and human text moves to
//! stderr, so the GUI can parse stdout line by line.

use serde_json::{Map, Value};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;

static JSON_MODE: AtomicBool = AtomicBool::new(false);
static COMMAND: Mutex<Option<String>> = Mutex::new(None);

pub fn set_json(on: bool) {
    JSON_MODE.store(on, Ordering::Relaxed);
}

pub fn json_enabled() -> bool {
    JSON_MODE.load(Ordering::Relaxed)
}

pub fn set_command(cmd: &str) {
    if let Ok(mut g) = COMMAND.lock() {
        *g = Some(cmd.to_string());
    }
}

pub fn command_name() -> Option<String> {
    COMMAND.lock().ok().and_then(|g| g.clone())
}

/// One line of human-readable text (stdout by default; stderr in --json mode).
pub fn say(line: &str) {
    if json_enabled() {
        eprintln!("{}", line);
    } else {
        println!("{}", line);
    }
}

pub fn say_empty() {
    say("");
}

/// Partial line of human-readable text.
pub fn say_partial(text: &str) {
    if json_enabled() {
        eprint!("{}", text);
    } else {
        print!("{}", text);
    }
}

/// Emit one JSON event line (only in --json mode).
pub fn emit(event: &str, fields: Map<String, Value>) {
    if !json_enabled() {
        return;
    }
    let mut payload = fields;
    payload.insert("event".to_string(), Value::String(event.to_string()));
    if let Ok(line) = serde_json::to_string(&Value::Object(payload)) {
        println!("{}", line);
    }
}

pub fn emit_empty(event: &str) {
    emit(event, Map::new());
}

pub fn emit_error(message: &str, photos_error: Option<i64>) {
    let mut m = Map::new();
    m.insert("message".to_string(), Value::String(message.to_string()));
    if let Some(code) = photos_error {
        m.insert("photosError".to_string(), Value::from(code));
    }
    if let Some(cmd) = command_name() {
        if !cmd.is_empty() {
            m.insert("command".to_string(), Value::String(cmd));
        }
    }
    emit("error", m);
}

pub fn fail(message: &str) -> ! {
    eprintln!("错误: {}", message);
    emit_error(message, None);
    std::process::exit(1);
}

pub fn fail_with_code(message: &str, photos_error: Option<i64>) -> ! {
    eprintln!("错误: {}", message);
    emit_error(message, photos_error);
    std::process::exit(1);
}
