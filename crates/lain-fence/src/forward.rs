//! `--forward HOST:PORT=PATH`: a TCP listener inside the netns, relayed to a
//! Unix socket outside it.
//!
//! The fence execs the command, so a relay thread would die at that exec; the
//! relay is a process instead. It is started by re-running this binary twice,
//! a fork-and-exec in each step, because a plain fork needs unsafe: the fence
//! runs a spawner, the spawner runs the relay and exits, and the fence reaps
//! the spawner. The relay is then an orphan, never a child of the command, so
//! a `wait` in the command cannot see it. Both steps run before the fence
//! restricts itself, so the relay is outside the command's Landlock domain and
//! seccomp filter.

use std::fs;
use std::io::{self, Write};
use std::net::{Shutdown, SocketAddr, TcpListener, TcpStream};
use std::os::fd::{AsFd, OwnedFd};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Stdio};
use std::thread;
use std::time::Duration;

use nix::errno::Errno;
use nix::sys::signal::{Signal, kill};
use nix::unistd::Pid;

use crate::linux_main::{USAGE_ERROR, close_inherited, fail};

/// `/proc/self/exe` rather than argv[0], which a caller can set to anything.
const SELF: &str = "/proc/self/exe";
const SPAWN: &str = "--forward-spawn";
const RELAY: &str = "--forward-relay";

/// Polled rather than waited on: the relay is no child of the fence, and a
/// pidfd has no safe wrapper in the crates this one uses.
const OWNER_POLL: Duration = Duration::from_millis(100);

/// Out of fds or memory clears when a connection closes, so the relay waits
/// that long rather than spinning on accept.
const RESOURCE_BACKOFF: Duration = Duration::from_millis(10);

/// Parsed whole before anything starts, so a bad value binds no listener.
pub struct Forward {
    pub listen: SocketAddr,
    pub target: PathBuf,
}

/// Kept so a fence that fails after starting the relay can stop it, rather
/// than leave it for the owner poll to find.
pub struct Forwarder {
    pid: Pid,
}

impl Forwarder {
    pub fn stop(self) {
        let _ = kill(self.pid, Signal::SIGKILL);
    }
}

/// The fence's pid with its start time, since the pid alone could be reused
/// by an unrelated process after the command exits and keep the relay alive.
#[derive(Clone, Copy)]
struct Owner {
    pid: i32,
    start: u64,
}

impl Owner {
    fn current() -> Result<Owner, String> {
        let pid = i32::try_from(std::process::id()).map_err(|error| error.to_string())?;
        let start = start_time(pid).ok_or("--forward: reading this process's start time")?;
        Ok(Owner { pid, start })
    }

    fn parse(pid: &str, start: &str) -> Option<Owner> {
        Some(Owner {
            pid: pid.parse().ok()?,
            start: start.parse().ok()?,
        })
    }

    fn args(self) -> [String; 2] {
        [self.pid.to_string(), self.start.to_string()]
    }

    fn alive(self) -> bool {
        start_time(self.pid) == Some(self.start)
    }
}

/// None once the process has exited, a zombie included: the command is gone
/// even while its parent has yet to reap it.
fn start_time(pid: i32) -> Option<u64> {
    let stat = fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    // The command name can hold spaces and parentheses, so fields count from the last `)`.
    let (_, fields) = stat.rsplit_once(')')?;
    let fields: Vec<&str> = fields.split_whitespace().collect();
    match fields.first() {
        Some(&"Z") | Some(&"X") | None => None,
        Some(_) => fields.get(19)?.parse().ok(),
    }
}

/// `HOST:PORT=PATH`, split at the first `=`, since an address holds none and a
/// path may.
pub fn parse(flag: &str, text: &str) -> Result<Forward, String> {
    let (listen, target) = text
        .split_once('=')
        .ok_or_else(|| format!("{flag} {text}: want HOST:PORT=PATH"))?;
    let listen = listen
        .parse()
        .map_err(|_| format!("{flag} {text}: {listen} is not HOST:PORT"))?;
    if target.is_empty() {
        return Err(format!("{flag} {text}: no socket path after ="));
    }
    Ok(Forward {
        listen,
        target: target.into(),
    })
}

/// The listener is bound before this returns, so a connect made after it
/// cannot race the relay.
pub fn start(listen: SocketAddr, target: &Path) -> Result<Forwarder, String> {
    let owner = Owner::current()?;
    let listener = TcpListener::bind(listen)
        .map_err(|error| format!("--forward: binding {listen}: {error}"))?;
    let spawned = Command::new(SELF)
        .arg(SPAWN)
        .args(owner.args())
        .arg(target)
        .stdin(Stdio::from(OwnedFd::from(listener)))
        .output()
        .map_err(|error| format!("--forward: starting the relay: {error}"))?;
    if !spawned.status.success() {
        return Err(format!(
            "--forward: starting the relay: {}",
            String::from_utf8_lossy(&spawned.stderr).trim()
        ));
    }
    let pid = String::from_utf8_lossy(&spawned.stdout)
        .trim()
        .parse()
        .map_err(|_| "--forward: the relay reported no pid".to_string())?;
    Ok(Forwarder {
        pid: Pid::from_raw(pid),
    })
}

/// Matched before flag parsing, so the steps' argv is never read as a fence
/// invocation and never reaches the domain.
pub fn internal(args: &[String]) -> Option<ExitCode> {
    match args {
        [mode, pid, start, target] => {
            let owner = Owner::parse(pid, start)?;
            let target = Path::new(target);
            match mode.as_str() {
                SPAWN => Some(spawn_relay(owner, target)),
                RELAY => Some(relay(owner, target)),
                _ => None,
            }
        }
        _ => None,
    }
}

/// Stdout and stderr go to /dev/null, so the relay holds open no pipe a caller
/// reads to EOF.
fn spawn_relay(owner: Owner, target: &Path) -> ExitCode {
    let relay = Command::new(SELF)
        .arg(RELAY)
        .args(owner.args())
        .arg(target)
        .stdin(Stdio::inherit())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn();
    let reported = relay.and_then(|relay| writeln!(io::stdout(), "{}", relay.id()));
    match reported {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => fail(USAGE_ERROR, &error.to_string()),
    }
}

/// Exits once the owner is gone, so the relay never depends on a pid
/// namespace to end it, and on any accept error that will not clear.
fn relay(owner: Owner, target: &Path) -> ExitCode {
    if close_inherited(None).is_err() {
        return ExitCode::FAILURE;
    }
    let listener = match io::stdin().as_fd().try_clone_to_owned() {
        Ok(fd) => TcpListener::from(fd),
        Err(_) => return ExitCode::FAILURE,
    };
    thread::spawn(move || {
        while owner.alive() {
            thread::sleep(OWNER_POLL);
        }
        std::process::exit(0)
    });
    loop {
        match listener.accept() {
            Ok((tcp, _)) => {
                let target = target.to_path_buf();
                thread::spawn(move || relay_one(tcp, &target));
            }
            Err(error) if out_of_resources(&error) => thread::sleep(RESOURCE_BACKOFF),
            Err(error) if passes(&error) => {}
            Err(_) => return ExitCode::FAILURE,
        }
    }
}

fn out_of_resources(error: &io::Error) -> bool {
    error_is(
        error,
        &[Errno::EMFILE, Errno::ENFILE, Errno::ENOBUFS, Errno::ENOMEM],
    )
}

/// accept(2) on Linux passes on a pending connection's network errors, and
/// says to retry them as EAGAIN.
fn passes(error: &io::Error) -> bool {
    error_is(
        error,
        &[
            Errno::EINTR,
            Errno::EAGAIN,
            Errno::ECONNABORTED,
            Errno::EPROTO,
            Errno::ENETDOWN,
            Errno::ENOPROTOOPT,
            Errno::EHOSTDOWN,
            Errno::ENONET,
            Errno::EHOSTUNREACH,
            Errno::EOPNOTSUPP,
            Errno::ENETUNREACH,
            Errno::EPERM,
        ],
    )
}

fn error_is(error: &io::Error, errnos: &[Errno]) -> bool {
    error
        .raw_os_error()
        .is_some_and(|raw| errnos.contains(&Errno::from_raw(raw)))
}

/// Each direction half-closes its far side at EOF, so a reader on either end
/// sees the other end finish.
fn relay_one(tcp: TcpStream, target: &Path) -> io::Result<()> {
    let unix = UnixStream::connect(target)?;
    let (tcp_reader, unix_writer) = (tcp.try_clone()?, unix.try_clone()?);
    let upstream = thread::spawn(move || {
        let _ = io::copy(&mut &tcp_reader, &mut &unix_writer);
        let _ = unix_writer.shutdown(Shutdown::Write);
    });
    let _ = io::copy(&mut &unix, &mut &tcp);
    let _ = tcp.shutdown(Shutdown::Write);
    let _ = upstream.join();
    Ok(())
}
