//! Paths and the small files lidward keeps on disk.

use crate::conditions::{Conditions, Reason};
use crate::macos::Readings;
use nix::fcntl::{fcntl, FcntlArg};
use serde::{Deserialize, Serialize};
use std::fs::{self, File, OpenOptions, TryLockError};
use std::io::{self, Read, Write};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const MAX_FILE_BYTES: u64 = 4096;
const LOCK_WAIT_MS: u64 = 3_000;
pub const LABEL: &str = "io.github.jukqaz.lidward";
pub const GUARD_LABEL: &str = "io.github.jukqaz.lidward.guard";

// ---------- paths ----------

/// `LIDWARD_ROOT` relocates every path, for dry runs and tests.
fn root() -> PathBuf {
    std::env::var_os("LIDWARD_ROOT").map_or_else(|| PathBuf::from("/"), PathBuf::from)
}

pub fn root_overridden() -> bool {
    std::env::var_os("LIDWARD_ROOT").is_some()
}

fn under(path: &str) -> PathBuf {
    root().join(path.trim_start_matches('/'))
}

pub fn bin_path() -> PathBuf {
    under("usr/local/libexec/lidward")
}
pub fn link_path() -> PathBuf {
    under("usr/local/bin/lidward")
}
pub fn plist_path() -> PathBuf {
    under(&format!("Library/LaunchDaemons/{LABEL}.plist"))
}
pub fn guard_plist_path() -> PathBuf {
    under(&format!("Library/LaunchDaemons/{GUARD_LABEL}.plist"))
}
pub fn support_dir() -> PathBuf {
    under("Library/Application Support/lidward")
}
/// Administrators may write here without a password; the daemon only reads it.
pub fn control_dir() -> PathBuf {
    support_dir().join("control")
}
pub fn conditions_path() -> PathBuf {
    control_dir().join("conditions.json")
}
/// Where the app says it is, and the number that finds it after a move.
pub fn app_path() -> PathBuf {
    control_dir().join("app")
}
pub fn owner_path() -> PathBuf {
    support_dir().join("owner.json")
}
pub fn runstate_path() -> PathBuf {
    support_dir().join("runstate.json")
}
pub fn guard_state_path() -> PathBuf {
    support_dir().join("guard.json")
}
pub fn run_dir() -> PathBuf {
    under("var/run/lidward")
}
pub fn status_path() -> PathBuf {
    run_dir().join("status.json")
}
pub fn lock_path() -> PathBuf {
    run_dir().join("daemon.lock")
}
/// One change at a time, so two writers can't drop each other's choice.
pub fn control_lock() -> io::Result<File> {
    let dir = File::open(control_dir())?;
    // Others may hold it for a moment, but not keep the user waiting.
    for _ in 0..LOCK_WAIT_MS / 25 {
        match dir.try_lock() {
            Ok(()) => return Ok(dir),
            Err(TryLockError::WouldBlock) => std::thread::sleep(Duration::from_millis(25)),
            Err(TryLockError::Error(e)) => return Err(e),
        }
    }
    Err(io::Error::from(io::ErrorKind::TimedOut))
}
/// Guard and teardown must own the daemon's lifetime lock to change ownership.
pub fn daemon_lock() -> io::Result<File> {
    fs::create_dir_all(run_dir())?;
    let file = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW)
        .open(lock_path())?;
    // Whoever may read it may also lock it. The lock itself matters more than
    // a mode that can't be changed, as on a full disk.
    let _ = file.set_permissions(fs::Permissions::from_mode(0o600));
    file.try_lock()?;
    Ok(file)
}
pub fn log_dir() -> PathBuf {
    under("var/log/lidward")
}
/// The app's own log, of the user who asks.
pub fn app_log_dir() -> Option<PathBuf> {
    let home = PathBuf::from(std::env::var_os("HOME")?);
    Some(
        root()
            .join(home.strip_prefix("/").ok()?)
            .join("Library/Logs/Lidward"),
    )
}
pub fn stderr_log_path() -> PathBuf {
    log_dir().join("stderr.log")
}
// ---------- time ----------

pub fn now_s() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
}

pub fn local_time(secs: i64) -> String {
    jiff::Timestamp::from_second(secs).map_or_else(
        |_| secs.to_string(),
        |t| {
            t.to_zoned_datetime(jiff::tz::TimeZone::system())
                .strftime("%Y-%m-%d %H:%M:%S")
                .to_string()
        },
    )
}

pub fn human_secs(secs: u64) -> String {
    let (d, h, m, s) = (
        secs / 86_400,
        secs % 86_400 / 3_600,
        secs % 3_600 / 60,
        secs % 60,
    );
    match (d, h, m) {
        (0, 0, 0) => format!("{s}s"),
        (0, 0, _) => format!("{m}m {s}s"),
        (0, _, _) => format!("{h}h {m}m"),
        _ => format!("{d}d {h}h"),
    }
}

/// Parses `90s`, `30m`, `2h`, `1d`, `1h30m`. A bare number means minutes.
pub fn parse_duration(text: &str) -> Option<i64> {
    let text = text.trim();
    if text.is_empty() {
        return None;
    }
    if let Ok(minutes) = text.parse::<i64>() {
        return minutes.checked_mul(60).filter(|s| *s > 0);
    }
    let mut total: i64 = 0;
    let mut number = String::new();
    for c in text.chars() {
        if c.is_ascii_digit() {
            number.push(c);
            continue;
        }
        let n: i64 = number.parse().ok()?;
        number.clear();
        let unit = match c {
            's' => 1,
            'm' => 60,
            'h' => 3_600,
            'd' => 86_400,
            _ => return None,
        };
        total = total.checked_add(n.checked_mul(unit)?)?;
    }
    if !number.is_empty() || total == 0 {
        return None;
    }
    Some(total)
}

// ---------- reading and writing ----------

/// Write via a temp file and rename, so readers never see half a file.
/// `durable` adds an fsync for files that must survive a power cut.
pub fn write_atomic(path: &Path, data: &[u8], mode: u32, durable: bool) -> io::Result<()> {
    let dir = path
        .parent()
        .ok_or_else(|| io::Error::other("no parent dir"))?;
    fs::create_dir_all(dir)?;
    let (fd, tmp) = nix::unistd::mkstemp(&dir.join(".lidward.XXXXXX"))?;
    let mut f = File::from(fd);
    let result = (|| {
        f.write_all(data)?;
        f.set_permissions(fs::Permissions::from_mode(mode))?;
        if durable {
            f.sync_all()?;
        }
        fs::rename(&tmp, path)
    })();
    if result.is_err() {
        let _ = fs::remove_file(tmp);
    }
    result
}

/// Refuse pipes, devices and symlinks. Polling must never wait for a writer.
pub fn open_regular(path: &Path) -> io::Result<File> {
    let f = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)?;
    if !f.metadata()?.is_file() {
        return Err(io::Error::other("not a regular file"));
    }
    Ok(f)
}

fn read_bounded(path: &Path, limit: u64) -> io::Result<String> {
    let mut text = String::new();
    open_regular(path)?
        .take(limit + 1)
        .read_to_string(&mut text)?;
    if text.len() as u64 > limit {
        return Err(io::Error::other(format!("larger than {limit} bytes")));
    }
    Ok(text)
}

pub fn read_small(path: &Path) -> io::Result<Option<String>> {
    match read_bounded(path, MAX_FILE_BYTES) {
        Ok(text) => Ok(Some(text)),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e),
    }
}

fn change_time(path: &Path) -> Option<(i64, i64)> {
    let m = fs::symlink_metadata(path).ok()?;
    Some((m.ctime(), m.ctime_nsec()))
}

pub(crate) fn remove_if_present(path: &Path) -> io::Result<()> {
    match fs::remove_file(path) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        result => result,
    }
}

/// Whether the app left the Applications folder it was in and isn't anywhere
/// else on that volume. Other places say nothing: a download is about to move,
/// and other volumes come and go.
pub fn app_gone() -> bool {
    read_small(&app_path())
        .ok()
        .flatten()
        .is_some_and(|note| left_applications(&note))
}

/// The note is the app's path and the file number of its folder.
fn left_applications(note: &str) -> bool {
    let Some((path, number)) = note.split_once('\n') else {
        return false;
    };
    path.starts_with('/')
        && path.contains("/Applications/")
        && path.ends_with(".app")
        && !path.starts_with("/Volumes/")
        && fs::symlink_metadata(path).is_err_and(|e| e.kind() == io::ErrorKind::NotFound)
        && !number.parse().is_ok_and(|n| moved(Path::new(path), n))
}

/// Whether the app only moved or got another name, which keeps its number. In
/// the Trash it is gone, and so is one that can't be located: the daemon may
/// not be allowed to look in there.
fn moved(path: &Path, number: u64) -> bool {
    let locate = || {
        // The volume's own number can change with a restart, so ask a folder.
        let volume = path
            .ancestors()
            .skip(1)
            .find_map(|p| fs::metadata(p).ok())?;
        let app = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_EVTONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW)
            .open(format!("/.vol/{}/{number}", volume.dev()))
            .ok()?;
        let mut place = PathBuf::new();
        fcntl(&app, FcntlArg::F_GETPATH(&mut place)).ok()?;
        Some(place)
    };
    locate().is_some_and(|place| {
        place.extension().is_some_and(|e| e == "app")
            && !place
                .iter()
                .any(|part| part == ".Trash" || part == ".Trashes")
    })
}

// ---------- ownership (survives daemon restarts and reboots) ----------

#[derive(Serialize, Deserialize, Default, Clone, Debug, PartialEq)]
pub struct Owner {
    pub owned: bool,
    pub releasing: bool,
    pub boot_id: String,
}

pub fn load_owner() -> io::Result<Owner> {
    match read_small(&owner_path())? {
        None => Ok(Owner::default()),
        Some(text) => serde_json::from_str(&text).map_err(io::Error::other),
    }
}

/// If removing a marker failed before a crash, a newer live status can
/// disprove ownership. Status alone can never grant it.
pub fn reported_clear() -> bool {
    let (Some(marker), Some(report)) = (change_time(&owner_path()), change_time(&status_path()))
    else {
        return false;
    };
    report > marker
        && read_status().is_some_and(|s| {
            !s.dry_run
                && !s.owned
                && s.pending_sleep_disabled.is_none()
                && s.sleep_disabled == Some(false)
        })
}

pub fn save_owner(owner: &Owner) -> io::Result<()> {
    // A confirmed clear needs no new allocation, even on a full disk.
    if !owner.owned {
        return remove_if_present(&owner_path());
    }
    let data = serde_json::to_vec(owner).map_err(io::Error::other)?;
    write_atomic(&owner_path(), &data, 0o644, true)
}

// ---------- run state (detects crashes and unclean stops) ----------

/// Only measured time can be resumed. Recovery always needs fresh readings.
#[derive(Serialize, Deserialize, Default, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(default)]
pub struct Protection {
    pub hot: bool,
    /// The last temperature, to judge by until there is a new one.
    pub celsius: Option<i64>,
    pub low: bool,
    pub heat_ms: u64,
    pub drain_ms: u64,
    pub drain_baseline: Option<u8>,
    pub sampled_ms: u64,
    /// Time spent awake on battery with the lid closed.
    pub closed_ms: u64,
    /// The lid closed on a Mac that stayed awake: lock it when it opens, even
    /// if the service restarts in between.
    pub closed_awake: bool,
    /// Turned off by the user on external power,
    pub power_muted: bool,
    /// and when they last did, as in `Memory`.
    pub off_at: Option<i64>,
    /// The hold to go on with, and how long it has outlasted the power.
    pub held: Option<Reason>,
    pub linger_ms: u64,
}

#[derive(Serialize, Deserialize, Default, Clone, Debug)]
pub struct RunState {
    pub pid: u32,
    pub version: String,
    pub boot_id: String,
    pub started_at: i64,
    pub clean_exit: bool,
    pub unclean_exits: u64,
    pub protection: Protection,
}

impl RunState {
    pub fn same_boot(&self, boot: &str) -> bool {
        !boot.is_empty() && self.boot_id == boot
    }

    pub fn resume(&mut self, boot: String, previous: Option<RunState>) {
        if let Some(prev) = previous {
            self.protection = if prev.same_boot(&boot) {
                prev.protection
            } else {
                // The user's choice outlasts a reboot, measurements don't.
                Protection {
                    power_muted: prev.protection.power_muted,
                    off_at: prev.protection.off_at,
                    ..Protection::default()
                }
            };
            self.unclean_exits = prev
                .unclean_exits
                .saturating_add(u64::from(!prev.clean_exit));
        }
        self.boot_id = boot;
    }
}

pub fn load_runstate() -> io::Result<Option<RunState>> {
    read_small(&runstate_path())?
        .map(|text| serde_json::from_str(&text).map_err(io::Error::other))
        .transpose()
}

pub fn save_runstate(state: &RunState) -> io::Result<()> {
    if state.boot_id.is_empty() {
        return Err(io::Error::other(
            "boot not confirmed; preserving recovery record",
        ));
    }
    let data = serde_json::to_vec(state).map_err(io::Error::other)?;
    write_atomic(&runstate_path(), &data, 0o644, true)
}

// ---------- status (written by the daemon, read by the CLI and the app) ----------

#[derive(Serialize, Deserialize, Default, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct Status {
    pub version: String,
    pub pid: u32,
    pub updated_at: i64,
    pub started_at: i64,
    pub dry_run: bool,
    pub power: String,
    pub battery_percent: Option<u8>,
    pub discharging: bool,
    pub lid_closed: Option<bool>,
    pub clamshell_sleeps: Option<bool>,
    pub sleep_disabled: Option<bool>,
    pub pending_sleep_disabled: Option<bool>,
    pub owned: bool,
    pub phase: String,
    pub reason: Option<String>,
    pub grace_remaining_s: Option<u64>,
    /// The user turned it off, so connected power doesn't count for now.
    pub power_muted: bool,
    /// Minutes awake on battery with the lid closed, towards `closed_hours`.
    pub closed_min: u64,
    /// What the user chose, with only a timer that is still running.
    pub conditions: Conditions,
    pub display_held: bool,
    pub display_requested: Option<bool>,
    pub thermal_pressure: Option<u64>,
    pub readings: Readings,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub settings_error: Option<String>,
    pub conflicts: u64,
    pub last_conflict_at: Option<i64>,
    pub errors: u64,
    pub last_error: Option<String>,
    pub last_error_at: Option<i64>,
    pub recent: Vec<String>,
}

pub fn write_status(status: &Status) -> io::Result<()> {
    let data = serde_json::to_vec_pretty(status).map_err(io::Error::other)?;
    // Rewritten every few seconds and recreated at boot: no fsync needed.
    write_atomic(&status_path(), &data, 0o644, false)
}

pub fn read_status() -> Option<Status> {
    serde_json::from_str(&read_bounded(&status_path(), 128 * 1024).ok()?).ok()
}

/// The daemon rewrites the status at least every 10 s.
pub fn status_is_fresh(status: &Status, now_s: i64) -> bool {
    use nix::{errno::Errno, sys::signal::kill, unistd::Pid};
    let Ok(pid) = i32::try_from(status.pid) else {
        return false;
    };
    // Signal zero only probes existence. A user querying a root daemon gets EPERM.
    pid > 1
        && now_s.abs_diff(status.updated_at) <= 30
        && matches!(kill(Pid::from_raw(pid), None), Ok(()) | Err(Errno::EPERM))
}

/// The report of a daemon that is running now.
pub fn fresh_status() -> Option<Status> {
    read_status().filter(|s| status_is_fresh(s, now_s()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_confirmed_same_boot_resumes_protection() {
        let protection = Protection {
            hot: true,
            low: true,
            sampled_ms: 42,
            power_muted: true,
            off_at: Some(7),
            ..Protection::default()
        };
        // What the user turned off stays off.
        let rebooted = Protection {
            hot: false,
            low: false,
            sampled_ms: 0,
            ..protection
        };
        for clean_exit in [true, false] {
            for boot in ["boot", "next", ""] {
                let prior = RunState {
                    boot_id: "boot".into(),
                    clean_exit,
                    protection,
                    ..RunState::default()
                };
                let mut state = RunState::default();
                let bytes = serde_json::to_vec(&prior).unwrap();
                state.resume(boot.into(), serde_json::from_slice(&bytes).unwrap());
                assert_eq!(
                    state.protection,
                    if boot == "boot" { protection } else { rebooted }
                );
                assert_eq!(state.unclean_exits, u64::from(!clean_exit));
            }
        }
    }

    #[test]
    fn atomic_write_preserves_other_temps_and_cleans_up_failed_renames() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("mode");
        let stale = dir.path().join(format!(".mode.tmp{}", std::process::id()));
        fs::write(&stale, b"other").unwrap();
        write_atomic(&path, b"on", 0o664, false).unwrap();
        assert_eq!(fs::read(&stale).unwrap(), b"other");
        assert_eq!(fs::read(&path).unwrap(), b"on");
        assert_eq!(fs::metadata(&path).unwrap().mode() & 0o777, 0o664);
        let bad = dir.path().join("directory");
        fs::create_dir(&bad).unwrap();
        assert!(write_atomic(&bad, b"off", 0o644, true).is_err());
        assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 3);
    }

    #[test]
    fn durations() {
        assert_eq!(parse_duration("90s"), Some(90));
        assert_eq!(parse_duration("30m"), Some(1_800));
        assert_eq!(parse_duration("2h"), Some(7_200));
        assert_eq!(parse_duration("1h30m"), Some(5_400));
        assert_eq!(parse_duration("1d"), Some(86_400));
        assert_eq!(parse_duration("15"), Some(900));
        assert_eq!(parse_duration("0"), None);
        assert_eq!(parse_duration("2x"), None);
        assert_eq!(parse_duration("h"), None);
        assert_eq!(parse_duration("3h5"), None);
        assert_eq!(parse_duration(""), None);
        for value in [
            "-1",
            "-1h",
            "0s",
            "9223372036854775807",
            "18446744073709551615s",
            "9223372036854775807s1s",
            "9223372036854775807d",
        ] {
            assert_eq!(parse_duration(value), None, "{value}");
        }
    }

    #[test]
    fn human() {
        assert_eq!(human_secs(42), "42s");
        assert_eq!(human_secs(125), "2m 5s");
        assert_eq!(human_secs(7_500), "2h 5m");
        assert_eq!(human_secs(90_000), "1d 1h");
    }

    #[test]
    fn small_reads_refuse_symlinks_and_big_files() {
        let tmp = tempfile::tempdir().unwrap();
        let real = tmp.path().join("real");
        fs::write(&real, "on until=0\n").unwrap();
        assert_eq!(read_small(&real).unwrap().as_deref(), Some("on until=0\n"));
        let link = tmp.path().join("link");
        std::os::unix::fs::symlink(&real, &link).unwrap();
        assert!(read_small(&link).is_err());
        let big = tmp.path().join("big");
        fs::write(
            &big,
            vec![b'a'; usize::try_from(MAX_FILE_BYTES).unwrap() + 1],
        )
        .unwrap();
        assert!(read_small(&big).is_err());
        assert_eq!(read_small(&tmp.path().join("missing")).unwrap(), None);
    }

    #[test]
    fn only_an_app_missing_from_an_applications_folder_is_gone() {
        let tmp = tempfile::tempdir().unwrap();
        let folder = tmp.path().join("Applications");
        let app = folder.join("Lidward.app");
        // Nothing has this number.
        let gone = |path: &str| left_applications(&format!("{path}\n0"));
        let path = app.to_str().unwrap();
        fs::create_dir_all(&app).unwrap();
        assert!(!gone(path));
        fs::remove_dir(&app).unwrap();
        assert!(gone(path));
        assert!(!left_applications(path), "half a note says nothing");
        // Unreadable is not missing.
        fs::remove_dir(&folder).unwrap();
        fs::write(&folder, "").unwrap();
        assert!(!gone(path));
        for path in [
            "",
            "Applications/No Such.app",
            "/Applications/no-such-folder",
            "/Users/nobody/Downloads/No Such.app",
            "/Volumes/No Such/Applications/Lidward.app",
        ] {
            assert!(!gone(path), "{path}");
        }
    }

    #[test]
    fn a_moved_or_renamed_app_is_still_there_until_it_is_deleted() {
        let tmp = tempfile::tempdir().unwrap();
        let folder = tmp.path().join("Applications/Tools");
        fs::create_dir_all(&folder).unwrap();
        let app = folder.join("Lidward.app");
        fs::create_dir(&app).unwrap();
        let ino = fs::metadata(&app).unwrap().ino();
        let path = app.to_str().unwrap();
        let note = format!("{path}\n{ino}");
        assert!(!left_applications(&note));
        let move_to = |from: &Path, to: &str| {
            let to = tmp.path().join(to);
            fs::create_dir_all(to.parent().unwrap()).unwrap();
            fs::rename(from, &to).unwrap();
            to
        };
        let mut at = move_to(&app, "Applications/Keep Awake.app");
        assert!(!left_applications(&note), "renamed");
        assert!(left_applications(&format!("{path}\nx")));
        at = move_to(&at, "elsewhere/Lidward.app");
        assert!(!left_applications(&note), "moved");
        fs::remove_dir(&folder).unwrap();
        assert!(!left_applications(&note), "its old folder is gone, too");
        for trash in [".Trash", ".Trashes/501"] {
            at = move_to(&at, &format!("{trash}/Lidward.app"));
            assert!(left_applications(&note), "{trash}");
        }
        at = move_to(&at, "Lidward.app");
        assert!(!left_applications(&note), "put back somewhere");
        at = move_to(&at, "Lidward.old");
        assert!(left_applications(&note), "no app any more");
        fs::remove_dir(&at).unwrap();
        assert!(left_applications(&note), "deleted");
    }

    /// Opening a pipe would wait for a writer, and a link leads elsewhere.
    #[test]
    fn only_a_folder_counts_as_the_app() {
        let tmp = tempfile::tempdir().unwrap();
        let folder = tmp.path().join("Applications");
        fs::create_dir_all(folder.join("real.app")).unwrap();
        let [file, pipe, link] = ["file.app", "pipe.app", "link.app"].map(|n| folder.join(n));
        fs::write(&file, "").unwrap();
        nix::unistd::mkfifo(&pipe, nix::sys::stat::Mode::S_IRWXU).unwrap();
        std::os::unix::fs::symlink(folder.join("real.app"), &link).unwrap();
        for other in [file, pipe, link] {
            let ino = fs::symlink_metadata(&other).unwrap().ino();
            let note = format!("{}/Lidward.app\n{ino}", folder.display());
            assert!(left_applications(&note), "{}", other.display());
        }
    }

    #[test]
    fn a_recent_report_must_belong_to_a_live_process() {
        let mut child = std::process::Command::new("/usr/bin/true").spawn().unwrap();
        let mut status = Status {
            pid: child.id(),
            updated_at: 1000,
            ..Status::default()
        };
        child.wait().unwrap();
        assert!(!status_is_fresh(&status, 1001));
        status.pid = u32::MAX;
        assert!(!status_is_fresh(&status, 1001));
    }

    #[test]
    fn status_staleness_tolerates_small_clock_steps() {
        let s = Status {
            pid: std::process::id(),
            updated_at: 1000,
            ..Status::default()
        };
        assert!(status_is_fresh(&s, 1020));
        assert!(!status_is_fresh(
            &Status {
                pid: 0,
                ..s.clone()
            },
            1020
        ));
        assert!(!status_is_fresh(&s, 1031));
        assert!(!status_is_fresh(&s, 900));
        assert!(!status_is_fresh(&s, i64::MIN));
        assert!(!status_is_fresh(
            &Status {
                updated_at: i64::MIN,
                ..s
            },
            1000
        ));
    }

    // ---------- snapshots ----------

    /// The status file is the contract with the menu bar app, which reads
    /// these names in app/Lidward/Models/DaemonStatus.swift.
    #[test]
    fn status_file_fields() {
        let s = Status {
            version: "1.2.3".into(),
            pid: 4242,
            updated_at: 1_800_000_010,
            started_at: 1_800_000_000,
            dry_run: false,
            power: "AC".into(),
            battery_percent: Some(80),
            discharging: false,
            lid_closed: Some(true),
            clamshell_sleeps: Some(false),
            sleep_disabled: Some(true),
            pending_sleep_disabled: None,
            owned: true,
            phase: "holding".into(),
            reason: Some("ac".into()),
            grace_remaining_s: None,
            power_muted: false,
            closed_min: 12,
            conditions: Conditions::plugged_in(),
            display_held: true,
            display_requested: Some(true),
            thermal_pressure: Some(0),
            readings: Readings {
                charging: Some(false),
                minutes: None,
                celsius: Some(31),
                celsius_max: Some(46),
            },
            settings_error: None,
            conflicts: 1,
            last_conflict_at: Some(1_799_999_000),
            errors: 0,
            last_error: None,
            last_error_at: None,
            recent: vec!["hold: ac".into()],
        };
        insta::assert_snapshot!(serde_json::to_string_pretty(&s).unwrap());
    }

    // ---------- properties ----------

    use proptest::prelude::*;

    proptest! {
        #[test]
        fn durations_are_positive_or_rejected(text in "[0-9smhd +-]{0,24}|\\PC{0,24}") {
            if let Some(s) = parse_duration(&text) {
                prop_assert!(s > 0);
            }
        }

        #[test]
        fn duration_units_add_up(d in 0i64..400, h in 0i64..400, m in 0i64..400, s in 0i64..400) {
            let total = d * 86_400 + h * 3_600 + m * 60 + s;
            prop_assert_eq!(
                parse_duration(&format!("{d}d{h}h{m}m{s}s")),
                (total > 0).then_some(total)
            );
        }

        #[test]
        fn bare_numbers_are_minutes_without_overflow(n in any::<i64>()) {
            prop_assert_eq!(
                parse_duration(&n.to_string()),
                n.checked_mul(60).filter(|s| *s > 0)
            );
        }

        #[test]
        fn huge_durations_are_rejected_not_wrapped(n in "[1-9][0-9]{19,30}", unit in "[smhd]") {
            prop_assert_eq!(parse_duration(&format!("{n}{unit}")), None);
        }
    }
}
