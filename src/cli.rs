//! Command-line interface.

use crate::apps;
use crate::conditions::{Conditions, OVERHEATED, TIMER_MAX_S};
use crate::daemon;
use crate::files::{self, Status};
use crate::guard;
use crate::install;
use crate::logging::{self, Filter, Level};
use crate::macos;
use crate::state::Power;
use clap::builder::BoolishValueParser;
use clap::{Args, Parser, Subcommand};
use std::fmt::Write as _;
use std::fs;
use std::io::{self, Read, Seek, SeekFrom};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

/// Exit codes: 0 ok, 1 error, 2 usage, 3 not installed or not running.
pub const EXIT_ERROR: i32 = 1;
const EXIT_USAGE: i32 = 2;
const EXIT_NOT_RUNNING: i32 = 3;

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

/// Anything left out stays as it is.
#[derive(Args, Clone, Copy, Default, PartialEq)]
struct Choices {
    /// Stay awake for 1m to 24h, e.g. 90m or 3h, or "forever", on power or battery.
    /// "off" lets the Mac sleep now
    #[arg(long = "for", value_name = "DURATION", value_parser = awake)]
    awake: Option<Awake>,
    /// Turn on by itself while external power is connected
    #[arg(long, value_name = "on|off", value_parser = BoolishValueParser::new())]
    on_power: Option<bool>,
    /// Stay awake with the lid closed, too
    #[arg(long, value_name = "on|off", value_parser = BoolishValueParser::new())]
    awake_closed: Option<bool>,
    /// Keep the display on, too
    #[arg(long, value_name = "on|off", value_parser = BoolishValueParser::new())]
    display: Option<bool>,
    /// Lock the screen when the lid opens on a Mac that stayed awake
    #[arg(long, value_name = "on|off", value_parser = BoolishValueParser::new())]
    lock_on_open: Option<bool>,
    /// With the lid closed, let the Mac sleep once the battery reaches this
    /// temperature, 40 to 55. It always sleeps if macOS reports overheating
    #[arg(long, value_name = "CELSIUS", value_parser = clap::value_parser!(u8).range(40..=55))]
    heat_stop: Option<u8>,
    /// How long the heat has to last, 30 to 180 seconds
    #[arg(long, value_name = "SECONDS", value_parser = clap::value_parser!(u16).range(30..=180))]
    heat_secs: Option<u16>,
    /// On battery, let the Mac sleep 5 °C sooner
    #[arg(long, value_name = "on|off", value_parser = BoolishValueParser::new())]
    heat_sooner: Option<bool>,
    /// Stay awake this long after the power is gone, 0 to 600 seconds
    #[arg(long, value_name = "SECONDS", value_parser = clap::value_parser!(u16).range(0..=600))]
    power_wait: Option<u16>,
    /// Let the Mac sleep below this battery level, 10 to 50
    #[arg(long, value_name = "PERCENT", value_parser = clap::value_parser!(u8).range(10..=50))]
    floor: Option<u8>,
    /// Let the Mac sleep after this many hours awake on battery with the lid closed, 1 to 12. 0 is no limit
    #[arg(long, value_name = "HOURS", value_parser = clap::value_parser!(u8).range(0..=12))]
    closed_hours: Option<u8>,
}

impl Choices {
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
            awake_closed: self.awake_closed.unwrap_or(c.awake_closed),
            display: self.display.unwrap_or(c.display),
            lock_on_open: self.lock_on_open.unwrap_or(c.lock_on_open),
            heat_stop: self.heat_stop.unwrap_or(c.heat_stop),
            heat_secs: self.heat_secs.unwrap_or(c.heat_secs),
            heat_sooner: self.heat_sooner.unwrap_or(c.heat_sooner),
            power_wait: self.power_wait.unwrap_or(c.power_wait),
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
        Cmd::Others { json } => apps::print(json),
        Cmd::Doctor => doctor(),
        Cmd::Install => install::install(),
        Cmd::Uninstall { release } => install::uninstall(release),
        Cmd::Daemon { dry_run } => daemon::run(dry_run),
        Cmd::Guard => guard::run(),
    }
}

// ---------- helpers ----------

fn flag(v: Option<bool>) -> &'static str {
    match v {
        Some(true) => "1",
        Some(false) => "0",
        None => "?",
    }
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

pub fn phase_text(s: &Status) -> String {
    if let Some(issue) = flag_issue(s, s.sleep_disabled) {
        return format!("{}: {issue}", s.phase);
    }
    let reason = s.reason.as_deref().unwrap_or("-");
    match s.phase.as_str() {
        "holding" if s.grace_remaining_s.is_some() => format!(
            "holding ({reason}): the power is gone, staying awake {} more",
            files::human_secs(s.grace_remaining_s.unwrap_or(0))
        ),
        "holding" if !s.conditions.awake_closed => {
            format!("holding ({reason}): the Mac stays awake until the lid closes")
        }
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
    let otherwise = if c.on_power {
        "while external power is connected"
    } else {
        "off"
    };
    let lid = if c.awake_closed {
        ""
    } else {
        ", only with the lid open"
    };
    match (c.until, c.unlimited) {
        (Some(t), _) => format!("until {}, then {otherwise}{lid}", files::local_time(t)),
        (None, true) => format!("until turned off{lid}"),
        (None, false) => format!("{otherwise}{lid}"),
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
    let sooner = if c.heat_sooner {
        ", 5 °C sooner on battery"
    } else {
        ""
    };
    let lasting = files::human_secs(c.heat_secs.into());
    format!(
        "sleeps after {lasting} at {} °C or more{sooner}",
        c.heat_stop
    )
}

fn lock_text(c: &Conditions) -> &'static str {
    if c.lock_on_open {
        "locks the screen"
    } else {
        "leaves the screen as it is"
    }
}

// ---------- set ----------

fn set(choices: &Choices) -> i32 {
    let now = files::now_s();
    let change = || -> io::Result<Conditions> {
        let _lock = files::control_lock()?;
        // Start over from the safe choices if the previous file is unreadable.
        let previous = Conditions::load().unwrap_or_else(|_| Conditions::unreadable());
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
        if let Some(c) = s.readings.celsius {
            println!("  battery        {c} °C");
        }
        if let Some(t) = s.thermal_pressure {
            let word = if t < OVERHEATED { "" } else { ", overheated" };
            println!("  pressure       {t} of 4{word}");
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
    let app = files::app_log_dir();
    let print = |line: &str| {
        if json {
            println!("{line}");
        } else {
            println!("{}", logging::render(line));
        }
    };
    let (service, intact) = logging::tail(&logging::files_newest_first(&dir), lines, &filter);
    let (own, own_intact) = app.as_ref().map_or((Vec::new(), true), |dir| {
        logging::tail(&logging::app_files_newest_first(dir), lines, &filter)
    });
    for line in logging::merge(service, own, lines) {
        print(&line);
    }
    if !follow {
        return if intact && own_intact { 0 } else { EXIT_ERROR };
    }
    let mut logs: Vec<Follow> = std::iter::once(dir.join(logging::CURRENT))
        .chain(app.map(|dir| dir.join(logging::APP_CURRENT)))
        .map(Follow::new)
        .collect();
    loop {
        std::thread::sleep(Duration::from_millis(500));
        for log in &mut logs {
            log.read(|line| {
                if filter.matches(line) {
                    print(line);
                }
            });
        }
    }
}

/// Reads what is added to a log, across rotations.
struct Follow {
    path: PathBuf,
    ino: u64,
    pos: u64,
    partial: String,
}

impl Follow {
    fn new(path: PathBuf) -> Self {
        let (ino, pos) = Self::ident(&path).unwrap_or((0, 0));
        Follow {
            path,
            ino,
            pos,
            partial: String::new(),
        }
    }

    fn ident(path: &Path) -> Option<(u64, u64)> {
        fs::metadata(path).map(|m| (m.ino(), m.len())).ok()
    }

    fn read(&mut self, mut line: impl FnMut(&str)) {
        let Some((ino, len)) = Self::ident(&self.path) else {
            return;
        };
        if ino != self.ino || len < self.pos {
            // Rotated: start the new segment from the top.
            (self.ino, self.pos) = (ino, 0);
            self.partial.clear();
        }
        if len == self.pos {
            return;
        }
        let Ok(mut file) = files::open_regular(&self.path) else {
            return;
        };
        let _ = file.seek(SeekFrom::Start(self.pos));
        let _ = file.take(len - self.pos).read_to_string(&mut self.partial);
        self.pos = len;
        while let Some(end) = self.partial.find('\n') {
            let whole: String = self.partial.drain(..=end).collect();
            line(whole.trim_end());
        }
    }
}

/// Rust ignores SIGPIPE, so `lidward status | head` would panic on a closed
/// pipe. Interactive commands get the default (quiet exit) back; the daemon
/// and guard keep ignoring it so a broken child pipe can't kill them.
fn restore_sigpipe() {
    crate::ffi::restore_default_sigpipe();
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
    let status = files::fresh_status().filter(|s| !s.dry_run);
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
    match apps::holds() {
        Ok(list) => {
            for (app, hold, age) in list {
                let target = match hold {
                    apps::Hold::Display => "display",
                    apps::Hold::System => "system",
                };
                r.info(&format!(
                    "{} prevents idle {target} sleep ({})",
                    macos::app_label(&app),
                    apps::age_label(age)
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
            &["--awake-closed", "off"],
            &["--lock-on-open", "off", "--heat-stop", "40"],
            &[
                "--heat-stop",
                "55",
                "--heat-secs",
                "30",
                "--heat-sooner",
                "off",
            ],
            &["--power-wait", "0", "--display", "off"],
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
            &["--awake-closed", "maybe"],
            &["--others", "on"],
            &["--linger", "20s"],
            &["--heat-stop", "3"],
            &["--heat-stop", "56"],
            &["--heat-secs", "29"],
            &["--power-wait", "601"],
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
        let off = choose(hour, &["--for", "off"]);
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
        let old = Conditions {
            until: Some(99),
            ..start
        };
        assert_eq!(choose(old, &["--floor", "30"]).until, None);
        // What the app sends survives the file.
        let c = choose(start, &["--awake-closed", "off", "--heat-stop", "45"]);
        let text = serde_json::to_string(&c).unwrap();
        assert_eq!(Conditions::parse(&text).unwrap(), c);
        assert_eq!((c.awake_closed, c.heat_stop), (false, 45));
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
                awake_closed: false,
                heat_stop: 45,
                lock_on_open: true,
                ..plugged
            },
            Conditions {
                on_power: false,
                heat_stop: 40,
                heat_sooner: false,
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

    #[test]
    fn a_flag_that_differs_from_the_phase_is_reported() {
        let mut s = Status {
            phase: "holding".into(),
            sleep_disabled: Some(false),
            ..Status::default()
        };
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
}
