//! The opt-in diagnostic log of the iOS and Android apps. While it is on, the app's standard
//! output and error, which carry the runtime's messages and Rust panics, go to the log file.
//! The crash record writes a fatal signal's details to standard error too, so they end the log.

use std::fs::OpenOptions;
use std::io;
use std::os::fd::AsRawFd;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;

/// Descriptors 1 and 2 as they were before the diagnostic log took them over.
static SAVED_OUTPUT: Mutex<Option<(i32, i32)>> = Mutex::new(None);
static ACTIVE: AtomicBool = AtomicBool::new(false);

pub(crate) fn start(path: &Path) -> io::Result<()> {
    let file = OpenOptions::new().create(true).append(true).open(path)?;
    let mut saved = SAVED_OUTPUT.lock().unwrap();
    unsafe {
        if saved.is_none() {
            *saved = Some((libc::dup(1), libc::dup(2)));
        }
        libc::dup2(file.as_raw_fd(), 1);
        libc::dup2(file.as_raw_fd(), 2);
    }
    ACTIVE.store(true, Ordering::Relaxed);
    Ok(())
}

/// Gives standard output and error back to the system.
pub(crate) fn stop() {
    ACTIVE.store(false, Ordering::Relaxed);
    if let Some((output, error)) = SAVED_OUTPUT.lock().unwrap().take() {
        unsafe {
            libc::dup2(output, 1);
            libc::dup2(error, 2);
            libc::close(output);
            libc::close(error);
        }
    }
}

/// Whether standard output and error currently go to the diagnostic log.
pub(crate) fn active() -> bool {
    ACTIVE.load(Ordering::Relaxed)
}

pub(crate) fn log_launch(source: &str, firmware: &portquarry_runtime::Firmware, path: &Path) {
    if active() {
        if let Some(info) = firmware.application_info(path) {
            eprintln!("{}", launch_line(source, &info));
        }
    }
}

fn launch_line(source: &str, info: &plist::Dictionary) -> String {
    // Metadata comes from the imported app. Keep each launch on one bounded line.
    let field = |key, limit| {
        info.get(key)
            .and_then(plist::Value::as_string)
            .filter(|s| !s.is_empty() && s.len() <= limit)
            .filter(|s| s.bytes().all(|b| b.is_ascii_alphanumeric() || b".-_+".contains(&b)))
            .unwrap_or("?")
    };
    format!(
        "Guest launch: source={source} bundle={} version={} build={} minimumOS={}",
        field("CFBundleIdentifier", 255),
        field("CFBundleShortVersionString", 64),
        field("CFBundleVersion", 64),
        field("MinimumOSVersion", 32),
    )
}

#[test]
fn launch_log_separates_version_and_build_and_rejects_invalid_fields() {
    let mut info = plist::Dictionary::new();
    info.insert("CFBundleIdentifier".into(), "org.example.Game".into());
    info.insert("CFBundleShortVersionString".into(), "1.0".into());
    info.insert("CFBundleVersion".into(), "42".into());
    assert_eq!(launch_line("home", &info),
        "Guest launch: source=home bundle=org.example.Game version=1.0 build=42 minimumOS=?");
    info.insert("CFBundleIdentifier".into(), "app\nfake".into());
    info.insert("CFBundleShortVersionString".into(), "x".repeat(65).into());
    info.insert("CFBundleVersion".into(), true.into());
    info.insert("MinimumOSVersion".into(), "5.1".into());
    assert_eq!(launch_line("direct", &info),
        "Guest launch: source=direct bundle=? version=? build=? minimumOS=5.1");
}
