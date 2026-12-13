use std::env;
use std::io::{self, ErrorKind, Read, Write};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::time::Duration;

const EXTENSION_ID: &str = include_str!("../../../browser-extension/extension-id.txt");
const MAX_REQUEST: usize = 16 * 1024;
const MAX_RESPONSE: usize = 256 * 1024;
const TIMEOUT: Duration = Duration::from_secs(5);

fn main() -> io::Result<()> {
    let allowed_origin = format!("chrome-extension://{}/", EXTENSION_ID.trim());
    if env::args_os().nth(1).as_deref() != Some(allowed_origin.as_ref()) {
        return Ok(());
    }

    let mut input = io::stdin().lock();
    let mut output = io::stdout().lock();
    let socket_path = env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .map(|path| path.join("keestone-browser/browser-v1.sock"));
    match read_frame(&mut input, u32::from_ne_bytes, MAX_REQUEST) {
        Ok(Some(request)) => {
            let response = socket_path
                .as_deref()
                .map(|path| relay(path, &request))
                .unwrap_or_else(|| Err(io::Error::from(ErrorKind::NotFound)));
            match response {
                Ok(body) => write_browser_response(&mut output, &body),
                Err(e)
                    if matches!(e.kind(), ErrorKind::NotFound | ErrorKind::ConnectionRefused) =>
                {
                    write_browser_response(&mut output, br#"{"error":"desktopUnavailable"}"#)
                }
                Err(_) => write_browser_response(&mut output, br#"{"error":"transportError"}"#),
            }
        }
        Ok(None) => Ok(()),
        Err(e) if e.kind() == ErrorKind::InvalidData => {
            write_browser_response(&mut output, br#"{"error":"invalidRequest"}"#)
        }
        Err(e) => Err(e),
    }
}

fn relay(path: &Path, request: &[u8]) -> io::Result<Vec<u8>> {
    let mut socket = UnixStream::connect(path)?;
    socket.set_read_timeout(Some(TIMEOUT))?;
    socket.set_write_timeout(Some(TIMEOUT))?;
    socket.write_all(&(request.len() as u32).to_le_bytes())?;
    socket.write_all(request)?;
    read_frame(&mut socket, u32::from_le_bytes, MAX_RESPONSE)?
        .ok_or_else(|| io::Error::from(ErrorKind::UnexpectedEof))
}

fn read_frame(
    input: &mut impl Read,
    decode_length: fn([u8; 4]) -> u32,
    maximum: usize,
) -> io::Result<Option<Vec<u8>>> {
    let mut header = [0; 4];
    if input.read(&mut header[..1])? == 0 {
        return Ok(None);
    }
    input.read_exact(&mut header[1..])?;
    let length = decode_length(header) as usize;
    if length == 0 || length > maximum {
        return Err(io::Error::new(
            ErrorKind::InvalidData,
            "invalid frame length",
        ));
    }
    let mut body = vec![0; length];
    input.read_exact(&mut body)?;
    Ok(Some(body))
}

fn write_browser_response(output: &mut impl Write, body: &[u8]) -> io::Result<()> {
    output.write_all(&(body.len() as u32).to_ne_bytes())?;
    output.write_all(body)?;
    output.flush()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn browser_frame_round_trips() {
        let body = br#"{"status":"locked"}"#;
        let mut bytes = Vec::new();
        write_browser_response(&mut bytes, body).unwrap();
        assert_eq!(
            read_frame(&mut bytes.as_slice(), u32::from_ne_bytes, MAX_REQUEST).unwrap(),
            Some(body.to_vec())
        );
    }

    #[test]
    fn frame_reader_bounds_size_and_detects_truncation() {
        for length in [0, (MAX_REQUEST + 1) as u32] {
            assert_eq!(
                read_frame(
                    &mut length.to_le_bytes().as_slice(),
                    u32::from_le_bytes,
                    MAX_REQUEST
                )
                .unwrap_err()
                .kind(),
                ErrorKind::InvalidData
            );
        }
        assert_eq!(
            read_frame(
                &mut [3, 0, 0, 0, b'{'].as_slice(),
                u32::from_le_bytes,
                MAX_REQUEST
            )
            .unwrap_err()
            .kind(),
            ErrorKind::UnexpectedEof,
        );
        assert!(
            read_frame(&mut [].as_slice(), u32::from_le_bytes, MAX_REQUEST)
                .unwrap()
                .is_none()
        );
    }
}
