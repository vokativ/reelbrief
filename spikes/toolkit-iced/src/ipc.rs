//! Single instance + control over a Unix socket.
//! A second launch with `--toggle` / `--flag` / `--panel` writes one line to the
//! running instance and exits; compositor shortcuts drive the app this way.

use std::io::{Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::PathBuf;
use std::sync::Mutex;

use futures::SinkExt;

use crate::Cmd;

pub fn socket_path() -> PathBuf {
    let dir = std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
    dir.join("reelbrief-spike-iced.sock")
}

/// Send a command to the running instance. `Err` = nobody is listening.
pub fn send(cmd: Cmd) -> std::io::Result<()> {
    let mut s = UnixStream::connect(socket_path())?;
    s.write_all(cmd.name().as_bytes())?;
    s.write_all(b"\n")?;
    let mut reply = String::new();
    s.read_to_string(&mut reply)?;
    Ok(())
}

static LISTENER: Mutex<Option<UnixListener>> = Mutex::new(None);

/// Become the single instance (stale socket files are replaced).
pub fn bind() -> std::io::Result<()> {
    let path = socket_path();
    if UnixStream::connect(&path).is_ok() {
        return Err(std::io::Error::new(std::io::ErrorKind::AddrInUse, "already running"));
    }
    let _ = std::fs::remove_file(&path);
    let l = UnixListener::bind(&path)?;
    l.set_nonblocking(true)?;
    *LISTENER.lock().unwrap() = Some(l);
    Ok(())
}

pub fn cleanup() {
    let _ = std::fs::remove_file(socket_path());
}

pub fn commands() -> impl futures::Stream<Item = Cmd> {
    iced::stream::channel(8, async |mut out: futures::channel::mpsc::Sender<Cmd>| {
        use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
        let Some(std_listener) = LISTENER.lock().unwrap().take() else { return };
        let Ok(listener) = tokio::net::UnixListener::from_std(std_listener) else { return };
        loop {
            let Ok((stream, _)) = listener.accept().await else { continue };
            let mut stream = BufReader::new(stream);
            let mut line = String::new();
            if stream.read_line(&mut line).await.is_ok() {
                let reply: &[u8] = match Cmd::parse(line.trim()) {
                    Some(cmd) => {
                        let _ = out.send(cmd).await;
                        b"ok\n"
                    }
                    None => b"unknown command\n",
                };
                let _ = stream.get_mut().write_all(reply).await;
            }
        }
    })
}
