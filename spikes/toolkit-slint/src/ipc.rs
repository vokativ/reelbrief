//! Single instance + control over `$XDG_RUNTIME_DIR/reelbrief-spike-slint.sock`.
//! One text line per command: toggle | flag | panel | quit.
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::PathBuf;

pub fn socket_path() -> PathBuf {
    let dir = std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
    dir.join("reelbrief-spike-slint.sock")
}

/// Forward `cmd` to a running instance. Returns false when none is listening.
pub fn send(cmd: &str) -> bool {
    match UnixStream::connect(socket_path()) {
        Ok(mut s) => s.write_all(format!("{cmd}\n").as_bytes()).is_ok(),
        Err(_) => false,
    }
}

/// Bind the socket (removing a stale one) and call `on_cmd` for every line,
/// from a background thread.
pub fn serve(on_cmd: impl Fn(String) + Send + Sync + 'static) -> std::io::Result<()> {
    let path = socket_path();
    let _ = std::fs::remove_file(&path);
    let listener = UnixListener::bind(&path)?;
    std::thread::spawn(move || {
        for conn in listener.incoming().flatten() {
            for line in BufReader::new(conn).lines().map_while(Result::ok) {
                on_cmd(line.trim().to_owned());
            }
        }
    });
    Ok(())
}

pub fn cleanup() {
    let _ = std::fs::remove_file(socket_path());
}
