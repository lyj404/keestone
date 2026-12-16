use std::io;
use std::process::{Command, Stdio};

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
    command.spawn()?;
    Ok(())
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
}
