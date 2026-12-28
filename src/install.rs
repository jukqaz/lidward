//! Installs, updates and removes the service.

use crate::cli::{phase_text, EXIT_ERROR};
use crate::conditions::{Conditions, OVERHEATED};
use crate::daemon;
use crate::files::{self, Status};
use crate::macos;
use crate::sense;
use crate::state::{Power, BATTERY_FLOOR};
use nix::errno::Errno;
use nix::fcntl::{open, OFlag};
use nix::sys::stat::Mode;
use nix::unistd::{unlinkat, UnlinkatFlags};
use std::fs;
use std::io;
use std::os::unix::fs::{symlink, MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

/// The `admin` group: people who could already run `sudo lidward`.
const ADMIN_GID: u32 = 80;

fn is_root() -> bool {
    nix::unistd::geteuid().is_root()
}

fn need_root(what: &str) -> Result<(), i32> {
    if !is_root() {
        eprintln!("lidward {what} needs administrator rights: sudo lidward {what}");
    } else if files::root_overridden() {
        eprintln!("lidward: refusing to {what} while LIDWARD_ROOT is set");
    } else {
        return Ok(());
    }
    Err(EXIT_ERROR)
}

fn wait_for_status(pred: impl Fn(&Status) -> bool, timeout: Duration) -> Option<Status> {
    let start = Instant::now();
    while start.elapsed() < timeout {
        if let Some(s) = files::fresh_status() {
            if pred(&s) {
                return Some(s);
            }
        }
        std::thread::sleep(Duration::from_millis(25));
    }
    None
}

fn launchctl(args: &[&str]) -> (bool, String) {
    match macos::run("/bin/launchctl", args, Duration::from_secs(15)) {
        Ok(out) => (true, out.trim().to_string()),
        Err(e) => (false, e.to_string()),
    }
}

fn prepare_dir(path: &Path, gid: u32, mode: u32) -> io::Result<()> {
    fs::create_dir_all(path)?;
    nix::unistd::chown(
        path,
        Some(nix::unistd::Uid::from_raw(0)),
        Some(nix::unistd::Gid::from_raw(gid)),
    )
    .map_err(io::Error::other)?;
    fs::set_permissions(path, fs::Permissions::from_mode(mode))
}

fn confirmed_hold(s: &Status, actual: Option<bool>) -> bool {
    !s.dry_run
        && s.phase == "holding"
        && s.owned
        && s.pending_sleep_disabled.is_none()
        && s.sleep_disabled == Some(true)
        && actual == Some(true)
}

fn plist_text(label: &str, arg: &str, keep_alive: bool) -> String {
    let schedule = if keep_alive {
        "  <key>RunAtLoad</key>\n  <true/>\n  <key>KeepAlive</key>\n  <true/>\n  <key>ProcessType</key>\n  <string>Interactive</string>\n  <key>ThrottleInterval</key>\n  <integer>5</integer>\n".to_string()
    } else {
        "  <key>StartInterval</key>\n  <integer>60</integer>\n  <key>ProcessType</key>\n  <string>Background</string>\n".to_string()
    };
    format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>{label}</string>
  <key>ProgramArguments</key>
  <array>
    <string>{bin}</string>
    <string>{arg}</string>
  </array>
{schedule}  <key>StandardErrorPath</key>
  <string>{stderr}</string>
</dict>
</plist>
"#,
        bin = files::bin_path().display(),
        stderr = files::stderr_log_path().display(),
    )
}

fn stable_for_handoff(thermal: Option<u64>, percent: Option<u8>) -> bool {
    thermal.is_some_and(|t| t < OVERHEATED)
        && percent.is_some_and(|p| (BATTERY_FLOOR..=100).contains(&p))
}

/// The display assertion is held, unless the user lets the display sleep.
fn display_as_wanted(s: &Status) -> bool {
    s.display_held || s.display_requested == Some(false)
}

fn can_replace_service(
    power: Power,
    lid: Option<bool>,
    actual: Option<bool>,
    status: Option<&Status>,
) -> bool {
    power == Power::Ac
        && match lid {
            Some(false) => true, // Allow repair even if the old service stopped.
            Some(true) => status.is_some_and(|s| {
                s.power == "AC"
                    && s.lid_closed == lid
                    && !s.discharging
                    && stable_for_handoff(s.thermal_pressure, s.battery_percent)
                    && s.settings_error.is_none()
                    && display_as_wanted(s)
                    && confirmed_hold(s, actual)
            }),
            None => false,
        }
}

/// launchd runs the executable as root, so nobody else may change it or the
/// two folders above it. Creates a missing folder. The app shows the command.
fn secure_folders(bin: &Path) -> io::Result<()> {
    let ours =
        |m: &fs::Metadata| m.uid() == nix::unistd::geteuid().as_raw() && m.mode() & 0o022 == 0;
    let mut missing = Vec::new();
    let mut open = Vec::new();
    let inner = bin.parent();
    for dir in inner.and_then(Path::parent).into_iter().chain(inner) {
        match fs::symlink_metadata(dir) {
            Ok(m) if !m.is_dir() => {
                return Err(io::Error::other(format!(
                    "{} is not a folder",
                    dir.display()
                )))
            }
            Ok(m) if ours(&m) => {}
            Ok(_) => open.push(dir.display().to_string()),
            Err(e) if e.kind() == io::ErrorKind::NotFound => missing.push(dir),
            Err(e) => return Err(e),
        }
    }
    // Whoever opened the folders with -R opened this one, too.
    if fs::symlink_metadata(bin).is_ok_and(|m| m.is_file() && !ours(&m)) {
        open.push(bin.display().to_string());
    }
    if !open.is_empty() {
        let open = open.join(" ");
        return Err(io::Error::other(format!(
            "{open} can be changed without sudo. Repair it first: \
             sudo chown root:wheel {open} && sudo chmod 755 {open}"
        )));
    }
    for dir in missing {
        fs::create_dir(dir)?;
        fs::set_permissions(dir, fs::Permissions::from_mode(0o755))?;
    }
    Ok(())
}

pub fn install() -> i32 {
    if let Err(code) = need_root("install") {
        return code;
    }
    match install_files() {
        Ok(s) => {
            println!(
                "Installed lidward {} (pid {}). {}",
                s.version,
                s.pid,
                phase_text(&s)
            );
            println!("Check the service with `lidward status`.");
            0
        }
        Err(e) => {
            eprintln!("lidward: install failed: {e}");
            EXIT_ERROR
        }
    }
}

fn install_files() -> io::Result<Status> {
    // Everyone reads the status, whatever umask the administrator has.
    nix::sys::stat::umask(Mode::S_IWGRP | Mode::S_IWOTH);
    let exe = fs::read(std::env::current_exe()?)?;
    let bin = files::bin_path();
    let link = files::link_path();
    // The admin dialog may have been open for minutes. Check again before
    // writing anything. Keep the display through both startup and rollback.
    let mut bridge = macos::DisplayAssertion::new();
    if bin.exists() || files::plist_path().exists() {
        let status = files::fresh_status();
        let lid = macos::lid_closed();
        if lid == Some(true)
            && !stable_for_handoff(macos::thermal_pressure(), macos::battery().percent)
        {
            return Err(io::Error::other(
                "wait for normal thermal pressure and at least 20% battery",
            ));
        }
        if !can_replace_service(
            macos::power_source(true),
            lid,
            macos::sleep_disabled(),
            status.as_ref(),
        ) {
            return Err(io::Error::other(
                "check external power and the active sleep and display holds",
            ));
        }
        if let Some(s) = status {
            if s.display_held {
                bridge.set(true).map_err(io::Error::other)?;
            }
            // A service from 0.10 on may run on an older file, which this one
            // can't read. Before that, its choice has other names and values.
            let known = s.version.starts_with("0.1") && s.settings_error.is_none();
            if known && Conditions::load().is_err() {
                s.conditions.save()?;
            }
        }
    }
    secure_folders(&bin)?;
    if let Some(dir) = link.parent() {
        fs::create_dir_all(dir)?;
    }
    prepare_dir(&files::support_dir(), 0, 0o755)?;
    prepare_dir(&files::log_dir(), 0, 0o755)?;
    prepare_dir(&files::control_dir(), ADMIN_GID, 0o770)?;
    let files = [
        (bin, exe, 0o755),
        (
            files::plist_path(),
            plist_text(files::LABEL, "daemon", true).into_bytes(),
            0o644,
        ),
        (
            files::guard_plist_path(),
            plist_text(files::GUARD_LABEL, "guard", false).into_bytes(),
            0o644,
        ),
    ];
    replace_and_start(&files, &link, restart_jobs, || {
        // An install can time out even though the new daemon is holding
        // the Mac awake. Keep its guard and recovery files in that case.
        if files::load_owner()?.owned && !files::reported_clear() {
            return Err(io::Error::other("active hold; service kept for recovery"));
        }
        stop_jobs()
    })
}

/// The existing executable and two plists fit in memory. Keep them only
/// until the replacement daemon has identified itself.
fn replace_and_start(
    files: &[(PathBuf, Vec<u8>, u32); 3],
    link: &Path,
    mut start: impl FnMut(Option<&str>) -> io::Result<Status>,
    stop: impl FnOnce() -> io::Result<fs::File>,
) -> io::Result<Status> {
    let bin = &files[0].0;
    let create_link = match fs::read_link(link) {
        Ok(target) if &target == bin => false,
        Err(e) if e.kind() == io::ErrorKind::NotFound => true,
        _ => {
            return Err(io::Error::other(format!(
                "refusing to replace {}",
                link.display()
            )))
        }
    };
    let mut previous = Vec::new();
    for (path, _, _) in files {
        previous.push(match fs::symlink_metadata(path) {
            Ok(m)
                if m.is_file()
                    && m.uid() == nix::unistd::geteuid().as_raw()
                    && m.mode() & 0o022 == 0 =>
            {
                Some(fs::read(path)?)
            }
            Ok(_) => {
                return Err(io::Error::other(format!(
                    "refusing to replace {}",
                    path.display()
                )))
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => None,
            Err(e) => return Err(e),
        });
    }
    let mut written = 0;
    let mut attempted = false;
    let result = (|| {
        for (path, data, mode) in files {
            files::write_atomic(path, data, *mode, true)?;
            written += 1;
        }
        if create_link {
            symlink(bin, link)?;
        }
        attempted = true;
        start(Some(env!("CARGO_PKG_VERSION")))
    })();
    let Err(error) = result else { return result };
    let can_restart = previous[0].is_some() && previous[1].is_some();
    let recover = || -> io::Result<()> {
        // Never remove an executable underneath jobs we couldn't unload.
        let _lock = (attempted && !can_restart).then(stop).transpose()?;
        if attempted && create_link && fs::read_link(link).as_ref().ok() == Some(bin) {
            fs::remove_file(link)?;
        }
        for ((path, _, mode), data) in files.iter().zip(previous).take(written) {
            if let Some(old) = data {
                files::write_atomic(path, &old, *mode, true)?;
            } else {
                fs::remove_file(path)?;
            }
        }
        if attempted && can_restart {
            start(None)?;
        }
        Ok(())
    };
    Err(io::Error::other(match recover() {
        Ok(()) if can_restart => format!("{error}. Previous installation restored."),
        Ok(()) => format!("{error}. Rolled back incomplete installation."),
        Err(e) => format!("{error}. Recovery also failed: {e}"),
    }))
}

fn restart_jobs(version: Option<&str>) -> io::Result<Status> {
    let previous_pid = files::read_status().map(|s| s.pid);
    let before = files::now_s();
    match stop_jobs() {
        // Nobody else writes here now. What stays is the user's choice, where
        // the app is, and what the next daemon goes on with.
        Ok(_lock) if version.is_some() => {
            for (dir, keep) in [
                (files::support_dir(), ["owner.json", "runstate.json"]),
                (files::control_dir(), ["conditions.json", "app"]),
            ] {
                if let Err(e) = clear(&dir, &keep) {
                    eprintln!("lidward: kept old files: {e}");
                }
            }
        }
        Err(e) if version.is_some() => return Err(e),
        // Going back, the previous service gets its chance even if this failed.
        _ => {}
    }
    start_jobs()?;
    wait_for_status(
        |s| new_daemon(s, previous_pid, before, version),
        Duration::from_secs(10),
    )
    .ok_or_else(|| io::Error::other("expected daemon did not report within 10 s"))
}

fn start_jobs() -> io::Result<()> {
    // Register the safety job before a new daemon can take a hold.
    for (label, plist) in [
        (files::GUARD_LABEL, files::guard_plist_path()),
        (files::LABEL, files::plist_path()),
    ] {
        if !plist.exists() {
            continue;
        }
        let (ok, out) = launchctl(&["bootstrap", "system", &plist.to_string_lossy()]);
        if !ok {
            return Err(io::Error::other(format!(
                "launchctl bootstrap {label} failed: {out}"
            )));
        }
    }
    Ok(())
}

fn new_daemon(s: &Status, previous_pid: Option<u32>, since: i64, version: Option<&str>) -> bool {
    s.pid > 1
        && Some(s.pid) != previous_pid
        && s.started_at >= since
        && !s.dry_run
        && version.is_none_or(|v| s.version == v)
        && (s.lid_closed != Some(true)
            || match s.phase.as_str() {
                "unknown-power" => false,
                "holding" => s.sleep_disabled == Some(true) && display_as_wanted(s),
                _ => true,
            })
}

fn uninstall_release(
    force: bool,
    flag: Option<bool>,
    power: Power,
    lid: Option<bool>,
) -> io::Result<bool> {
    if force || power == Power::Battery || lid == Some(false) || flag == Some(false) {
        return Ok(true);
    }
    if power == Power::Ac && lid == Some(true) && flag == Some(true) {
        return Ok(false); // preserve remote access on confirmed closed AC
    }
    Err(io::Error::other(
        "cannot verify power, lid or SleepDisabled. Turn Lidward off first or add --release",
    ))
}

fn stop_jobs() -> io::Result<fs::File> {
    for label in [files::GUARD_LABEL, files::LABEL] {
        let service = format!("system/{label}");
        let (ok, err) = launchctl(&["bootout", &service]);
        std::thread::sleep(Duration::from_millis(500));
        if !ok && launchctl(&["print", &service]).0 {
            return Err(io::Error::other(format!("could not stop {label}: {err}")));
        }
    }
    files::daemon_lock().map_err(|e| io::Error::other(format!("cannot verify daemon stopped: {e}")))
}

pub fn uninstall(release: bool) -> i32 {
    if let Err(code) = need_root("uninstall") {
        return code;
    }
    // Check before stopping either service and re-read under the lock.
    let plan = || -> io::Result<_> {
        let owner = files::load_owner()?;
        let flag = macos::sleep_disabled();
        if !owner.owned || files::reported_clear() {
            return Ok(None);
        }
        let power = sense::confirm_power(macos::power_source(true), macos::battery());
        let clear = uninstall_release(release, flag, power, macos::lid_closed())?;
        Ok(Some((owner, clear)))
    };
    if let Err(e) = plan() {
        eprintln!("lidward: {e}. Installation unchanged.");
        return EXIT_ERROR;
    }
    // Without a service nothing would let the Mac sleep again.
    let undo = |e: String, lock: fs::File| {
        drop(lock);
        let state = start_jobs().map_or_else(
            |again| format!("The service didn't start again: {again}"),
            |()| "The service runs again".into(),
        );
        eprintln!("lidward: {e}. {state}. Nothing was removed.");
        EXIT_ERROR
    };
    let lock = match stop_jobs() {
        Ok(lock) => lock,
        Err(e) => {
            let _ = start_jobs();
            eprintln!("lidward: {e}. Nothing was removed.");
            return EXIT_ERROR;
        }
    };
    match plan() {
        Err(e) => return undo(e.to_string(), lock),
        Ok(Some((mut owner, true))) => {
            // A 1 requested just before the stop may still arrive.
            if let Err(e) = daemon::finish_release(&mut owner, true) {
                return undo(e, lock);
            }
            println!("Confirmed SleepDisabled=0.");
        }
        Ok(Some((_, false))) => println!("Sleep stays turned off to preserve remote access. Once the lid is open, turn it on again: sudo pmset -a disablesleep 0"),
        Ok(None) => {}
    }

    if let Err(e) = remove_installation() {
        eprintln!("lidward: incomplete removal: {e}");
        return EXIT_ERROR;
    }
    println!(
        "lidward removed. Logs stay in {}.",
        files::log_dir().display()
    );
    0
}

/// For the daemon, once the app is gone: it runs, holds the lock and has let go.
pub(crate) fn remove_service() -> io::Result<()> {
    let _ = launchctl(&["bootout", &format!("system/{}", files::GUARD_LABEL)]);
    remove_installation()
}

/// Removes every file but `keep` from one of our own folders. Admins may write
/// to `control`, so root deletes only in the folder it opened: never through a
/// link, and never a folder, because none is ours. What can't go stays,
/// without holding up the rest.
fn clear(dir: &Path, keep: &[&str]) -> io::Result<()> {
    let flags = OFlag::O_DIRECTORY | OFlag::from_bits_retain(libc::O_NOFOLLOW_ANY);
    let folder = match open(dir, flags, Mode::empty()) {
        Err(Errno::ENOENT) => return Ok(()),
        folder => folder?,
    };
    for entry in fs::read_dir(dir)? {
        let entry = entry?;
        let name = entry.file_name();
        if entry.file_type()?.is_dir() || keep.iter().any(|k| name == *k) {
            continue;
        }
        if let Err(e) = unlinkat(&folder, name.as_os_str(), UnlinkatFlags::NoRemoveDir) {
            eprintln!("lidward: kept {}: {e}", entry.path().display());
        }
    }
    Ok(())
}

fn remove_installation() -> io::Result<()> {
    for path in [
        files::plist_path(),
        files::guard_plist_path(),
        files::status_path(),
        files::lock_path(),
    ] {
        files::remove_if_present(&path)?;
    }
    // Last, because a daemon whose app is gone reads here whether to try again.
    let control = files::control_dir();
    clear(&files::support_dir(), &[])?;
    clear(&control, &[])?;
    for path in [control, files::support_dir(), files::run_dir()] {
        if let Err(e) = fs::remove_dir(&path) {
            if e.kind() != io::ErrorKind::NotFound {
                eprintln!("lidward: kept {}: {e}", path.display());
            }
        }
    }
    if fs::read_link(files::link_path()).ok().as_ref() == Some(&files::bin_path()) {
        files::remove_if_present(&files::link_path())?;
    }
    files::remove_if_present(&files::bin_path())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn uninstall_preserves_recovery_on_ambiguous_power_or_lid() {
        let yes = Some(true);
        assert!(uninstall_release(false, yes, Power::Unknown, yes).is_err());
        assert!(uninstall_release(false, yes, Power::Ac, None).is_err());
        assert!(uninstall_release(false, None, Power::Ac, yes).is_err());
        assert!(!uninstall_release(false, yes, Power::Ac, yes).unwrap());
        assert!(uninstall_release(false, Some(false), Power::Ac, yes).unwrap());
        assert!(uninstall_release(false, yes, Power::Battery, None).unwrap());
        assert!(uninstall_release(false, yes, Power::Unknown, Some(false)).unwrap());
        assert!(uninstall_release(true, None, Power::Unknown, None).unwrap());
    }

    #[test]
    fn service_handoff_never_trusts_an_external_or_unconfirmed_flag() {
        let mut s = Status {
            phase: "holding".into(),
            sleep_disabled: Some(true),
            ..Status::default()
        };
        assert!(!confirmed_hold(&s, Some(true)));
        s.owned = true;
        assert!(confirmed_hold(&s, Some(true)));
        assert!(!confirmed_hold(&s, None));
        assert!(!confirmed_hold(&s, Some(false)));
        s.dry_run = true;
        assert!(!confirmed_hold(&s, Some(true)));
        s.dry_run = false;
        for pending in [Some(false), Some(true)] {
            s.pending_sleep_disabled = pending;
            assert!(!confirmed_hold(&s, Some(true)));
        }
        s.pending_sleep_disabled = None;
        for phase in ["released", "battery-low", "thermal", "unknown-power"] {
            s.phase = phase.into();
            assert!(!confirmed_hold(&s, Some(true)));
        }
    }

    #[test]
    fn service_replacement_rechecks_remote_holds_after_authorization() {
        let mut s = Status {
            phase: "holding".into(),
            power: "AC".into(),
            lid_closed: Some(true),
            thermal_pressure: Some(0),
            battery_percent: Some(80),
            sleep_disabled: Some(true),
            display_held: true,
            owned: true,
            ..Status::default()
        };
        let yes = Some(true);
        let ready = |s: &Status| can_replace_service(Power::Ac, yes, yes, Some(s));
        assert!(ready(&s));
        assert!(can_replace_service(Power::Ac, Some(false), None, None));
        assert!(!can_replace_service(Power::Ac, yes, yes, None));
        assert!(!can_replace_service(Power::Ac, None, yes, Some(&s)));
        for p in [Power::Battery, Power::Unknown] {
            assert!(!can_replace_service(p, yes, yes, Some(&s)));
        }
        for actual in [None, Some(false)] {
            assert!(!can_replace_service(Power::Ac, yes, actual, Some(&s)));
        }
        for (pressure, percent, ok) in [
            (None, Some(80), false),
            (Some(3), Some(80), false),
            (Some(4), Some(10), false),
            (Some(0), None, false),
            (Some(0), Some(19), false),
            (Some(2), Some(20), true),
        ] {
            s.thermal_pressure = pressure;
            s.battery_percent = percent;
            assert_eq!(ready(&s), ok);
            assert_eq!(stable_for_handoff(pressure, percent), ok);
        }
        s.lid_closed = Some(false);
        assert!(!ready(&s));
        s.lid_closed = yes;
        s.discharging = true;
        assert!(!ready(&s));
        s.discharging = false;
        s.display_held = false;
        assert!(!ready(&s));
        s.display_requested = Some(false);
        assert!(ready(&s), "the user lets the display sleep");
        s.display_held = true;
        s.owned = false;
        assert!(!ready(&s));
    }

    #[test]
    fn only_the_new_daemon_ends_the_wait() {
        let mut s = Status {
            pid: 55,
            version: "new".into(),
            started_at: 101,
            phase: "holding".into(),
            sleep_disabled: Some(false),
            ..Status::default()
        };
        assert!(new_daemon(&s, Some(54), 101, Some("new")));
        assert!(!new_daemon(&s, Some(55), 101, Some("new")));
        assert!(!new_daemon(&s, Some(54), 101, Some("old")));
        assert!(!new_daemon(&s, Some(54), 102, None));
        s.lid_closed = Some(true);
        assert!(!new_daemon(&s, Some(54), 101, Some("new")));
        s.display_held = true;
        assert!(!new_daemon(&s, Some(54), 101, Some("new")));
        s.sleep_disabled = Some(true);
        assert!(new_daemon(&s, Some(54), 101, Some("new")));
        s.phase = "unknown-power".into();
        assert!(!new_daemon(&s, Some(54), 101, Some("new")));
        s.phase = "thermal".into();
        assert!(new_daemon(&s, Some(54), 101, Some("new")));
        s.sleep_disabled = Some(false);
        s.dry_run = true;
        assert!(!new_daemon(&s, None, 101, None));
    }

    #[test]
    fn an_update_clears_our_folders_but_keeps_the_choice_and_follows_no_link() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let (control, outside) = (root.join("control"), root.join("outside"));
        fs::create_dir_all(control.join("folder")).unwrap();
        fs::create_dir(&outside).unwrap();
        for name in ["conditions.json", "settings", ".lidward.a1b2c3", "folder/x"] {
            fs::write(control.join(name), b"x").unwrap();
        }
        fs::write(outside.join("theirs"), b"x").unwrap();
        symlink(&outside, control.join("link")).unwrap();
        symlink(outside.join("theirs"), control.join("app")).unwrap();
        clear(&control, &["conditions.json"]).unwrap();
        let mut left: Vec<_> = fs::read_dir(&control)
            .unwrap()
            .map(|e| e.unwrap().file_name())
            .collect();
        left.sort();
        assert_eq!(left, ["conditions.json", "folder"]);
        assert!(control.join("folder/x").exists());
        // Neither the folder itself nor one above it may be a link.
        symlink(&root, root.join("alias")).unwrap();
        symlink(&outside, root.join("swapped")).unwrap();
        for path in ["alias/outside", "swapped"] {
            assert!(clear(&root.join(path), &[]).is_err(), "{path}");
        }
        assert!(outside.join("theirs").exists());
        clear(&root.join("missing"), &[]).unwrap();
        // One that can't go stays, and the others still go.
        let chflags = |flag: &str, name: &str| {
            let done = std::process::Command::new("/usr/bin/chflags")
                .arg(flag)
                .arg(outside.join(name))
                .status();
            assert!(done.unwrap().success());
        };
        for name in ["a", "b", "c"] {
            fs::write(outside.join(name), b"x").unwrap();
        }
        chflags("uchg", "b");
        clear(&outside, &[]).unwrap();
        chflags("nouchg", "b");
        assert_eq!(fs::read_dir(&outside).unwrap().count(), 1);
    }

    fn service_fixture(dir: &Path) -> [(PathBuf, Vec<u8>, u32); 3] {
        [("bin", 0o755), ("main", 0o644), ("guard", 0o644)]
            .map(|(name, mode)| (dir.join(name), b"new".to_vec(), mode))
    }

    #[test]
    fn only_folders_that_nobody_else_can_change_hold_the_executable() {
        let dir = tempfile::tempdir().unwrap();
        let local = dir.path().join("usr/local");
        let libexec = local.join("libexec");
        let bin = libexec.join("lidward");
        let mode = |path: &Path| fs::metadata(path).unwrap().mode() & 0o777;
        let set = |path: &Path, mode| {
            fs::set_permissions(path, fs::Permissions::from_mode(mode)).unwrap();
        };
        let refused = |folders: &str| {
            let error = secure_folders(&bin).unwrap_err().to_string();
            let repair = format!("sudo chown root:wheel {folders} && sudo chmod 755 {folders}");
            assert!(
                error.starts_with(folders) && error.ends_with(&repair),
                "{error}"
            );
        };
        let [first, second, third] = [&local, &libexec, &bin].map(|p| p.display().to_string());
        fs::create_dir_all(&local).unwrap();
        for open in [0o775, 0o757, 0o777] {
            set(&local, open);
            refused(&first);
            assert!(!libexec.exists() && mode(&local) == open);
        }
        set(&local, 0o755);
        secure_folders(&bin).unwrap();
        assert_eq!(mode(&libexec), 0o755);
        set(&libexec, 0o775);
        refused(&second);
        set(&local, 0o775);
        refused(&format!("{first} {second}"));
        // One command has to repair everything that chmod -R opened.
        fs::write(&bin, b"old").unwrap();
        set(&bin, 0o775);
        refused(&format!("{first} {second} {third}"));
        for path in [&local, &libexec, &bin] {
            set(path, 0o755);
        }
        secure_folders(&bin).unwrap();
        fs::remove_file(&bin).unwrap();
        // Its target could be swapped.
        fs::remove_dir(&libexec).unwrap();
        symlink(dir.path(), &libexec).unwrap();
        assert!(secure_folders(&bin).is_err());
        fs::remove_file(&libexec).unwrap();
        fs::remove_dir(&local).unwrap();
        secure_folders(&bin).unwrap();
        assert_eq!((mode(&local), mode(&libexec)), (0o755, 0o755));
        // Someone else's folders, without any extra rights.
        if !is_root() {
            let error = secure_folders(Path::new("/usr/libexec/lidward")).unwrap_err();
            assert!(error.to_string().starts_with("/usr /usr/libexec can"));
        }
    }

    #[test]
    fn incomplete_install_keeps_recovery_files_if_jobs_cannot_be_stopped() {
        let dir = tempfile::tempdir().unwrap();
        let files = service_fixture(dir.path());
        let link = dir.path().join("link");
        let err = replace_and_start(
            &files,
            &link,
            |_| Err(io::Error::other("timeout")),
            || Err(io::Error::other("still running")),
        )
        .unwrap_err();
        assert!(err.to_string().contains("Recovery also failed"));
        assert!(files.iter().all(|(path, _, _)| path.is_file()));
        assert_eq!(fs::read(&link).unwrap(), b"new");
    }

    #[test]
    fn install_link_failure_never_starts_jobs_or_overwrites_another_tool() {
        let dir = tempfile::tempdir().unwrap();
        let files = service_fixture(dir.path());
        let other = dir.path().join("foreign");
        fs::write(&other, b"other").unwrap();
        for path in [&other, &dir.path().join("missing/link")] {
            assert!(replace_and_start(
                &files,
                path,
                |_| panic!("unexpected start"),
                || panic!("unexpected stop")
            )
            .is_err());
            assert!(files.iter().all(|(p, _, _)| !p.exists()));
        }
        assert_eq!(fs::read(other).unwrap(), b"other");
    }

    #[test]
    fn failed_first_install_and_partial_upgrade_restore_only_original_files() {
        for prior in [false, true] {
            let dir = tempfile::tempdir().unwrap();
            let files = service_fixture(dir.path());
            if prior {
                files::write_atomic(&files[0].0, b"old", 0o755, false).unwrap();
            }
            let link = dir.path().join("link");
            let mut stopped = false;
            let result = replace_and_start(
                &files,
                &link,
                |version| {
                    assert!(version.is_some());
                    assert_eq!(fs::read(&link).unwrap(), b"new");
                    Err(io::Error::other("daemon refused to start"))
                },
                || {
                    stopped = true;
                    fs::File::open(dir.path())
                },
            );
            assert!(result.is_err() && stopped);
            assert!(!link.is_symlink());
            assert!(!files[1].0.exists() && !files[2].0.exists());
            assert_eq!(fs::read(&files[0].0).ok(), prior.then(|| b"old".to_vec()));
        }
    }

    #[test]
    fn failed_upgrade_restores_executable_and_both_jobs() {
        let dir = tempfile::tempdir().unwrap();
        let files = service_fixture(dir.path());
        for (path, _, mode) in &files {
            files::write_atomic(path, b"old", *mode, false).unwrap();
        }
        let mut attempts = 0;
        let link = dir.path().join("link");
        symlink(&files[0].0, &link).unwrap();
        let stop = || panic!("upgrade must restart prior installation");
        let err = replace_and_start(
            &files,
            &link,
            |version| {
                attempts += 1;
                for (path, _, mode) in &files {
                    assert_eq!(
                        fs::read(path).unwrap(),
                        if version.is_some() { b"new" } else { b"old" }
                    );
                    assert_eq!(fs::metadata(path).unwrap().mode() & 0o777, *mode);
                }
                if version.is_some() {
                    return Err(io::Error::other("startup failure"));
                }
                Ok(Status::default())
            },
            stop,
        )
        .unwrap_err();
        assert_eq!(fs::read(&link).unwrap(), b"old");
        assert_eq!(attempts, 2);
        assert!(err.to_string().contains("Previous installation restored"));
        let err = replace_and_start(
            &files,
            &link,
            |_| Err(io::Error::other("both failed")),
            stop,
        )
        .unwrap_err();
        assert!(err.to_string().contains("Recovery also failed"));
        fs::remove_file(&files[2].0).unwrap();
        symlink(&files[0].0, &files[2].0).unwrap();
        assert!(replace_and_start(&files, &link, |_| panic!("invalid file"), stop).is_err());
        assert_eq!(fs::read(&files[0].0).unwrap(), b"old");
    }

    /// The launchd jobs the installer writes as root.
    #[test]
    fn launchd_job_files() {
        insta::assert_snapshot!("daemon_plist", plist_text(files::LABEL, "daemon", true));
        insta::assert_snapshot!(
            "guard_plist",
            plist_text(files::GUARD_LABEL, "guard", false)
        );
    }
}
