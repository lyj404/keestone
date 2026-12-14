use std::env;
use std::fs::File;
use std::io::{self, ErrorKind, Read};
use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::path::PathBuf;

use ring::aead::{Aad, LessSafeKey, Nonce, UnboundKey, AES_256_GCM};
use ring::rand::{SecureRandom, SystemRandom};

use crate::{exchange, MAX_RESPONSE, TIMEOUT};

const NONCE_LEN: usize = 12;
const TAG_LEN: usize = 16;

fn endpoint_path() -> io::Result<PathBuf> {
    #[cfg(target_os = "windows")]
    let (parent, directory) = ("LOCALAPPDATA", "KeeStoneBrowser");
    #[cfg(target_os = "macos")]
    let (parent, directory) = ("HOME", ".keestone-browser");

    let root = env::var_os(parent)
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .ok_or_else(|| io::Error::from(ErrorKind::NotFound))?;
    Ok(root.join(directory).join("endpoint-v1"))
}

pub fn relay(mut request: Vec<u8>) -> io::Result<Vec<u8>> {
    let mut endpoint = [0; 34];
    File::open(endpoint_path()?)?.read_exact(&mut endpoint)?;
    let port = u16::from_le_bytes([endpoint[0], endpoint[1]]);
    let key =
        LessSafeKey::new(UnboundKey::new(&AES_256_GCM, &endpoint[2..]).map_err(crypto_error)?);
    let address = SocketAddr::from((Ipv4Addr::LOCALHOST, port));
    let mut socket = TcpStream::connect_timeout(&address, TIMEOUT)?;
    socket.set_read_timeout(Some(TIMEOUT))?;
    socket.set_write_timeout(Some(TIMEOUT))?;

    // Authenticate each request against this connection's challenge. A random
    // client nonce keeps request encryption safe even if a stale port is reused.
    let mut challenge = [0; NONCE_LEN];
    socket.read_exact(&mut challenge)?;
    let mut nonce = [0; NONCE_LEN];
    SystemRandom::new().fill(&mut nonce).map_err(crypto_error)?;
    nonce[0] &= 0x7f;
    key.seal_in_place_append_tag(
        Nonce::assume_unique_for_key(nonce),
        Aad::from(challenge),
        &mut request,
    )
    .map_err(crypto_error)?;
    let mut frame = Vec::from(nonce);
    frame.extend(request);
    let mut response = exchange(&mut socket, &frame, MAX_RESPONSE + TAG_LEN)?;
    nonce[0] |= 0x80;
    let body = key
        .open_in_place(
            Nonce::assume_unique_for_key(nonce),
            Aad::from(challenge),
            &mut response,
        )
        .map_err(crypto_error)?;
    let length = body.len();
    response.truncate(length);
    Ok(response)
}

fn crypto_error(_: ring::error::Unspecified) -> io::Error {
    io::Error::new(ErrorKind::InvalidData, "invalid local transport encryption")
}
