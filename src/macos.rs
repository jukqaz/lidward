//! Everything that touches macOS. Reads go through public `IOKit`, libproc and
//! notify(3) calls; writes are fixed system commands with a timeout
//! (`pmset`, `caffeinate`) and one public power assertion.

use crate::ffi;
use crate::state::Power;
use core_foundation::base::CFType;
use core_foundation::boolean::CFBoolean;
use core_foundation::dictionary::CFDictionary;
use core_foundation::number::CFNumber;
use core_foundation::string::CFString;
use nix::errno::Errno;
use nix::fcntl::{fcntl, FcntlArg, FdFlag};
use nix::poll::{poll, PollFd, PollFlags, PollTimeout};
use nix::sys::event::{EvFlags, EventFilter, FilterFlag, KEvent, Kqueue};
use nix::time::{clock_gettime, ClockId};
use std::io::Read;
use std::os::fd::AsFd;
use std::os::raw::c_int;
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use wait_timeout::ChildExt;

/// Cache only a successful registration. During early startup notify(3) may
/// be unavailable, so the next power or thermal sample must be able to retry.
fn notify_token(
    cell: &Mutex<Option<c_int>>,
    register: impl FnOnce() -> Option<c_int>,
) -> Option<c_int> {
    let mut token = cell
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    if token.is_none() {
        *token = register();
    }
    *token
}

pub const CMD_TIMEOUT: Duration = Duration::from_secs(5);

// ---------- errors ----------

#[derive(Debug, thiserror::Error)]
pub enum CmdError {
    #[error("{program}: can't start: {source}")]
    Spawn {
        program: String,
        source: std::io::Error,
    },
    #[error("{program} {args}: timed out after {secs}s")]
    Timeout {
        program: String,
        args: String,
        secs: u64,
    },
    #[error("{program} {args}: {status}: {stderr}")]
    Failed {
        program: String,
        args: String,
        status: String,
        stderr: String,
    },
}

/// Run a fixed command with a timeout. A hung command is killed, so it can
/// never freeze the daemon loop.
pub fn run(program: &str, args: &[&str], timeout: Duration) -> Result<String, CmdError> {
    let start = Instant::now();
    let mut child = Command::new(program)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|source| CmdError::Spawn {
            program: program.into(),
            source,
        })?;
    let deadline = start + timeout;
    let out = drain(child.stdout.take(), deadline);
    let err = drain(child.stderr.take(), deadline);
    let Ok(Some(status)) = child.wait_timeout(timeout) else {
        let _ = child.kill();
        let _ = child.wait();
        return Err(CmdError::Timeout {
            program: program.into(),
            args: args.join(" "),
            secs: timeout.as_secs(),
        });
    };
    let stdout = out.join().unwrap_or_default();
    let stderr = err.join().unwrap_or_default().trim().to_string();
    if status.success() {
        Ok(stdout)
    } else {
        Err(CmdError::Failed {
            program: program.into(),
            args: args.join(" "),
            status: status.to_string(),
            stderr,
        })
    }
}

/// Drain both streams concurrently. A descendant may inherit a pipe: keep
/// output already read and close our end at the same deadline as the command.
fn drain(
    pipe: Option<impl Read + AsFd + Send + 'static>,
    deadline: Instant,
) -> std::thread::JoinHandle<String> {
    std::thread::spawn(move || {
        let Some(mut pipe) = pipe else {
            return String::new();
        };
        let mut out = Vec::new();
        let mut buf = [0u8; 8192];
        while let Some(left) = deadline.checked_duration_since(Instant::now()) {
            let timeout = PollTimeout::try_from(left.max(Duration::from_millis(1)))
                .unwrap_or(PollTimeout::MAX);
            let ready = {
                let mut fds = [PollFd::new(pipe.as_fd(), PollFlags::POLLIN)];
                poll(&mut fds, timeout)
            };
            match ready {
                Err(Errno::EINTR) => continue,
                Ok(n) if n > 0 => {}
                _ => break,
            }
            match pipe.read(&mut buf) {
                Ok(0) | Err(_) => break,
                Ok(n) => out.extend_from_slice(&buf[..n]),
            }
        }
        String::from_utf8_lossy(&out).into_owned()
    })
}

/// Start a short-lived helper and reap it on a thread. Used for `caffeinate`
/// holds that must outlive the call but never the given number of seconds.
fn spawn_detached(program: &str, args: &[&str]) -> Result<(), CmdError> {
    let mut child = Command::new(program)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|source| CmdError::Spawn {
            program: program.into(),
            source,
        })?;
    std::thread::spawn(move || {
        let _ = child.wait();
    });
    Ok(())
}

// ---------- reads ----------

/// How long a cached power source is trusted without a change notification.
const POWER_RECHECK_MS: u64 = 30_000;

/// Which source is powering the Mac right now. Asking powerd costs an IPC
/// round trip, so the answer is kept until macOS posts a power source change
/// (or for `POWER_RECHECK_MS`, in case a notification is missed).
pub fn power() -> Power {
    power_source(false)
}

pub(crate) fn power_source(refresh: bool) -> Power {
    static TOKEN: Mutex<Option<c_int>> = Mutex::new(None);
    static LAST: Mutex<Option<(Power, u64)>> = Mutex::new(None);
    let token = notify_token(&TOKEN, || {
        ffi::notify_register("com.apple.system.powersources.source")
    });
    // The first check after registering always reports a change.
    let changed = token.is_none_or(ffi::notify_changed);
    let now = monotonic_ms();
    let mut last = LAST
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    cached_power(&mut last, now, refresh || changed, read_power)
}

fn cached_power(
    last: &mut Option<(Power, u64)>,
    now: u64,
    refresh: bool,
    read: impl FnOnce() -> Power,
) -> Power {
    if let Some((p, at)) = *last {
        if !refresh && now.saturating_sub(at) < POWER_RECHECK_MS {
            return p;
        }
    }
    let p = read();
    // Retry an unavailable source on the next tick, even without a notification.
    *last = (p != Power::Unknown).then_some((p, now));
    p
}

fn read_power() -> Power {
    match ffi::providing_power_source().as_deref() {
        Some("AC Power") => Power::Ac,
        Some("Battery Power") => Power::Battery,
        _ => Power::Unknown,
    }
}

/// Reads one property of the first service of `class`. The service lookup is
/// the expensive part and these services live as long as the Mac is up, so
/// each one is looked up once. A missing value looks the service up again in
/// case it was replaced.
fn registry_property(class: &'static str, key: &str) -> Option<CFType> {
    static SERVICES: Mutex<Vec<(&str, ffi::IoService)>> = Mutex::new(Vec::new());
    let key = CFString::new(key);
    let mut services = SERVICES
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    let cached = services.iter().position(|(c, _)| *c == class);
    if let Some(i) = cached {
        if let Some(v) = services[i].1.property(&key) {
            return Some(v);
        }
        // Dropping the stale service releases it.
        services.swap_remove(i);
    }
    let service = ffi::IoService::matching(class)?;
    let value = service.property(&key);
    services.push((class, service));
    value
}

fn as_bool(value: &CFType) -> Option<bool> {
    if let Some(b) = value.downcast::<CFBoolean>() {
        return Some(b.into());
    }
    value.downcast::<CFNumber>()?.to_i64().map(|n| n != 0)
}

fn as_i64(value: &CFType) -> Option<i64> {
    value.downcast::<CFNumber>()?.to_i64()
}

/// The live kernel value of `SleepDisabled` (not the saved preference that
/// `pmset -g` prints, which powerd applies a moment later).
pub fn sleep_disabled() -> Option<bool> {
    as_bool(&registry_property("IOPMrootDomain", "SleepDisabled")?)
}

pub fn lid_closed() -> Option<bool> {
    as_bool(&registry_property("IOPMrootDomain", "AppleClamshellState")?)
}

/// The kernel's current lid-close policy, not proof of a physical monitor.
pub fn clamshell_causes_sleep() -> Option<bool> {
    as_bool(&registry_property(
        "IOPMrootDomain",
        "AppleClamshellCausesSleep",
    )?)
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct BatteryInfo {
    pub percent: Option<u8>,
    /// Negative while discharging, in mA.
    pub amperage_ma: Option<i64>,
    pub external: Option<bool>,
    pub charging: Option<bool>,
}

pub fn battery() -> BatteryInfo {
    let get = |k: &str| registry_property("AppleSmartBattery", k);
    BatteryInfo {
        percent: get("CurrentCapacity")
            .and_then(|v| as_i64(&v))
            .and_then(|p| u8::try_from(p.clamp(0, 100)).ok()),
        amperage_ma: get("InstantAmperage").and_then(|v| as_i64(&v)),
        external: get("ExternalConnected").and_then(|v| as_bool(&v)),
        charging: get("IsCharging").and_then(|v| as_bool(&v)),
    }
}

/// Darwin thermal pressure: 0 nominal, 1 moderate, 2 heavy, 3 trapping, 4 sleeping.
pub fn thermal_pressure() -> Option<u64> {
    static TOKEN: Mutex<Option<c_int>> = Mutex::new(None);
    let token = notify_token(&TOKEN, || {
        ffi::notify_register("com.apple.system.thermalpressurelevel")
    })?;
    ffi::notify_state(token)
}

/// What people call the process: the outermost app bundle's name for anything
/// inside a `.app`, otherwise the executable's file name.
pub fn process_label(pid: u32) -> Option<String> {
    let path = ffi::process_path(c_int::try_from(pid).ok()?)?;
    Some(app_label(&path))
}

pub fn app_label(path: &str) -> String {
    path.split('/')
        .find_map(|seg| seg.strip_suffix(".app"))
        .or_else(|| path.rsplit('/').next())
        .unwrap_or(path)
        .to_string()
}

/// Identifies the current boot.
pub fn boot_id() -> String {
    ffi::sysctl_string("kern.bootsessionuuid").unwrap_or_default()
}

pub fn os_version() -> String {
    ffi::sysctl_string("kern.osproductversion").unwrap_or_else(|| "?".into())
}

pub fn model() -> String {
    ffi::sysctl_string("hw.model").unwrap_or_else(|| "?".into())
}

fn clock_ms(clock: ClockId) -> u64 {
    let Ok(ts) = clock_gettime(clock) else {
        return 0;
    };
    ts.tv_sec().cast_unsigned() * 1000 + ts.tv_nsec().cast_unsigned() / 1_000_000
}

/// Monotonic, keeps counting while the Mac sleeps, immune to clock changes.
pub fn monotonic_ms() -> u64 {
    clock_ms(ClockId::CLOCK_MONOTONIC)
}

/// Monotonic, stops while the Mac sleeps. The gap to `monotonic_ms` is sleep time.
pub fn uptime_ms() -> u64 {
    clock_ms(ClockId::from_raw(libc::CLOCK_UPTIME_RAW))
}

// ---------- waiting ----------

/// Stop signals interrupt the tick without waking the daemon for file changes.
/// EVFILT_SIGNAL also records delivery just before the wait begins.
pub struct Wake(Option<Kqueue>);

impl Wake {
    pub fn new(signals: &[c_int]) -> Self {
        let events: Vec<_> = signals
            .iter()
            .filter_map(|&sig| usize::try_from(sig).ok())
            .map(|sig| {
                KEvent::new(
                    sig,
                    EventFilter::EVFILT_SIGNAL,
                    EvFlags::EV_ADD | EvFlags::EV_CLEAR,
                    FilterFlag::empty(),
                    0,
                    0,
                )
            })
            .collect();
        Self(Kqueue::new().ok().filter(|kq| {
            fcntl(kq, FcntlArg::F_SETFD(FdFlag::FD_CLOEXEC)).is_ok()
                && kq.kevent(&events, &mut [], None).is_ok()
        }))
    }

    pub fn wait(&self, ms: u64, stop: &AtomicBool) {
        if stop.load(Ordering::Relaxed) {
            return;
        }
        if let Some(kq) = &self.0 {
            let ts = libc::timespec {
                tv_sec: (ms / 1000).cast_signed(),
                tv_nsec: ((ms % 1000) * 1_000_000).cast_signed(),
            };
            let mut events = [KEvent::new(
                0,
                EventFilter::EVFILT_SIGNAL,
                EvFlags::empty(),
                FilterFlag::empty(),
                0,
                0,
            )];
            if matches!(
                kq.kevent(&[], &mut events, Some(ts)),
                Ok(_) | Err(Errno::EINTR)
            ) {
                return;
            }
        }
        sleep_slices(ms, stop);
    }
}

fn sleep_slices(ms: u64, stop: &AtomicBool) {
    let mut left = ms;
    while left > 0 && !stop.load(Ordering::Relaxed) {
        let slice = left.min(100);
        std::thread::sleep(Duration::from_millis(slice));
        left -= slice;
    }
}

// ---------- writes ----------

pub fn set_sleep_disabled(on: bool) -> Result<(), CmdError> {
    run(
        "/usr/bin/pmset",
        &["-a", "disablesleep", if on { "1" } else { "0" }],
        CMD_TIMEOUT,
    )
    .map(|_| ())
}

pub fn sleep_now() -> Result<(), CmdError> {
    run("/usr/bin/pmset", &["sleepnow"], CMD_TIMEOUT).map(|_| ())
}

/// macOS refuses `pmset sleepnow` while the kernel still has
/// `SleepDisabled=1`, and powerd applies a just-written 0 a moment later.
/// An unreadable flag does not confirm release.
pub fn wait_sleep_allowed(limit: Duration) -> bool {
    let start = Instant::now();
    loop {
        if sleep_disabled() == Some(false) {
            return true;
        }
        if start.elapsed() >= limit {
            return false;
        }
        std::thread::sleep(Duration::from_millis(100));
    }
}

/// Declare user activity so a dark wake becomes a full wake.
pub fn promote_wake(seconds: u64) -> Result<(), CmdError> {
    spawn_detached("/usr/bin/caffeinate", &["-u", "-t", &seconds.to_string()])
}

const DISPLAY_NAME: &str = "lidward: keep the display awake so the screen doesn't lock";

/// A local ID can outlive powerd's record. Only an affirmative snapshot
/// for this process can tell us the assertion has disappeared.
pub fn display_active(pid: u32) -> Option<bool> {
    let all = ffi::assertions_by_process()?;
    if all.is_empty() {
        return None;
    }
    let Some(ours) = i32::try_from(pid)
        .ok()
        .and_then(|p| all.find(CFNumber::from(p)))
    else {
        return Some(false);
    };
    let key = CFString::new("AssertName");
    let expected = CFString::new(DISPLAY_NAME);
    for entry in ours.iter() {
        if entry.find(&key)?.downcast::<CFString>()? == expected {
            return Some(true);
        }
    }
    Some(false)
}

/// Names people know for coding agents, whose executables often carry a
/// version number or a platform suffix instead.
fn agent(path: &str) -> Option<&'static str> {
    let tool = path.rsplit('/').next().unwrap_or(path);
    if tool == "claude" || path.contains("/share/claude/versions/") {
        Some("Claude Code")
    } else if tool == "codex" || tool.starts_with("codex-") {
        Some("Codex")
    } else {
        None
    }
}

/// A task is a command-line tool asking macOS to stay awake. Apps and system
/// services ask all the time (music, calls, remote desktops), so they never
/// count. `parent` names who started `caffeinate`.
fn task_name(path: &str, parent: Option<&str>) -> Option<String> {
    let in_app = |p: &str| p.contains(".app/") && !p.contains(".app/Contents/Developer/");
    if let Some(name) = agent(path) {
        return Some(name.into());
    }
    if path == "/usr/bin/caffeinate" {
        return match parent {
            Some(p) => agent(p).map_or_else(
                || (!in_app(p)).then(|| "caffeinate".into()),
                |name| Some(name.into()),
            ),
            None => Some("caffeinate".into()),
        };
    }
    let system = [
        "/System/",
        "/Library/",
        "/usr/libexec/",
        "/usr/sbin/",
        "/usr/bin/",
        "/sbin/",
    ];
    if in_app(path) || system.iter().any(|dir| path.starts_with(dir)) {
        return None;
    }
    let tool = path.rsplit('/').next().filter(|t| !t.is_empty())?;
    (tool != "lidward" && tool != "lidward-cli").then(|| tool.into())
}

/// `None` when macOS can't list assertions, `Some(None)` when no task runs.
pub fn running_task() -> Option<Option<String>> {
    let all = ffi::assertions_by_process()?;
    let key = CFString::new("AssertType");
    let keeps_awake = |entry: &CFDictionary<CFString, CFType>| {
        entry
            .find(&key)
            .and_then(|kind| kind.downcast::<CFString>())
            .is_some_and(|kind| {
                [
                    "PreventUserIdleSystemSleep",
                    "NoIdleSleepAssertion",
                    "PreventSystemSleep",
                ]
                .iter()
                .any(|k| kind == *k)
            })
    };
    let mut names: Vec<String> = ffi::assertion_owners(&all)
        .into_iter()
        .filter(|pid| {
            all.find(CFNumber::from(*pid))
                .is_some_and(|list| list.iter().any(|entry| keeps_awake(&entry)))
        })
        .filter_map(|pid| {
            let parent = ffi::parent_pid(pid).and_then(ffi::process_path);
            task_name(&ffi::process_path(pid)?, parent.as_deref())
        })
        .collect();
    names.sort();
    Some(names.into_iter().next())
}

/// Released on drop or when the daemon or installer exits.
pub struct DisplayAssertion {
    id: Option<u32>,
}

impl DisplayAssertion {
    pub fn new() -> Self {
        DisplayAssertion { id: None }
    }

    pub fn held(&self) -> bool {
        self.id.is_some()
    }

    /// Never forget a potentially live ID on a failed read or release.
    pub fn forget_if_lost(&mut self, active: Option<bool>) -> bool {
        active == Some(false) && self.id.take().is_some()
    }

    pub fn set(&mut self, on: bool) -> Result<(), String> {
        self.set_with(on, Self::create, ffi::assertion_release)
    }

    fn set_with(
        &mut self,
        on: bool,
        create: impl FnOnce() -> Result<u32, String>,
        release: impl FnOnce(u32) -> c_int,
    ) -> Result<(), String> {
        match (on, self.id) {
            (true, None) => self.id = Some(create()?),
            (false, Some(id)) => {
                let rc = release(id);
                if rc != 0 {
                    return Err(format!("IOPMAssertionRelease failed: {rc:#x}"));
                }
                self.id = None;
            }
            _ => {}
        }
        Ok(())
    }

    fn create() -> Result<u32, String> {
        let kind = CFString::new("PreventUserIdleDisplaySleep");
        let name = CFString::new(DISPLAY_NAME);
        ffi::assertion_create(&kind, &name)
            .map_err(|rc| format!("IOPMAssertionCreateWithName failed: {rc:#x}"))
    }
}

impl Drop for DisplayAssertion {
    fn drop(&mut self) {
        let _ = self.set(false);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn display_release_failure_retries_the_same_id_and_never_duplicates_it() {
        // Never pass synthetic IDs to IOKit, including on panic.
        let mut a = std::mem::ManuallyDrop::new(DisplayAssertion::new());
        let no_create = || panic!("unexpected create");
        let no_release = |_| panic!("unexpected release");
        a.set_with(true, || Ok(9), no_release).unwrap();
        assert!(a
            .set_with(false, no_create, |id| {
                assert_eq!(id, 9);
                -1
            })
            .is_err());
        assert!(a.held());
        for read in [None, Some(true)] {
            assert!(!a.forget_if_lost(read));
            a.set_with(true, no_create, no_release).unwrap();
        }
        a.set_with(false, no_create, |id| {
            assert_eq!(id, 9);
            0
        })
        .unwrap();
        assert!(!a.held());
        a.set_with(false, no_create, no_release).unwrap();
    }

    #[test]
    fn display_loss_recreates_only_a_requested_hold_and_retries_failed_creation() {
        for want in [false, true] {
            let mut a = std::mem::ManuallyDrop::new(DisplayAssertion { id: Some(8) });
            let no_release = |_| panic!("the old ID was lost");
            assert!(a.forget_if_lost(Some(false)));
            assert!(!a.held());
            assert!(!a.forget_if_lost(Some(false)));
            let result = a.set_with(want, || Err("powerd unavailable".into()), no_release);
            assert_eq!(result.is_err(), want);
            assert!(!a.held());
            a.set_with(want, || Ok(9), no_release).unwrap();
            a.set_with(want, || panic!("duplicate"), no_release)
                .unwrap();
            assert_eq!(a.id, want.then_some(9));
        }
    }

    #[test]
    fn run_reports_failure_and_timeout() {
        assert_eq!(run("/bin/echo", &["hi"], CMD_TIMEOUT).unwrap(), "hi\n");
        assert!(matches!(
            run("/bin/sh", &["-c", "echo no >&2; exit 3"], CMD_TIMEOUT),
            Err(CmdError::Failed { ref stderr, .. }) if stderr == "no"
        ));
        let t = Instant::now();
        assert!(matches!(
            run("/bin/sleep", &["5"], Duration::from_millis(300)),
            Err(CmdError::Timeout { .. })
        ));
        assert!(t.elapsed() < Duration::from_secs(2));
    }

    #[test]
    fn run_does_not_wait_for_a_grandchild_holding_the_pipe() {
        let t = Instant::now();
        // The shell exits at once, but its background `sleep` keeps stdout open.
        let r = run(
            "/bin/sh",
            &["-c", "sleep 4 & echo started"],
            Duration::from_secs(1),
        );
        assert_eq!(r.unwrap(), "started\n");
        assert!(
            t.elapsed() < Duration::from_millis(2500),
            "{:?}",
            t.elapsed()
        );
    }

    #[test]
    fn only_command_line_tools_count_as_tasks() {
        let shell = Some("/bin/zsh");
        for (path, parent, name) in [
            ("/usr/bin/caffeinate", shell, Some("caffeinate")),
            ("/usr/bin/caffeinate", None, Some("caffeinate")),
            (
                "/usr/bin/caffeinate",
                Some("/Users/me/.local/share/claude/versions/2.1.9"),
                Some("Claude Code"),
            ),
            (
                "/usr/bin/caffeinate",
                Some("/Users/me/.local/bin/claude"),
                Some("Claude Code"),
            ),
            // An app that keeps the Mac awake for its own reasons.
            (
                "/usr/bin/caffeinate",
                Some("/Applications/Awake.app/Contents/MacOS/Awake"),
                None,
            ),
            ("/opt/homebrew/bin/codex", shell, Some("Codex")),
            (
                "/opt/codex-darwin-arm64/codex-aarch64-apple-darwin",
                shell,
                Some("Codex"),
            ),
            ("/opt/homebrew/bin/ffmpeg", shell, Some("ffmpeg")),
            (
                "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild",
                shell,
                Some("xcodebuild"),
            ),
            ("/Applications/Remote.app/Contents/MacOS/Remote", None, None),
            (
                "/System/Library/CoreServices/powerd.bundle/powerd",
                None,
                None,
            ),
            ("/usr/libexec/sharingd", None, None),
            ("/usr/sbin/coreaudiod", None, None),
            ("/Library/PrivilegedHelperTools/helper", None, None),
            ("/usr/local/libexec/lidward", None, None),
            ("/", None, None),
        ] {
            assert_eq!(
                task_name(path, parent).as_deref(),
                name,
                "{path} {parent:?}"
            );
        }
    }

    #[test]
    #[ignore = "creates a real power assertion on this Mac"]
    fn a_running_caffeinate_is_a_task() {
        let mut child = Command::new("/usr/bin/caffeinate")
            .args(["-i", "-t", "20"])
            .spawn()
            .unwrap();
        let found = (0..50).any(|_| {
            std::thread::sleep(Duration::from_millis(100));
            running_task().flatten().is_some()
        });
        let _ = child.kill();
        let _ = child.wait();
        assert!(found);
    }

    /// Holds a real display assertion for a moment on this Mac.
    #[test]
    #[ignore = "creates a real power assertion on this Mac"]
    fn display_assertion_round_trip() {
        let pid = std::process::id();
        let mut a = DisplayAssertion::new();
        a.set(true).unwrap();
        assert_eq!(display_active(pid), Some(true));
        a.set(false).unwrap();
        assert_eq!(display_active(pid), Some(false));
    }

    #[test]
    fn transient_registration_error_is_not_cached() {
        let token = Mutex::new(None);
        assert_eq!(notify_token(&token, || None), None);
        assert_eq!(notify_token(&token, || Some(42)), Some(42));
        assert_eq!(
            notify_token(&token, || panic!("duplicate registration")),
            Some(42)
        );
    }

    #[test]
    fn wake_ends_early_on_a_signal() {
        let flag = std::sync::Arc::new(AtomicBool::new(false));
        let handler =
            signal_hook::flag::register(libc::SIGUSR2, std::sync::Arc::clone(&flag)).unwrap();
        let wake = Wake::new(&[libc::SIGUSR2]);
        let quiet = Instant::now();
        wake.wait(50, &flag);
        assert!(quiet.elapsed() >= Duration::from_millis(40));
        let sender = std::thread::spawn(|| {
            std::thread::sleep(Duration::from_millis(100));
            let me = nix::unistd::Pid::from_raw(i32::try_from(std::process::id()).unwrap());
            nix::sys::signal::kill(me, nix::sys::signal::Signal::SIGUSR2).unwrap();
        });
        let t = Instant::now();
        wake.wait(5_000, &flag);
        sender.join().unwrap();
        // kqueue can wake this thread before a different thread runs the
        // signal handler. Both must finish within the original one second.
        while !flag.load(Ordering::Relaxed) && t.elapsed() < Duration::from_secs(1) {
            std::thread::sleep(Duration::from_millis(1));
        }
        signal_hook::low_level::unregister(handler);
        assert!(flag.load(Ordering::Relaxed));
        assert!(t.elapsed() < Duration::from_secs(1), "{:?}", t.elapsed());
    }

    #[test]
    fn unknown_power_expires_immediately_and_wake_replaces_a_cached_source() {
        let mut last = Some((Power::Ac, 0));
        assert_eq!(
            cached_power(&mut last, 10, false, || panic!("unexpected IPC")),
            Power::Ac
        );
        assert_eq!(
            cached_power(&mut last, 11, true, || Power::Unknown),
            Power::Unknown
        );
        assert_eq!(
            cached_power(&mut last, 12, false, || Power::Battery),
            Power::Battery
        );
        assert_eq!(cached_power(&mut last, 13, true, || Power::Ac), Power::Ac);
        assert_eq!(
            cached_power(&mut last, 14, false, || panic!("unexpected IPC")),
            Power::Ac
        );
    }

    #[test]
    fn cached_reads_stay_consistent() {
        // Repeated reads go through the cached service and power source.
        let first = (
            power(),
            lid_closed(),
            sleep_disabled(),
            battery().percent.is_some(),
        );
        for _ in 0..20 {
            assert_eq!(
                first,
                (
                    power(),
                    lid_closed(),
                    sleep_disabled(),
                    battery().percent.is_some()
                )
            );
        }
    }
}
