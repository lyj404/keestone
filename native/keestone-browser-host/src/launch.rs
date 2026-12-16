use std::io;
use std::process::{Command, Stdio};
#[cfg(not(target_os = "macos"))]
use std::{
    thread,
    time::{Duration, Instant},
};

pub fn is_request(request: &[u8]) -> bool {
    let Ok(request) = serde_json::from_slice::<serde_json::Value>(request) else {
        return false;
    };
    request["version"].as_u64() == Some(1) && request["method"].as_str() == Some("launchDesktop")
}

pub fn desktop() -> io::Result<()> {
    let mut command = desktop_command()?;
    // The app must never inherit the browser's native messaging pipes.
    command
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    #[cfg(target_os = "macos")]
    if !command.status()?.success() {
        return Err(io::Error::other("Launch Services could not open KeeStone"));
    }
    #[cfg(not(target_os = "macos"))]
    check_startup(&mut command)?;
    Ok(())
}

#[cfg(not(target_os = "macos"))]
fn check_startup(command: &mut Command) -> io::Result<()> {
    const STARTUP_WINDOW: Duration = Duration::from_millis(250);
    const POLL_INTERVAL: Duration = Duration::from_millis(10);

    let mut child = command.spawn()?;
    let deadline = Instant::now() + STARTUP_WINDOW;
    loop {
        if let Some(status) = child.try_wait()? {
            // A clean exit can mean the app handed off to an existing instance.
            return if status.success() {
                Ok(())
            } else {
                Err(io::Error::other(format!(
                    "KeeStone exited during startup: {status}"
                )))
            };
        }
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Ok(());
        }
        thread::sleep(remaining.min(POLL_INTERVAL));
    }
}

#[cfg(target_os = "macos")]
fn desktop_command() -> io::Result<Command> {
    let mut command = Command::new("/usr/bin/open");
    command.args(["-b", "com.keestone.keestone"]);
    Ok(command)
}

#[cfg(any(target_os = "windows", target_os = "linux"))]
fn desktop_command() -> io::Result<Command> {
    #[cfg(target_os = "windows")]
    let name = "keestone.exe";
    #[cfg(target_os = "linux")]
    let name = "keestone";

    let app = std::env::current_exe()?.with_file_name(name);
    #[cfg(target_os = "linux")]
    let app = if app.is_file() {
        app
    } else {
        // User-level registrations may have copied the host out of the app directory.
        "/opt/keestone/keestone".into()
    };
    let mut command = Command::new(&app);
    if let Some(directory) = app.parent() {
        command.current_dir(directory);
    }
    Ok(command)
}

#[cfg(test)]
mod tests {
    use super::is_request;

    #[test]
    fn only_recognizes_the_versioned_launch_method() {
        assert!(is_request(br#"{"method": "launchDesktop", "version": 1}"#));
        for request in [
            r#"{"method":"launchDesktop","version":2}"#,
            r#"{"method":"status","version":1,"other":"launchDesktop"}"#,
            r#"{"method":"launchDesktop"}"#,
            r#"{"method":"launchDesktop","version":1"#,
        ] {
            assert!(!is_request(request.as_bytes()), "{request}");
        }
    }

    #[cfg(any(target_os = "windows", target_os = "linux"))]
    #[test]
    fn checks_immediate_desktop_exit_status() {
        for code in [0, 127] {
            #[cfg(target_os = "windows")]
            let mut command = super::Command::new("cmd.exe");
            #[cfg(target_os = "windows")]
            command.args(["/D", "/C", &format!("exit /B {code}")]);
            #[cfg(target_os = "linux")]
            let mut command = super::Command::new("/bin/sh");
            #[cfg(target_os = "linux")]
            command.args(["-c", &format!("exit {code}")]);

            assert_eq!(super::check_startup(&mut command).is_ok(), code == 0);
        }
    }
}
