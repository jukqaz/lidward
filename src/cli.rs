//! Command-line interface.

use crate::conditions::{
    Conditions, Heat, LINGER_MAX_S, LOCK_AFTER_MAX_S, MET_MAX_S, PLUGGED_IN, TIMER_MAX_S,
};
use crate::daemon;
use crate::files::{self, Status};
use crate::logging::{self, Filter, Level};
use crate::macos;
use crate::state::Power;
use clap::builder::BoolishValueParser;
use clap::{Args, Parser, Subcommand};
use std::fmt::Write as _;
use std::fs;
use std::io::{self, Read, Seek, SeekFrom};
use std::os::unix::fs::{symlink, MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

/// Exit codes: 0 ok, 1 error, 2 usage, 3 not installed or not running.
const EXIT_ERROR: i32 = 1;
const EXIT_USAGE: i32 = 2;
const EXIT_NOT_RUNNING: i32 = 3;

/// The `admin` group: people who could already run `sudo lidward`.
const ADMIN_GID: u32 = 80;

#[derive(Parser)]
#[command(
    name = "lidward",
    version,
    about = "Keep a MacBook awake, even with the lid closed.",
    long_about = None
)]
struct Cli {
    #[command(subcommand)]
    command: Cmd,
}

#[derive(Subcommand)]
enum Cmd {
    /// Show what lidward is doing right now
    Status {
        /// Print machine-readable JSON
        #[arg(long)]
        json: bool,
    },
    /// Choose when to stay awake (administrators, without sudo)
    #[command(arg_required_else_help = true)]
    Set(Choices),
    /// Show the event log
    Logs {
        /// Number of lines
        #[arg(short = 'n', long, default_value_t = 40)]
        lines: usize,
        /// Keep printing new lines
        #[arg(short, long)]
        follow: bool,
        /// Only lines newer than this, e.g. 2h, 1d
        #[arg(long, value_name = "DURATION")]
        since: Option<String>,
        /// Minimum level: debug, info, warn, error
        #[arg(long)]
        level: Option<String>,
        /// Only lines containing this text (case-insensitive)
        #[arg(long)]
        grep: Option<String>,
        /// Print raw JSON lines
        #[arg(long)]
        json: bool,
    },
    /// List other apps that keep the Mac awake while the lid is open
    Others {
        /// Print machine-readable JSON
        #[arg(long)]
        json: bool,
    },
    /// Check the service and active power assertions
    Doctor,
    /// Install or update the `LaunchDaemons` from this binary (sudo)
    Install,
    /// Remove lidward (sudo)
    Uninstall {
        /// Also clear `SleepDisabled` when the lid is closed on AC (the Mac may then sleep and drop remote access)
        #[arg(long)]
        release: bool,
    },
    /// Run the daemon loop (launchd starts this)
    #[command(hide = true)]
    Daemon {
        /// Decide and log, but change nothing (paths go to /tmp/lidward-dry-run)
        #[arg(long)]
        dry_run: bool,
    },
    /// Dead-man switch run by launchd every minute
    #[command(hide = true)]
    Guard,
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum Awake {
    For(i64),
    Forever,
    Off,
}

fn awake(text: &str) -> Result<Awake, String> {
    match text {
        "off" => Ok(Awake::Off),
        "forever" => Ok(Awake::Forever),
        _ => files::parse_duration(text)
            .filter(|s| (60..=TIMER_MAX_S).contains(s))
            .map(Awake::For)
            .ok_or_else(|| "takes 1m to 24h, forever or off".into()),
    }
}

/// "off" or a duration of at most `MAX` seconds.
fn wait<const MAX: u16>(text: &str) -> Result<u16, String> {
    if text == "off" {
        return Ok(0);
    }
    files::parse_duration(text)
        .and_then(|s| u16::try_from(s).ok())
        .filter(|s| *s <= MAX)
        .ok_or_else(|| format!("takes up to {}, or off", files::human_secs(MAX.into())))
}

/// Anything left out stays as it is.
#[derive(Args, Clone, Copy, Default, PartialEq)]
struct Choices {
    /// Stay awake for 1m to 24h, e.g. 90m or 3h, or "forever", whatever the triggers say.
    /// "off" lets the Mac sleep now, until a trigger is met anew
    #[arg(long = "for", value_name = "DURATION", value_parser = awake)]
    awake: Option<Awake>,
    /// Trigger: stay awake while external power is connected
    #[arg(long, value_name = "on|off", value_parser = BoolishValueParser::new())]
    on_power: Option<bool>,
    /// Trigger: whatever the app watches, such as a running app
    #[arg(long, hide = true, value_name = "on|off", value_parser = BoolishValueParser::new())]
    others: Option<bool>,
    /// One of the app's triggers is met for the next seconds
    #[arg(long, hide = true, value_name = "SECONDS", value_parser = clap::value_parser!(i64).range(0..=MET_MAX_S))]
    met: Option<i64>,
    /// Stay awake this much longer once the triggers end, up to 30m, or off
    #[arg(long, value_name = "DURATION", value_parser = wait::<LINGER_MAX_S>)]
    linger: Option<u16>,
    /// Keep the display on, too
    #[arg(long, value_name = "on|off", value_parser = BoolishValueParser::new())]
    display: Option<bool>,
    /// Lock the screen when the lid opens on a Mac that stayed awake
    #[arg(long, value_name = "on|off", value_parser = BoolishValueParser::new())]
    lock_on_open: Option<bool>,
    /// Only if the lid was closed for this long, up to 1h, or off
    #[arg(long, value_name = "DURATION", value_parser = wait::<LOCK_AFTER_MAX_S>)]
    lock_after: Option<u16>,
    /// When the closed Mac gets warm (thermal pressure 1)
    #[arg(long, value_name = "ACTION")]
    heat_warm: Option<Heat>,
    /// When the closed Mac gets hot (2). At 3 it always stops
    #[arg(long, value_name = "ACTION")]
    heat_hot: Option<Heat>,
    /// Act one level sooner on battery
    #[arg(long, value_name = "on|off", value_parser = BoolishValueParser::new())]
    heat_early: Option<bool>,
    /// How long the heat has to last, 15 to 60 seconds
    #[arg(long, value_name = "SECONDS", value_parser = clap::value_parser!(u8).range(15..=60))]
    heat_after: Option<u8>,
    /// Let the Mac sleep below this battery level, 10 to 50
    #[arg(long, value_name = "PERCENT", value_parser = clap::value_parser!(u8).range(10..=50))]
    floor: Option<u8>,
    /// Let the Mac sleep after this many hours awake on battery with the lid closed, 1 to 12. 0 is no limit
    #[arg(long, value_name = "HOURS", value_parser = clap::value_parser!(u8).range(0..=12))]
    closed_hours: Option<u8>,
}

impl Choices {
    fn only_reports(&self) -> bool {
        Choices {
            others: None,
            met: None,
            ..*self
        } == Choices::default()
    }

    fn apply(&self, c: Conditions, now: i64) -> Conditions {
        let (until, unlimited) = match self.awake {
            Some(Awake::For(s)) => (Some(now + s), false),
            Some(Awake::Forever) => (None, true),
            Some(Awake::Off) => (None, false),
            None => (c.timer(now), c.unlimited),
        };
        Conditions {
            until,
            unlimited,
            off_at: match (self.awake, self.on_power) {
                (Some(Awake::For(_) | Awake::Forever), _) | (_, Some(true)) => None,
                (Some(Awake::Off), _) => Some(now),
                _ => c.off_at,
            },
            on_power: self.on_power.unwrap_or(c.on_power),
            others: self.others.unwrap_or(c.others),
            met_until: match (self.met, self.awake) {
                (Some(0), _) | (None, Some(Awake::Off)) => None,
                (Some(s), _) => Some(now + s),
                (None, _) => c.met_until,
            },
            linger_s: self.linger.unwrap_or(c.linger_s),
            display: self.display.unwrap_or(c.display),
            lock_on_open: self.lock_on_open.unwrap_or(c.lock_on_open),
            lock_after_s: self.lock_after.unwrap_or(c.lock_after_s),
            heat_warm: self.heat_warm.unwrap_or(c.heat_warm),
            heat_hot: self.heat_hot.unwrap_or(c.heat_hot),
            heat_early: self.heat_early.unwrap_or(c.heat_early),
            heat_after_s: self.heat_after.unwrap_or(c.heat_after_s),
            battery_floor: self.floor.unwrap_or(c.battery_floor),
            closed_hours: self.closed_hours.unwrap_or(c.closed_hours),
        }
    }
}

pub fn run() -> i32 {
    let cli = Cli::parse();
    if !matches!(cli.command, Cmd::Daemon { .. } | Cmd::Guard) {
        restore_sigpipe();
    }
    match cli.command {
        Cmd::Status { json } => status(json),
        Cmd::Set(choices) => set(&choices),
        Cmd::Logs {
            lines,
            follow,
            since,
            level,
            grep,
            json,
        } => logs(lines, follow, since, level, grep, json),
        Cmd::Others { json } => others(json),
        Cmd::Doctor => doctor(),
        Cmd::Install => install(),
        Cmd::Uninstall { release } => uninstall(release),
        Cmd::Daemon { dry_run } => daemon::run(dry_run),
        Cmd::Guard => daemon::guard(),
    }
}

// ---------- helpers ----------

fn is_root() -> bool {
    nix::unistd::geteuid().is_root()
}

fn need_root(what: &str) -> Result<(), i32> {
    if is_root() {
        Ok(())
    } else {
        eprintln!("lidward {what} needs administrator rights: sudo lidward {what}");
        Err(EXIT_ERROR)
    }
}

fn flag(v: Option<bool>) -> &'static str {
    match v {
        Some(true) => "1",
        Some(false) => "0",
        None => "?",
    }
}

fn fresh_status() -> Option<Status> {
    files::read_status().filter(|s| files::status_is_fresh(s, files::now_s()))
}

fn wait_for_status(pred: impl Fn(&Status) -> bool, timeout: Duration) -> Option<Status> {
    let start = Instant::now();
    while start.elapsed() < timeout {
        if let Some(s) = fresh_status() {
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

fn prepare_dir(path: &Path, gid: u32) -> io::Result<()> {
    fs::create_dir_all(path)?;
    nix::unistd::chown(
        path,
        Some(nix::unistd::Uid::from_raw(0)),
        Some(nix::unistd::Gid::from_raw(gid)),
    )
    .map_err(io::Error::other)
}

/// A policy decision is not evidence that powerd applied it.
fn flag_issue(s: &Status, actual: Option<bool>) -> Option<&'static str> {
    match (s.phase.as_str(), actual) {
        ("unknown-power", _) => None,
        (_, None) => Some("SleepDisabled is unreadable"),
        ("holding" | "grace", Some(false)) => Some("hold requested but SleepDisabled=0"),
        ("off" | "released" | "battery-low" | "thermal" | "closed-limit", Some(true)) => {
            Some(if s.pending_sleep_disabled == Some(false) {
                "SleepDisabled=1, release pending"
            } else {
                "SleepDisabled=1 without an active hold"
            })
        }
        _ => None,
    }
}

fn phase_text(s: &Status) -> String {
    if let Some(issue) = flag_issue(s, s.sleep_disabled) {
        return format!("{}: {issue}", s.phase);
    }
    let reason = s.reason.as_deref().unwrap_or("-");
    match s.phase.as_str() {
        "holding" if s.grace_remaining_s.is_some() => format!(
            "holding ({reason}): the triggers ended, staying awake {} more",
            files::human_secs(s.grace_remaining_s.unwrap_or(0))
        ),
        "holding" => format!("holding ({reason}): the Mac stays awake, even with the lid closed"),
        "grace" => format!(
            "grace: no reason to hold, staying awake {} more",
            files::human_secs(s.grace_remaining_s.unwrap_or(0))
        ),
        "released" => "released: sleep allowed".into(),
        "battery-low" if s.battery_percent.is_none() => {
            "battery unreadable while discharging: sleep allowed".into()
        }
        "battery-low" => format!(
            "battery below {}% while discharging: released so the Mac can sleep",
            s.conditions.battery_floor
        ),
        "thermal" => "too hot with the lid closed: released so the Mac can sleep".into(),
        "closed-limit" => format!(
            "awake on battery with the lid closed for {} h: released so the Mac can sleep",
            s.conditions.closed_hours
        ),
        "off" => "off: sleep allowed".into(),
        "unknown-power" => "power source unreadable: changing nothing".into(),
        other => other.into(),
    }
}

fn choice_text(c: &Conditions) -> String {
    let triggers = match (c.on_power, c.others) {
        (false, false) => "off",
        (true, false) => "while external power is connected",
        (false, true) => "while a trigger in the app is met",
        (true, true) => "while external power is connected or a trigger in the app is met",
    };
    match (c.until, c.unlimited) {
        (Some(t), _) => format!("until {}, then {triggers}", files::local_time(t)),
        (None, true) => "until turned off".into(),
        (None, false) => triggers.into(),
    }
}

fn limits_text(c: &Conditions) -> String {
    let closed = match c.closed_hours {
        0 => "no time limit".into(),
        h => format!("{h} h closed on battery"),
    };
    format!("below {}% battery, {closed}", c.battery_floor)
}

fn heat_text(c: &Conditions) -> String {
    let action = |pressure| match c.heat(pressure, Power::Ac) {
        Heat::None => "nothing",
        Heat::Notify => "notify",
        Heat::Stop => "stop",
    };
    format!(
        "warm: {}, hot: {}, overheating: {}, after {} s{}",
        action(1),
        action(2),
        action(3),
        c.heat_after_s,
        if c.heat_early {
            ", one level sooner on battery"
        } else {
            ""
        }
    )
}

fn lock_text(c: &Conditions) -> String {
    match (c.lock_on_open, c.lock_after_s) {
        (false, _) => "leaves the screen as it is".into(),
        (true, 0) => "locks the screen".into(),
        (true, s) => format!(
            "locks the screen after {} closed",
            files::human_secs(s.into())
        ),
    }
}

// ---------- set ----------

fn set(choices: &Choices) -> i32 {
    let now = files::now_s();
    let change = || -> io::Result<Conditions> {
        let _lock = files::control_lock()?;
        // Start over from the safe choices if the previous file is unreadable.
        let previous = match Conditions::load() {
            // The app's answer about its triggers is no choice of the user.
            Err(e) if choices.only_reports() => return Err(io::Error::other(e)),
            previous => previous.unwrap_or_else(|_| Conditions::unreadable()),
        };
        let c = choices.apply(previous, now);
        c.save()?;
        Ok(c)
    };
    match change() {
        Ok(c) => {
            println!("Stay awake: {}. Stop {}.", choice_text(&c), limits_text(&c));
            0
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => {
            eprintln!("lidward: the service isn't installed: sudo lidward install");
            EXIT_NOT_RUNNING
        }
        Err(e) if e.kind() == io::ErrorKind::PermissionDenied => {
            eprintln!("lidward: only administrators can change this");
            EXIT_ERROR
        }
        Err(e) => {
            eprintln!("lidward: couldn't save the choice: {e}");
            EXIT_ERROR
        }
    }
}

// ---------- status ----------

#[expect(
    clippy::too_many_lines,
    reason = "one linear report of every status field"
)]
fn status(json: bool) -> i32 {
    let now = files::now_s();
    let daemon = files::read_status();
    let running = daemon
        .as_ref()
        .is_some_and(|s| files::status_is_fresh(s, now));
    if json {
        let out = serde_json::json!({
            "running": running,
            "daemon": daemon,
            "live": {
                "power": macos::power().label(),
                "lid_closed": macos::lid_closed(),
                "sleep_disabled": macos::sleep_disabled(),
                "battery_percent": macos::battery().percent,
            }
        });
        println!("{}", serde_json::to_string_pretty(&out).unwrap_or_default());
        return if running { 0 } else { EXIT_NOT_RUNNING };
    }

    if let (Some(s), true) = (&daemon, running) {
        println!(
            "lidward {}: running (pid {}, up {}){}",
            s.version,
            s.pid,
            files::human_secs(now.saturating_sub(s.started_at).max(0).cast_unsigned()),
            if s.dry_run { " [dry-run]" } else { "" }
        );
        println!("  state          {}", phase_text(s));
        println!("  stay awake     {}", choice_text(&s.conditions));
        let battery = s.battery_percent.map_or_default(|b| {
            format!(
                " (battery {b}%{})",
                if s.discharging { ", discharging" } else { "" }
            )
        });
        println!("  power          {}{battery}", s.power);
        println!(
            "  lid            {}",
            daemon::yes_no(s.lid_closed, "closed", "open")
        );
        println!(
            "  SleepDisabled  {}{}",
            flag(s.sleep_disabled),
            if s.owned && s.sleep_disabled == Some(true) && s.pending_sleep_disabled.is_none() {
                " (held by lidward)"
            } else if !s.owned && s.sleep_disabled == Some(true) {
                " (not owned by lidward)"
            } else {
                ""
            }
        );
        println!(
            "  display        {}",
            if s.display_held && s.display_requested == Some(false) {
                "release pending"
            } else if s.display_held {
                "held against idle display sleep"
            } else if s.display_requested == Some(true) {
                "requested but not held"
            } else {
                "not held"
            }
        );
        println!("  stops          {}", limits_text(&s.conditions));
        println!("  when opened    {}", lock_text(&s.conditions));
        println!("  when closed    {}", heat_text(&s.conditions));
        if let Some(t) = s.thermal_pressure {
            let name = ["normal", "warm", "hot", "overheating", "overheating"]
                .get(usize::try_from(t).unwrap_or(usize::MAX))
                .copied()
                .unwrap_or("unknown");
            println!("  thermal        {name} ({t})");
        }
        if let Some(e) = &s.settings_error {
            println!("  CONTROL        rejected: {e}");
        }
        if s.conflicts > 0 {
            let when = s.last_conflict_at.map_or_default(files::local_time);
            println!(
                "  conflicts      {} (SleepDisabled dropped during a hold, last {when})",
                s.conflicts
            );
        }
        if s.errors > 0 {
            println!(
                "  errors         {} (last {}: {})",
                s.errors,
                s.last_error_at.map_or_default(files::local_time),
                s.last_error.as_deref().unwrap_or("")
            );
        }
        if let Some(last) = s.recent.last() {
            println!("  last event     {last}");
        }
        0
    } else {
        let installed = files::plist_path().exists();
        println!(
            "lidward: {}",
            if installed {
                "installed but not running (check `lidward logs`)"
            } else {
                "not installed (sudo lidward install)"
            }
        );
        println!("  power          {}", macos::power().label());
        println!(
            "  lid            {}",
            daemon::yes_no(macos::lid_closed(), "closed", "open")
        );
        println!("  SleepDisabled  {}", flag(macos::sleep_disabled()));
        EXIT_NOT_RUNNING
    }
}

// ---------- logs ----------

fn logs(
    lines: usize,
    follow: bool,
    since: Option<String>,
    level: Option<String>,
    grep: Option<String>,
    json: bool,
) -> i32 {
    let mut filter = Filter {
        grep,
        ..Filter::default()
    };
    if let Some(s) = since {
        filter.since = files::parse_duration(&s)
            .and_then(|secs| files::now_s().checked_sub(secs))
            .and_then(|time| jiff::Timestamp::from_second(time).ok());
        if filter.since.is_none() {
            eprintln!("lidward: can't read duration {s:?} (try 30m, 2h, 1d)");
            return EXIT_USAGE;
        }
    }
    if let Some(l) = level {
        let Some(l) = Level::parse(&l) else {
            eprintln!("lidward: level must be debug, info, warn or error");
            return EXIT_USAGE;
        };
        filter.min_level = Some(l);
    }
    let dir = files::log_dir();
    let all = logging::files_newest_first(&dir);
    let print = |line: &str| {
        if json {
            println!("{line}");
        } else {
            println!("{}", logging::render(line));
        }
    };
    let (recent, complete) = logging::tail(&all, lines, &filter);
    for line in recent {
        print(&line);
    }
    if !follow {
        return if complete { 0 } else { EXIT_ERROR };
    }
    let path = dir.join(logging::CURRENT);
    let ident = |p: &Path| fs::metadata(p).map(|m| (m.ino(), m.len())).ok();
    let (mut ino, mut pos) = ident(&path).unwrap_or((0, 0));
    let mut partial = String::new();
    loop {
        std::thread::sleep(Duration::from_millis(500));
        let Some((i, len)) = ident(&path) else {
            continue;
        };
        if i != ino || len < pos {
            // Rotated: start the new segment from the top.
            ino = i;
            pos = 0;
            partial.clear();
        }
        if len > pos {
            if let Ok(mut f) = files::open_regular(&path) {
                let _ = f.seek(SeekFrom::Start(pos));
                let mut buf = String::new();
                let _ = f.read_to_string(&mut buf);
                pos = len;
                partial.push_str(&buf);
                while let Some(nl) = partial.find('\n') {
                    let line: String = partial.drain(..=nl).collect();
                    let line = line.trim_end();
                    if filter.matches(line) {
                        print(line);
                    }
                }
            }
        }
    }
}

fn confirmed_hold(s: &Status, actual: Option<bool>) -> bool {
    !s.dry_run
        && s.phase == "holding"
        && s.owned
        && s.pending_sleep_disabled.is_none()
        && s.sleep_disabled == Some(true)
        && actual == Some(true)
}

/// Rust ignores SIGPIPE, so `lidward status | head` would panic on a closed
/// pipe. Interactive commands get the default (quiet exit) back; the daemon
/// and guard keep ignoring it so a broken child pipe can't kill them.
fn restore_sigpipe() {
    crate::ffi::restore_default_sigpipe();
}

// ---------- install / uninstall ----------

fn plist_text(label: &str, args: &[&str], keep_alive: bool) -> String {
    let args: String = args.iter().fold(String::new(), |mut out, a| {
        let _ = writeln!(out, "    <string>{a}</string>");
        out
    });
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
{args}  </array>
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
    thermal.is_some_and(|t| t < daemon::HOT_LEVEL)
        && percent.is_some_and(|p| (crate::state::BATTERY_FLOOR..=100).contains(&p))
}

/// The display assertion is held, unless the user lets the display sleep.
fn display_as_wanted(s: &Status) -> bool {
    s.display_held || s.display_requested == Some(false)
}

/// Every version before 0.9 stayed awake on power without being asked, also
/// without a file. Later ones wait for the user.
fn was_automatic(version: &str) -> bool {
    let mut parts = version.split('.').map(|p| p.parse::<u32>().ok());
    matches!((parts.next(), parts.next()), (Some(Some(0)), Some(Some(minor))) if minor < 9)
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

fn install() -> i32 {
    if let Err(code) = need_root("install") {
        return code;
    }
    if files::root_overridden() {
        eprintln!("lidward: refusing to install while LIDWARD_ROOT is set");
        return EXIT_ERROR;
    }
    match install_files() {
        Ok(s) => {
            println!(
                "Installed lidward {} (pid {}). {}",
                s.version,
                s.pid,
                phase_text(&s)
            );
            println!("Check the service with `lidward doctor`.");
            0
        }
        Err(e) => {
            eprintln!("lidward: install failed: {e}");
            EXIT_ERROR
        }
    }
}

fn install_files() -> io::Result<Status> {
    let exe = fs::read(std::env::current_exe()?)?;
    let bin = files::bin_path();
    let link = files::link_path();
    // The admin dialog may have been open for minutes. Check again before
    // writing anything. Keep the display through both startup and rollback.
    let mut bridge = macos::DisplayAssertion::new();
    if bin.exists() || files::plist_path().exists() {
        let status = fresh_status();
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
        if status.is_some_and(|s| s.display_held) {
            bridge.set(true).map_err(io::Error::other)?;
        }
    }
    for path in [&bin, &link] {
        if let Some(dir) = path.parent() {
            fs::create_dir_all(dir)?;
        }
    }
    prepare_dir(&files::support_dir(), 0)?;
    prepare_dir(&files::log_dir(), 0)?;
    prepare_dir(&files::control_dir(), ADMIN_GID)?;
    fs::set_permissions(files::control_dir(), fs::Permissions::from_mode(0o770))?;
    let missing = fs::symlink_metadata(files::conditions_path())
        .is_err_and(|e| e.kind() == io::ErrorKind::NotFound);
    if missing && files::load_runstate()?.is_some_and(|r| was_automatic(&r.version)) {
        // Also readable for the old service, in case it has to come back.
        files::write_atomic(
            &files::conditions_path(),
            PLUGGED_IN.as_bytes(),
            0o644,
            true,
        )?;
    }

    let files = [
        (bin, exe, 0o755),
        (
            files::plist_path(),
            plist_text(files::LABEL, &["daemon"], true).into_bytes(),
            0o644,
        ),
        (
            files::guard_plist_path(),
            plist_text(files::GUARD_LABEL, &["guard"], false).into_bytes(),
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
    // Register the safety job before a new daemon can take a hold.
    for (label, plist) in [
        (files::GUARD_LABEL, files::guard_plist_path()),
        (files::LABEL, files::plist_path()),
    ] {
        let _ = launchctl(&["bootout", &format!("system/{label}")]);
        if label == files::GUARD_LABEL && version.is_none() && !plist.exists() {
            continue;
        }
        std::thread::sleep(Duration::from_millis(500));
        let (ok, out) = launchctl(&["bootstrap", "system", &plist.to_string_lossy()]);
        if !ok {
            return Err(io::Error::other(format!(
                "launchctl bootstrap {label} failed: {out}"
            )));
        }
    }
    wait_for_status(
        |s| new_daemon(s, previous_pid, before, version),
        Duration::from_secs(10),
    )
    .ok_or_else(|| io::Error::other("expected daemon did not report within 10 s"))
}

fn new_daemon(s: &Status, previous_pid: Option<u32>, since: i64, version: Option<&str>) -> bool {
    s.pid > 1
        && Some(s.pid) != previous_pid
        && s.started_at >= since
        && !s.dry_run
        && version.is_none_or(|v| s.version == v)
        && (s.lid_closed != Some(true)
            || s.phase != "holding"
            || (s.sleep_disabled == Some(true) && display_as_wanted(s)))
}

fn uninstall_release(
    force: bool,
    flag: Option<bool>,
    power: Power,
    lid: Option<bool>,
) -> io::Result<bool> {
    if force || power == Power::Battery || lid == Some(false) {
        return Ok(true);
    }
    if power == Power::Ac && lid == Some(true) && flag == Some(true) {
        return Ok(false); // preserve remote access on confirmed closed AC
    }
    Err(io::Error::other(
        "cannot verify power, lid or SleepDisabled",
    ))
}

fn stop_jobs() -> io::Result<fs::File> {
    for label in [files::GUARD_LABEL, files::LABEL] {
        let service = format!("system/{label}");
        let (ok, err) = launchctl(&["bootout", &service]);
        if !ok && launchctl(&["print", &service]).0 {
            return Err(io::Error::other(format!("could not stop {label}: {err}")));
        }
    }
    std::thread::sleep(Duration::from_millis(500));
    files::daemon_lock().map_err(|e| io::Error::other(format!("cannot verify daemon stopped: {e}")))
}

fn uninstall(release: bool) -> i32 {
    if let Err(code) = need_root("uninstall") {
        return code;
    }
    if files::root_overridden() {
        eprintln!("lidward: refusing to uninstall while LIDWARD_ROOT is set");
        return EXIT_ERROR;
    }
    // Check before stopping either service and re-read under the lock.
    let plan = || -> io::Result<_> {
        let owner = files::load_owner()?;
        let flag = macos::sleep_disabled();
        if !owner.owned || flag == Some(false) || files::reported_clear() {
            return Ok(None);
        }
        let power = daemon::confirm_power(macos::power_source(true), macos::battery());
        let clear = uninstall_release(release, flag, power, macos::lid_closed())?;
        Ok(Some((owner, clear)))
    };
    if let Err(e) = plan() {
        eprintln!("lidward: {e}. Installation unchanged.");
        return EXIT_ERROR;
    }
    let _lock = match stop_jobs() {
        Ok(lock) => lock,
        Err(e) => {
            eprintln!("lidward: {e}. Files kept for recovery.");
            return EXIT_ERROR;
        }
    };
    match plan() {
        Err(e) => {
            eprintln!("lidward: {e}. Files kept for recovery.");
            return EXIT_ERROR;
        }
        Ok(Some((mut owner, true))) => {
            if let Err(e) = daemon::finish_release(&mut owner, false) {
                eprintln!("lidward: {e}. Files kept. Retry uninstall or reinstall the service.");
                return EXIT_ERROR;
            }
            println!("Confirmed SleepDisabled=0.");
        }
        Ok(Some((_, false))) => println!("SleepDisabled left unchanged to preserve remote access. Check it on site after opening the lid."),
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

// Never recursively remove unrecognized files from a shared Mac.
fn remove_installation() -> io::Result<()> {
    // Never rewrite older settings during an upgrade. Only uninstall removes them.
    let legacy = files::control_dir();
    if fs::symlink_metadata(&legacy).is_ok_and(|m| m.is_dir()) {
        files::remove_if_present(&legacy.join("mode"))?;
        files::remove_if_present(&legacy.join("settings"))?;
        files::remove_if_present(&files::conditions_path())?;
        files::remove_if_present(&legacy.join("working.json"))?;
    }
    for path in [
        files::owner_path(),
        files::plist_path(),
        files::guard_plist_path(),
        files::runstate_path(),
        files::guard_state_path(),
        files::status_path(),
        files::lock_path(),
    ] {
        files::remove_if_present(&path)?;
    }
    for path in [legacy, files::support_dir(), files::run_dir()] {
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

// ---------- other apps ----------

/// Assertions younger than this are usually a background task finishing.
const ASSERTION_MIN_AGE_S: u64 = 10;

/// One power assertion from `pmset -g assertions`.
#[derive(Debug, PartialEq)]
struct Assertion {
    pid: u32,
    owner: String,
    kind: String,
    age_s: u64,
    /// runningboardd and coreaudiod hold assertions for an app: "Created for PID".
    for_pid: Option<u32>,
}

/// What an assertion keeps awake.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Hold {
    Display,
    System,
}

fn hold_of(kind: &str) -> Option<Hold> {
    match kind {
        "PreventUserIdleDisplaySleep" | "NoDisplaySleepAssertion" => Some(Hold::Display),
        "PreventUserIdleSystemSleep" | "NoIdleSleepAssertion" | "PreventSystemSleep" => {
            Some(Hold::System)
        }
        _ => None,
    }
}

/// `HH:MM:SS` (hours may exceed 99) to seconds.
fn hms_seconds(s: &str) -> Option<u64> {
    let mut parts = s.split(':').map(|p| p.parse::<u64>().ok());
    let (Some(Some(h)), Some(Some(m)), Some(Some(sec)), None) =
        (parts.next(), parts.next(), parts.next(), parts.next())
    else {
        return None;
    };
    Some(h * 3600 + m * 60 + sec)
}

/// The assertions under "Listed by owning process:".
fn parse_assertions(out: &str) -> Vec<Assertion> {
    let mut list: Vec<Assertion> = Vec::new();
    let mut inside = false;
    for line in out.lines() {
        if line.starts_with("Listed by owning process") {
            inside = true;
            continue;
        }
        if !inside {
            continue;
        }
        if !line.starts_with([' ', '\t']) {
            break; // "Kernel Assertions: ..."
        }
        let t = line.trim();
        if let Some(rest) = t.strip_prefix("Created for PID:") {
            if let Some(a) = list.last_mut() {
                a.for_pid = rest.trim().trim_end_matches('.').parse().ok();
            }
            continue;
        }
        let Some(rest) = t.strip_prefix("pid ") else {
            continue;
        };
        let Some((pid, rest)) = rest.split_once('(') else {
            continue;
        };
        let Some((owner, rest)) = rest.split_once("): ") else {
            continue;
        };
        let mut words = rest.split_whitespace();
        let (Some(_id), Some(age), Some(kind)) = (words.next(), words.next(), words.next()) else {
            continue;
        };
        let (Ok(pid), Some(age_s)) = (pid.trim().parse(), hms_seconds(age)) else {
            continue;
        };
        list.push(Assertion {
            pid,
            owner: owner.to_string(),
            kind: kind.to_string(),
            age_s,
            for_pid: None,
        });
    }
    list
}

/// Other apps keeping the Mac or the display awake, one entry per app and
/// kind with the oldest age. `path` finds the app or tool behind a pid.
fn other_holds(
    list: &[Assertion],
    path: impl Fn(u32) -> Option<String>,
) -> Vec<(String, Hold, u64)> {
    let mut out: Vec<(String, Hold, u64)> = Vec::new();
    for a in list {
        let Some(hold) = hold_of(&a.kind) else {
            continue;
        };
        if a.age_s < ASSERTION_MIN_AGE_S || a.owner == "powerd" {
            continue;
        }
        let pid = a.for_pid.unwrap_or(a.pid);
        let app = path(pid).unwrap_or_else(|| a.owner.clone());
        if macos::app_label(&app).to_lowercase().contains("lidward") {
            continue;
        }
        match out.iter_mut().find(|(n, h, _)| *n == app && *h == hold) {
            Some(e) => e.2 = e.2.max(a.age_s),
            None => out.push((app, hold, a.age_s)),
        }
    }
    out.sort_by(|a, b| a.1.cmp(&b.1).then(b.2.cmp(&a.2)));
    out
}

fn assertions() -> Result<Vec<Assertion>, macos::CmdError> {
    macos::run("/usr/bin/pmset", &["-g", "assertions"], macos::CMD_TIMEOUT)
        .map(|text| parse_assertions(&text))
}

/// The app shows these, so macOS's own services stay out.
fn others(json: bool) -> i32 {
    let list = match assertions() {
        Ok(list) => list,
        Err(e) => {
            eprintln!("lidward: couldn't check power assertions: {e}");
            return EXIT_ERROR;
        }
    };
    let mut paths: Vec<String> = other_holds(&list, macos::process_app)
        .into_iter()
        .map(|(path, ..)| path)
        .filter(|path| path.starts_with('/') && !macos::system_service(path))
        .collect();
    paths.sort_by_key(|path| macos::app_label(path).to_lowercase());
    paths.dedup();
    if json {
        println!("{}", serde_json::json!(paths));
    } else {
        for path in &paths {
            println!("{}", macos::app_label(path));
        }
    }
    0
}

fn age_label(s: u64) -> String {
    match s {
        0..=59 => format!("{s} s"),
        60..=3599 => format!("{} min", s / 60),
        _ => format!("{} h {} min", s / 3600, s % 3600 / 60),
    }
}

// ---------- doctor ----------

#[derive(Default)]
struct Report {
    out: String,
    warnings: u32,
    fails: u32,
}

impl Report {
    fn section(&mut self, name: &str) {
        let _ = writeln!(self.out, "{name}");
    }
    fn ok(&mut self, msg: &str) {
        let _ = writeln!(self.out, "  ok    {msg}");
    }
    fn info(&mut self, msg: &str) {
        let _ = writeln!(self.out, "  info  {msg}");
    }
    fn warn(&mut self, msg: &str) {
        self.warnings += 1;
        let _ = writeln!(self.out, "  warn  {msg}");
    }
    fn fail(&mut self, msg: &str) {
        self.fails += 1;
        let _ = writeln!(self.out, "  FAIL  {msg}");
    }
}

fn dir_size(dir: &Path) -> u64 {
    fs::read_dir(dir).map_or(0, |d| {
        d.flatten()
            .filter_map(|e| e.metadata().ok())
            .filter(fs::Metadata::is_file)
            .map(|m| m.len())
            .sum()
    })
}

fn doctor_report() -> Report {
    let mut r = Report::default();

    r.section("lidward");
    let status = fresh_status().filter(|s| !s.dry_run);
    match &status {
        Some(s) => r.ok(&format!(
            "daemon running (pid {}, v{}): {}",
            s.pid, s.version, s.phase
        )),
        _ if files::plist_path().exists() => {
            r.fail("installed but not running: see `lidward logs` and /var/log/lidward/stderr.log");
        }
        _ => r.fail("not installed: sudo lidward install"),
    }
    if files::plist_path().exists() {
        if files::guard_plist_path().exists() {
            r.ok("guard job installed (releases the flag on battery if the daemon dies)");
        } else {
            r.warn("guard job missing: rerun `sudo lidward install`");
        }
        if !files::control_dir().is_dir() {
            r.warn("conditions folder missing: rerun `sudo lidward install`");
        }
    }
    if let Ok(Some(rs)) = files::load_runstate() {
        if rs.unclean_exits > 0 {
            r.info(&format!(
                "{} unclean daemon stop(s) recorded; see `lidward logs --grep unclean`",
                rs.unclean_exits
            ));
        }
    }
    r.section("power");
    match macos::power() {
        Power::Ac => r.ok("on external power"),
        Power::Battery => r.ok("on battery"),
        Power::Unknown => r.warn("power source unavailable"),
    }
    let sd = macos::sleep_disabled();
    if let Some(s) = &status {
        if s.settings_error.is_some() {
            r.warn("conditions file rejected, holding on external power only: run `lidward set`");
        }
        if s.thermal_pressure.is_none() {
            r.warn("thermal pressure unavailable");
        }
        if s.conflicts > 0 {
            r.warn(&format!("SleepDisabled dropped {} time(s) since service start. See `lidward logs --grep conflict`", s.conflicts));
        }
        if let Some(problem) = flag_issue(s, sd) {
            if sd == Some(false) {
                r.fail(problem);
            } else {
                r.warn(problem);
            }
        } else if !s.owned && sd == Some(true) {
            r.info("SleepDisabled=1 is not owned by lidward");
        } else if matches!(s.phase.as_str(), "holding" | "grace") {
            r.ok("SleepDisabled=1 while holding");
        }
        if let Some(want) = s.display_requested {
            match macos::display_active(s.pid) {
                Some(false) if want => r.fail("display hold requested but not active"),
                Some(true) if !want => r.warn("display hold release pending"),
                None => r.warn("couldn't verify the display hold"),
                Some(true) => r.ok("display hold active"),
                Some(false) => r.ok("display hold released"),
            }
        }
    }
    // Read current assertions on demand. A running or installed app by itself
    // says nothing about which process holds a power assertion.
    match assertions() {
        Ok(list) => {
            for (app, hold, age) in other_holds(&list, macos::process_app) {
                let target = match hold {
                    Hold::Display => "display",
                    Hold::System => "system",
                };
                r.info(&format!(
                    "{} prevents idle {target} sleep ({})",
                    macos::app_label(&app),
                    age_label(age)
                ));
            }
        }
        Err(e) => r.warn(&format!("couldn't check power assertions: {e}")),
    }
    r.section("logs");
    if let Err(e) = fs::read_dir(files::log_dir()) {
        if e.kind() != io::ErrorKind::NotFound || status.is_some() {
            r.warn(&format!("log folder unreadable: {e}"));
            return r;
        }
    }
    let size = dir_size(&files::log_dir());
    let archives = logging::archives(&files::log_dir()).len();
    #[expect(clippy::cast_precision_loss, reason = "a rounded size for display")]
    let mb = size as f64 / 1_048_576.0;
    r.ok(&format!(
        "{mb:.1} MB in {} ({archives} compressed segment(s))",
        files::log_dir().display()
    ));
    r
}

fn doctor() -> i32 {
    let r = doctor_report();
    print!("{}", r.out);
    println!();
    if r.fails == 0 {
        if r.warnings > 0 {
            println!("{} warning(s), no failed checks.", r.warnings);
        } else {
            println!("No problems found.");
        }
        0
    } else {
        println!("{} problem(s) found.", r.fails);
        EXIT_ERROR
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn retired_commands_are_rejected_without_dispatching() {
        for cmd in ["selftest", "restart", "diagnose", "set"] {
            assert!(Cli::try_parse_from(["lidward", cmd]).is_err(), "{cmd}");
        }
    }

    #[test]
    fn set_accepts_only_known_conditions_within_limits() {
        let parse = |args: &[&str]| Cli::try_parse_from([&["lidward", "set"], args].concat());
        for ok in [
            &["--on-power", "off"][..],
            &["--on-power", "on", "--for", "90m", "--floor", "10"],
            &["--for", "off", "--floor", "50", "--closed-hours", "12"],
            &["--for", "forever", "--closed-hours", "0"],
            &["--on-power", "off", "--linger", "20s"],
            &["--others", "on", "--met", "120"],
            &[
                "--linger",
                "30m",
                "--lock-after",
                "off",
                "--lock-on-open",
                "off",
            ],
            &[
                "--heat-warm",
                "notify",
                "--heat-hot",
                "stop",
                "--heat-after",
                "15",
            ],
            &["--heat-early", "off", "--display", "off"],
        ] {
            assert!(parse(ok).is_ok(), "{ok:?}");
        }
        for bad in [
            &[][..],
            &["power=on"],
            &["--on-power", "maybe"],
            &["--auto", "on"],
            &["--mode", "on"],
            &["--for", "10s"],
            &["--for", "25h"],
            &["--for", "0"],
            &["--for", "-5m"],
            &["--for", "soon"],
            &["--met", "301"],
            &["--met", "-1"],
            &["--linger", "31m"],
            &["--linger", "3d"],
            &["--lock-after", "61m"],
            &["--heat-hot", "fan"],
            &["--heat-after", "14"],
            &["--heat-after", "61"],
            &["--floor", "9"],
            &["--floor", "51"],
            &["--closed-hours", "13"],
            &["--lock-on-open", "maybe"],
        ] {
            assert!(parse(bad).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn a_choice_changes_only_what_it_names() {
        let start = Conditions {
            until: Some(500),
            ..Conditions::plugged_in()
        };
        let choose = |c: Conditions, args: &[&str]| {
            let args = [&["lidward", "set"], args].concat();
            let Cmd::Set(choices) = Cli::parse_from(args).command else {
                panic!("not a choice")
            };
            choices.apply(c, 100)
        };
        assert_eq!(choose(start, &["--floor", "30"]).until, Some(500));
        assert_eq!(choose(start, &["--on-power", "off"]).until, Some(500));
        let forever = choose(start, &["--for", "forever"]);
        assert!(forever.unlimited && forever.on_power && forever.until.is_none());
        let hour = choose(forever, &["--for", "1h"]);
        assert_eq!((hour.until, hour.unlimited), (Some(3_700), false));
        // Off lets the Mac sleep now. Any later choice counts again.
        let met = choose(hour, &["--met", "120"]);
        let off = choose(met, &["--for", "off"]);
        let expected = Conditions {
            off_at: Some(100),
            ..Conditions::plugged_in()
        };
        assert_eq!(off, expected);
        assert_eq!(choose(off, &["--floor", "30"]).off_at, Some(100));
        assert_eq!(choose(off, &["--on-power", "off"]).off_at, Some(100));
        for again in [
            &["--on-power", "on"][..],
            &["--for", "1h"],
            &["--for", "forever"],
            &["--for", "off", "--on-power", "on"],
        ] {
            assert_eq!(choose(off, again).off_at, None, "{again:?}");
        }
        for (args, reports) in [
            (&["--met", "120"][..], true),
            (&["--others", "on", "--met", "0"], true),
            (&["--met", "120", "--floor", "30"], false),
            (&["--for", "off"], false),
        ] {
            let args = [&["lidward", "set"], args].concat();
            let Cmd::Set(choices) = Cli::parse_from(args).command else {
                panic!("not a choice")
            };
            assert_eq!(choices.only_reports(), reports);
        }
        assert_eq!(choose(start, &["--met", "120"]).met_until, Some(220));
        assert_eq!(choose(start, &["--met", "0"]).met_until, None);
        let old = Conditions {
            until: Some(99),
            ..start
        };
        assert_eq!(choose(old, &["--linger", "5m"]).until, None);
        // What the app sends survives the file.
        let all = ["--others", "on", "--heat-hot", "stop", "--lock-after", "5m"];
        let c = choose(start, &all);
        let text = serde_json::to_string(&c).unwrap();
        assert_eq!(Conditions::parse(&text).unwrap(), c);
        assert_eq!(
            (c.others, c.heat_hot, c.lock_after_s),
            (true, Heat::Stop, 300)
        );
    }

    #[test]
    fn only_an_old_version_counts_as_automatic() {
        for (version, automatic) in [
            ("0.5.5", true),
            ("0.8.0", true),
            ("0.9.0", false),
            ("0.10.0", false),
            ("1.0.0", false),
            ("", false),
            ("x.1", false),
        ] {
            assert_eq!(was_automatic(version), automatic, "{version}");
        }
    }

    #[test]
    fn uninstall_preserves_recovery_on_ambiguous_power_or_lid() {
        let yes = Some(true);
        assert!(uninstall_release(false, yes, Power::Unknown, yes).is_err());
        assert!(uninstall_release(false, yes, Power::Ac, None).is_err());
        assert!(uninstall_release(false, None, Power::Ac, yes).is_err());
        assert!(!uninstall_release(false, yes, Power::Ac, yes).unwrap());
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
        for phase in [
            "grace",
            "released",
            "battery-low",
            "thermal",
            "off",
            "unknown-power",
        ] {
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
    fn verify_restarted_daemon_and_flag_reports() {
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
        s.sleep_disabled = Some(false);
        s.dry_run = true;
        assert!(!new_daemon(&s, None, 101, None));
        assert!(phase_text(&s).contains("SleepDisabled=0"));
        s.phase = "grace".into();
        assert!(flag_issue(&s, None).is_some());
        assert_eq!(flag_issue(&s, Some(true)), None);
        s.phase = "off".into();
        s.pending_sleep_disabled = Some(false);
        assert_eq!(
            flag_issue(&s, Some(true)),
            Some("SleepDisabled=1, release pending")
        );
        assert_eq!(flag_issue(&s, Some(false)), None);
    }

    fn service_fixture(dir: &Path) -> [(PathBuf, Vec<u8>, u32); 3] {
        [("bin", 0o755), ("main", 0o644), ("guard", 0o644)]
            .map(|(name, mode)| (dir.join(name), b"new".to_vec(), mode))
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

    #[test]
    fn plists_differ_by_schedule() {
        let d = plist_text("x", &["daemon"], true);
        assert!(d.contains("KeepAlive") && !d.contains("StartInterval"));
        let g = plist_text("y", &["guard"], false);
        assert!(g.contains("StartInterval") && !g.contains("KeepAlive"));
        assert!(g.contains("<string>guard</string>"));
    }

    const ASSERTIONS: &str = "2026-12-17 00:03:15 +0900 \nAssertion status system-wide:\n   PreventUserIdleDisplaySleep    1\n   PreventUserIdleSystemSleep     1\nListed by owning process:\n   pid 24135(lidward): [0x0000e5390005938b] 05:35:27 PreventUserIdleDisplaySleep named: \"lidward: keep the display awake\"  \n   pid 628(runningboardd): [0x000133d80001993a] 00:00:03 PreventUserIdleSystemSleep named: \"osservice<local.app(501)>628-37859:StorageDB\"  \n\tCreated for PID: 37859. \n   pid 628(runningboardd): [0x000133d80001993b] 00:12:00 PreventUserIdleSystemSleep named: \"job\"  \n\tCreated for PID: 37859. \n   pid 565(powerd): [0x0000942e00018a7b] 11:21:14 PreventUserIdleSystemSleep named: \"Powerd - Prevent sleep while display is on\"  \n   pid 900(zoom.us): [0x01] 120:00:05 NoDisplaySleepAssertion named: \"zoom\"  \n   pid 901(backupd): [0x02] 00:30:00 BackgroundTask named: \"backup\"  \nKernel Assertions: 0x104=USB,MAGICWAKE\n   id=585  level=255 0x4=USB creat=2026. 12. 16. 02:20 description=usb owner=Key\n";

    #[test]
    fn assertions_are_parsed_with_the_app_they_serve() {
        let list = parse_assertions(ASSERTIONS);
        assert_eq!(list.len(), 6, "{list:?}");
        assert_eq!(list[0].owner, "lidward");
        assert_eq!(list[0].age_s, 5 * 3600 + 35 * 60 + 27);
        assert_eq!(list[1].for_pid, Some(37859));
        assert_eq!(list[4].age_s, 120 * 3600 + 5);
        assert!(
            list.iter().all(|a| a.owner != "Key"),
            "kernel lines stay out"
        );
    }

    #[test]
    fn other_holds_skip_lidward_powerd_and_brief_tasks() {
        let list = parse_assertions(ASSERTIONS);
        let path = |pid: u32| match pid {
            37859 => Some("/Applications/oMLX.app".to_string()),
            24135 => Some("/usr/local/libexec/lidward".to_string()),
            _ => None,
        };
        let holds = other_holds(&list, path);
        assert_eq!(
            holds,
            vec![
                ("zoom.us".to_string(), Hold::Display, 120 * 3600 + 5),
                ("/Applications/oMLX.app".to_string(), Hold::System, 12 * 60),
            ]
        );
    }

    #[test]
    fn an_app_is_named_by_its_outer_bundle_and_macos_services_are_not_apps() {
        for (path, app, name, system) in [
            (
                "/Applications/oMLX.app/Contents/MacOS/omlx-app",
                "/Applications/oMLX.app",
                "oMLX",
                false,
            ),
            (
                "/Applications/A.app/Contents/Library/LoginItems/H.app/Contents/MacOS/h",
                "/Applications/A.app",
                "A",
                false,
            ),
            (
                "/usr/bin/caffeinate",
                "/usr/bin/caffeinate",
                "caffeinate",
                false,
            ),
            (
                "/System/Applications/Music.app/Contents/MacOS/Music",
                "/System/Applications/Music.app",
                "Music",
                false,
            ),
            (
                "/usr/sbin/coreaudiod",
                "/usr/sbin/coreaudiod",
                "coreaudiod",
                true,
            ),
            (
                "/System/Library/CoreServices/powerd.bundle/powerd",
                "/System/Library/CoreServices/powerd.bundle/powerd",
                "powerd",
                true,
            ),
        ] {
            assert_eq!(macos::app_path(path), app);
            assert_eq!(macos::app_label(app), name);
            assert_eq!(macos::system_service(app), system, "{path}");
        }
    }

    #[test]
    fn ages_read_like_people_say_them() {
        assert_eq!(age_label(42), "42 s");
        assert_eq!(age_label(12 * 60), "12 min");
        assert_eq!(age_label(5 * 3600 + 35 * 60 + 27), "5 h 35 min");
        assert_eq!(hms_seconds("1:2"), None);
    }

    // ---------- snapshots ----------

    /// The launchd jobs the installer writes as root.
    #[test]
    fn launchd_job_files() {
        insta::assert_snapshot!("daemon_plist", plist_text(files::LABEL, &["daemon"], true));
        insta::assert_snapshot!(
            "guard_plist",
            plist_text(files::GUARD_LABEL, &["guard"], false)
        );
    }

    /// Every phase line `lidward status` prints, including the ones that flag
    /// a mismatch between the decision and what powerd reports.
    #[test]
    fn status_lines() {
        use std::fmt::Write as _;
        let mut out = String::new();
        let phases = [
            "holding",
            "grace",
            "released",
            "battery-low",
            "thermal",
            "closed-limit",
            "off",
            "unknown-power",
            "starting",
        ];
        for phase in phases {
            let hold = matches!(phase, "holding" | "grace");
            for actual in [Some(hold), Some(!hold), None] {
                let s = Status {
                    phase: phase.into(),
                    reason: Some("ac".into()),
                    grace_remaining_s: (phase == "grace").then_some(95),
                    battery_percent: Some(12),
                    sleep_disabled: actual,
                    ..Status::default()
                };
                let _ = writeln!(out, "{phase}, SleepDisabled {actual:?}: {}", phase_text(&s));
            }
        }
        let unreadable = Status {
            phase: "battery-low".into(),
            sleep_disabled: Some(false),
            ..Status::default()
        };
        let _ = writeln!(out, "battery-low, no reading: {}", phase_text(&unreadable));
        let lingering = Status {
            phase: "holding".into(),
            reason: Some("ac".into()),
            grace_remaining_s: Some(12),
            sleep_disabled: Some(true),
            ..Status::default()
        };
        let _ = writeln!(out, "lingering: {}", phase_text(&lingering));
        let plugged = Conditions::plugged_in();
        for c in [
            Conditions::default(),
            plugged,
            Conditions {
                unlimited: true,
                closed_hours: 0,
                ..plugged
            },
            Conditions {
                others: true,
                heat_hot: Heat::Notify,
                lock_on_open: true,
                ..plugged
            },
            Conditions {
                on_power: false,
                others: true,
                heat_early: false,
                lock_on_open: true,
                lock_after_s: 300,
                ..plugged
            },
        ] {
            let _ = writeln!(
                out,
                "chosen: {} | stops {} | opened {} | {}",
                choice_text(&c),
                limits_text(&c),
                lock_text(&c),
                heat_text(&c)
            );
        }
        insta::assert_snapshot!(out);
    }

    // ---------- properties ----------

    use proptest::prelude::*;

    proptest! {
        #[test]
        fn assertion_parser_never_panics(
            lines in proptest::collection::vec(
                "[ \t]{0,2}(pid [0-9 -]{0,8}\\([^)]{0,10}\\): [^\n]{0,40}|Created for PID: ?[0-9.-]{0,8}|[^\n]{0,30})",
                0..10,
            ),
            noise in "\\PC{0,60}",
        ) {
            let _ = parse_assertions(&format!("Listed by owning process:\n{}", lines.join("\n")));
            let _ = parse_assertions(&noise);
        }

        #[test]
        fn clock_texts_never_panic(text in "[0-9:]{0,12}|\\PC{0,12}") {
            let _ = hms_seconds(&text);
        }

    }
}
