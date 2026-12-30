//! `--forward HOST:PORT=PATH`, run for real: inside `bwrap --unshare-net
//! --unshare-pid` a TCP connect reaches a Unix socket outside, the relay is not
//! the command's child, it holds no fd but its listener, and it ends with the
//! command whether or not a pid namespace ends with it.
#![cfg(target_os = "linux")]

pub mod common;

use common::{FENCE, PYTHON, skipped, text};
use std::fs::{self, File};
use std::io::{BufRead, BufReader, Read, Seek, Write};
use std::os::unix::net::UnixListener;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, ExitStatus, Output, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use nix::sys::signal::{Signal, kill, killpg};
use nix::unistd::Pid;

const LISTEN: &str = "127.0.0.1:3128";
const GRANTS: [&str; 5] = ["--private-net", "--read-dir", "/", "--exec-dir", "/usr"];
const ECHO_THROUGH: &str = "exec 3<>/dev/tcp/127.0.0.1/3128; echo hi >&3; cat <&3";
const DEADLINE: Duration = Duration::from_secs(20);

struct EchoServer {
    _dir: tempfile::TempDir,
    socket: PathBuf,
}

impl EchoServer {
    fn needle(&self) -> String {
        self.socket.display().to_string()
    }
}

/// Echoes one line per connection, then closes, so the reader inside sees EOF.
fn echo_server() -> EchoServer {
    let dir = tempfile::tempdir().expect("tempdir");
    let socket = dir.path().join("proxy.sock");
    let listener = UnixListener::bind(&socket).expect("bind unix socket");
    thread::spawn(move || {
        for stream in listener.incoming().map_while(Result::ok) {
            let mut line = String::new();
            let mut reader = BufReader::new(&stream);
            if reader.read_line(&mut line).is_ok() {
                let _ = (&stream).write_all(line.as_bytes());
            }
        }
    });
    EchoServer { _dir: dir, socket }
}

/// `--die-with-parent` as `Confine::Bwrap` passes it.
fn bwrap_prefix() -> [&'static str; 10] {
    [
        "--ro-bind",
        "/",
        "/",
        "--dev",
        "/dev",
        "--proc",
        "/proc",
        "--unshare-net",
        "--unshare-pid",
        "--die-with-parent",
    ]
}

/// Decided from the kernel and bwrap, never from the fence under test.
fn cannot_run(what: &str) -> bool {
    if common::cannot_run(what) {
        return true;
    }
    match Command::new("bwrap")
        .args(bwrap_prefix())
        .arg("true")
        .output()
    {
        Ok(out) if out.status.success() => false,
        Ok(out) => skipped(what, &format!("bwrap failed: {out:?}")),
        Err(error) => skipped(what, &format!("bwrap is not runnable: {error}")),
    }
}

/// Output goes to files and the run has its own process group, so a relay
/// that holds a pipe open or never exits fails the test at the deadline,
/// killed with everything it started, instead of hanging it.
struct Bounded {
    child: Child,
    stdout: File,
    stderr: File,
}

impl Bounded {
    fn spawn(mut command: Command) -> Bounded {
        let (stdout, stderr) = (tempfile::tempfile().unwrap(), tempfile::tempfile().unwrap());
        let child = command
            .stdout(stdout.try_clone().unwrap())
            .stderr(stderr.try_clone().unwrap())
            .env("LC_ALL", "C")
            .process_group(0)
            .spawn()
            .expect("spawn");
        Bounded {
            child,
            stdout,
            stderr,
        }
    }

    fn stdout_so_far(&mut self) -> String {
        read_all(&mut self.stdout)
    }

    fn finish(mut self, within: Duration) -> Output {
        let status = self.wait(within);
        Output {
            status,
            stdout: read_all(&mut self.stdout).into_bytes(),
            stderr: read_all(&mut self.stderr).into_bytes(),
        }
    }

    fn wait(&mut self, within: Duration) -> ExitStatus {
        let deadline = Instant::now() + within;
        while Instant::now() < deadline {
            if let Some(status) = self.child.try_wait().expect("try_wait") {
                return status;
            }
            thread::sleep(Duration::from_millis(20));
        }
        self.kill()
    }

    fn kill(&mut self) -> ExitStatus {
        let _ = killpg(Pid::from_raw(self.child.id() as i32), Signal::SIGKILL);
        self.child.wait().expect("wait")
    }
}

fn read_all(file: &mut File) -> String {
    let mut out = String::new();
    file.rewind().unwrap();
    file.read_to_string(&mut out).unwrap();
    out
}

fn forwarded_command(flags: &[&str], socket: &Path, command: &[&str]) -> Command {
    let forward = format!("{LISTEN}={}", socket.display());
    let mut bwrap = Command::new("bwrap");
    bwrap
        .args(bwrap_prefix())
        .arg("--")
        .arg(FENCE)
        .args(GRANTS)
        .args(flags)
        .args(["--forward", &forward, "--"])
        .args(command);
    bwrap
}

fn forwarded(socket: &Path, command: &[&str]) -> Output {
    Bounded::spawn(forwarded_command(&[], socket, command)).finish(DEADLINE)
}

/// Kills what it finds, so a failing run leaves no relay behind.
fn survivors_naming(needle: &str) -> Vec<String> {
    let deadline = Instant::now() + Duration::from_secs(5);
    let mut survivors = processes_naming(needle);
    while !survivors.is_empty() && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(20));
        survivors = processes_naming(needle);
    }
    for (pid, _) in &survivors {
        let _ = kill(Pid::from_raw(*pid), Signal::SIGKILL);
    }
    survivors.into_iter().map(|(_, cmdline)| cmdline).collect()
}

fn processes_naming(needle: &str) -> Vec<(i32, String)> {
    fs::read_dir("/proc")
        .expect("list /proc")
        .filter_map(|entry| {
            let entry = entry.ok()?;
            let pid = entry.file_name().to_str()?.parse().ok()?;
            let cmdline = fs::read(entry.path().join("cmdline")).ok()?;
            Some((pid, text(&cmdline).replace('\0', " ")))
        })
        .filter(|(_, cmdline)| cmdline.contains(needle))
        .collect()
}

fn open_fds(pid: i32) -> Vec<String> {
    fs::read_dir(format!("/proc/{pid}/fd"))
        .map(|fds| {
            fds.filter_map(|fd| fs::read_link(fd.ok()?.path()).ok())
                .map(|target| target.display().to_string())
                .collect()
        })
        .unwrap_or_default()
}

/// Every fd is /dev/null or the one listening socket, possibly open twice.
fn only_listener_and_null(fds: &[String]) -> bool {
    let mut sockets: Vec<&String> = fds.iter().filter(|fd| fd.starts_with("socket:")).collect();
    sockets.sort();
    sockets.dedup();
    sockets.len() == 1
        && fds
            .iter()
            .all(|fd| fd == "/dev/null" || fd.starts_with("socket:"))
}

#[test]
fn a_connect_inside_reaches_the_unix_socket() {
    if cannot_run("forward to a unix socket") {
        return;
    }
    let server = echo_server();

    let out = forwarded(&server.socket, &["bash", "-c", ECHO_THROUGH]);

    assert_eq!(text(&out.stdout), "hi\n", "{out:?}");
    assert!(out.status.success(), "{out:?}");
}

#[test]
fn the_listener_is_up_before_the_command_starts() {
    if cannot_run("forward listener before exec") {
        return;
    }
    let server = echo_server();

    for run in 0..50 {
        let out = forwarded(&server.socket, &["bash", "-c", ECHO_THROUGH]);

        assert_eq!(text(&out.stdout), "hi\n", "run {run}: {out:?}");
    }
}

#[test]
fn the_forwarder_ends_with_the_command() {
    if cannot_run("forwarder ends with the namespace") {
        return;
    }
    let server = echo_server();

    let out = forwarded(&server.socket, &["bash", "-c", ECHO_THROUGH]);

    assert_eq!(text(&out.stdout), "hi\n", "{out:?}");
    assert_eq!(survivors_naming(&server.needle()), Vec::<String>::new());
}

#[test]
fn the_forwarder_ends_with_the_command_without_a_pid_namespace() {
    if common::cannot_run("forwarder ends with the fence's own process") {
        return;
    }
    let server = echo_server();
    let forward = format!("127.0.0.1:0={}", server.socket.display());
    let mut fence = Command::new(FENCE);
    fence.args([
        "--read-dir",
        "/",
        "--exec-dir",
        "/usr",
        "--forward",
        &forward,
        "--",
        "true",
    ]);

    let out = Bounded::spawn(fence).finish(DEADLINE);

    assert!(out.status.success(), "{out:?}");
    assert_eq!(survivors_naming(&server.needle()), Vec::<String>::new());
}

#[test]
fn the_command_cannot_wait_on_the_forwarder() {
    if cannot_run("forwarder is not the command's child") {
        return;
    }
    let server = echo_server();

    let shell = forwarded(&server.socket, &["sh", "-c", "wait"]);
    let any_child = forwarded(
        &server.socket,
        &[
            PYTHON,
            "-I",
            "-c",
            "import os\ntry:\n    os.wait()\nexcept ChildProcessError:\n    print('no child')",
        ],
    );

    assert!(shell.status.success(), "{shell:?}");
    assert_eq!(text(&any_child.stdout), "no child\n", "{any_child:?}");
}

#[test]
fn the_forwarder_holds_no_fd_but_its_listener() {
    if cannot_run("forwarder fds") {
        return;
    }
    let server = echo_server();
    let script = format!("{ECHO_THROUGH}; exec 3<&-; exec sleep 30");
    let mut run = Bounded::spawn(forwarded_command(
        &[],
        &server.socket,
        &["bash", "-c", &script],
    ));
    let deadline = Instant::now() + DEADLINE;
    while run.stdout_so_far().is_empty() && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(20));
    }
    let relay = processes_naming(&server.needle())
        .into_iter()
        .find(|(_, cmdline)| cmdline.contains("--forward-relay"))
        .map(|(pid, _)| pid);
    let mut fds = relay.map(open_fds).unwrap_or_default();
    while !only_listener_and_null(&fds) && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(20));
        fds = relay.map(open_fds).unwrap_or_default();
    }

    run.kill();

    assert_eq!(run.stdout_so_far(), "hi\n");
    assert!(relay.is_some(), "no relay found");
    assert!(only_listener_and_null(&fds), "relay fds: {fds:?}");
}

/// The relay's owner is this test process, so only the accept error can end it.
fn this_process_as_owner() -> [String; 2] {
    let stat = fs::read_to_string("/proc/self/stat").expect("own stat");
    let (_, fields) = stat.rsplit_once(')').expect("stat has a command name");
    let start = fields.split_whitespace().nth(19).expect("start time");
    [std::process::id().to_string(), start.to_string()]
}

#[test]
fn a_relay_stops_when_its_listener_cannot_accept() {
    let mut relay = Command::new(FENCE);
    relay
        .arg("--forward-relay")
        .args(this_process_as_owner())
        .arg("/no/such/socket")
        .stdin(Stdio::null());

    let out = Bounded::spawn(relay).finish(Duration::from_secs(5));

    assert_eq!(out.status.code(), Some(1), "{out:?}");
}

#[test]
fn status_reports_the_flag_as_known() {
    let report = common::status(&["--status", "--exec-dir", "/usr"]);

    assert_eq!(report["forward"], serde_json::json!(true), "{report}");
}

const THROUGH_THE_RELAY: &str = r#"
import socket
try:
    socket.socket(socket.AF_UNIX)
    print("unix opened")
except OSError as e:
    print("unix refused", e.errno)
s = socket.create_connection(("127.0.0.1", 3128), timeout=10)
s.sendall(b"hi\n")
print(s.makefile().readline().strip())
"#;

/// The relay starts before the filter, so it still reaches its Unix socket
/// while the command cannot open one.
#[test]
fn the_relay_still_reaches_its_socket_under_no_unix_sockets() {
    if cannot_run("forward with no unix sockets") {
        return;
    }
    let server = echo_server();

    let out = Bounded::spawn(forwarded_command(
        &["--no-unix-sockets"],
        &server.socket,
        &[PYTHON, "-I", "-c", THROUGH_THE_RELAY],
    ))
    .finish(DEADLINE);

    assert_eq!(text(&out.stdout), "unix refused 1\nhi\n", "{out:?}");
    assert!(out.status.success(), "{out:?}");
}
