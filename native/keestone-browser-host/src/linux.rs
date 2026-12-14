use std::env;
use std::io::{self, ErrorKind};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;

use crate::{exchange, MAX_RESPONSE, TIMEOUT};

pub fn relay(request: Vec<u8>) -> io::Result<Vec<u8>> {
    let runtime = env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .ok_or_else(|| io::Error::from(ErrorKind::NotFound))?;
    let mut socket = UnixStream::connect(runtime.join("keestone-browser/browser-v1.sock"))?;
    socket.set_read_timeout(Some(TIMEOUT))?;
    socket.set_write_timeout(Some(TIMEOUT))?;
    exchange(&mut socket, &request, MAX_RESPONSE)
}
