//! Command-line interface.

use crate::apps;
use crate::conditions::{self, Conditions, HEAT_SECS, OVERHEATED, SOONER, TIMER_MAX_S};
use crate::daemon;
use crate::files::{self, RunState, Status};
use crate::guard;
use crate::install;
use crate::logging::{self, Filter, Level};
use crate::macos;
use clap::builder::BoolishValueParser;
use clap::{Args, Parser, Subcommand};
use std::fs::{self, File};
use std::io::{self, Read, Seek, SeekFrom};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

/// Exit codes: 0 ok, 1 error, 2 usage, 3 not installed or not running.
pub const EXIT_ERROR: i32 = 1;
const EXIT_USAGE: i32 = 2;
const EXIT_NOT_RUNNING: i32 = 3;

#[derive(Parser)]
#[command(version, about)]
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
        /// Only the last lines, 40 unless --since is given
        #[arg(short = 'n', long)]
        lines: Option<usize>,
        /// Keep printing new lines
        #[arg(short, long)]
        follow: bool,
        /// Only lines newer than this, e.g. 2h, 1d
        #[arg(long, value_name = "DURATION")]
        since: Option<String>,
        /// Minimum level: info, warn, error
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
    #[arg(long, value_name = "on|off", hide_possible_values = true, value_parser = BoolishValueParser::new())]
    on_power: Option<bool>,
    /// Stay awake with the lid closed, too
    #[arg(long, value_name = "on|off", hide_possible_values = true, value_parser = BoolishValueParser::new())]
    awake_closed: Option<bool>,
    /// Keep the display on, too
    #[arg(long, value_name = "on|off", hide_possible_values = true, value_parser = BoolishValueParser::new())]
    display: Option<bool>,
    /// Lock the screen when the lid opens on a Mac that stayed awake
    #[arg(long, value_name = "on|off", hide_possible_values = true, value_parser = BoolishValueParser::new())]
    lock_on_open: Option<bool>,
    /// With the lid closed, let the Mac sleep once the battery reaches this
    /// temperature, 40 to 55, or 5 less without external power. It always
    /// sleeps if macOS reports overheating
    #[arg(long, value_name = "CELSIUS", value_parser = clap::value_parser!(u8).range(conditions::HEAT_STOPS))]
    heat_stop: Option<u8>,
    /// Stay awake this long after the power is gone, 0 to 600 seconds
    #[arg(long, value_name = "SECONDS", value_parser = clap::value_parser!(u16).range(conditions::POWER_WAITS))]
    power_wait: Option<u16>,
    /// Let the Mac sleep below this battery level, 10 to 50
    #[arg(long, value_name = "PERCENT", value_parser = clap::value_parser!(u8).range(conditions::FLOORS))]
    floor: Option<u8>,
    /// Let the Mac sleep after this many hours awake on battery with the lid closed, 1 to 12. 0 is no limit
    #[arg(long, value_name = "HOURS", value_parser = clap::value_parser!(u8).range(conditions::CLOSED_LIMITS))]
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
            power_wait: self.power_wait.unwrap_or(c.power_wait),
            battery_floor: self.floor.unwrap_or(c.battery_floor),
            closed_hours: self.closed_hours.unwrap_or(c.closed_hours),
        }
    }
}

pub fn run() -> i32 {
    let cli = Cli::parse();
    // The daemon and guard keep ignoring SIGPIPE so a broken child pipe can't kill them.
    if !matches!(cli.command, Cmd::Daemon { .. } | Cmd::Guard) {
        crate::ffi::restore_default_sigpipe();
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
fn flag_issue(s: &Status) -> Option<&'static str> {
    match (s.phase.as_str(), s.sleep_disabled) {
        ("unknown-power", _) => None,
        (_, None) => Some("SleepDisabled is unreadable"),
        ("holding", Some(false)) => Some("hold requested but SleepDisabled=0"),
        ("released" | "battery-low" | "thermal" | "closed-limit", Some(true)) => {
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
    if let Some(issue) = flag_issue(s) {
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
        "unknown-power" if s.pending_sleep_disabled == Some(false) => {
            "power source unreadable: release pending".into()
        }
        "unknown-power" => "power source unreadable: starting nothing new".into(),
        other => other.into(),
    }
}

fn choice_text(c: &Conditions, muted: bool) -> String {
    let otherwise = match (c.on_power, muted) {
        (true, false) => "while external power is connected",
        (true, true) => "off until external power is connected again",
        (false, _) => "off",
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
    if !c.awake_closed {
        return "sleeps".into();
    }
    let lasting = files::human_secs(HEAT_SECS);
    let stop = i64::from(c.heat_stop);
    format!(
        "sleeps after {lasting} at {stop} °C or more, {} °C on battery",
        stop - SOONER
    )
}

fn lock_text(c: &Conditions) -> &'static str {
    if c.lock_on_open {
        "locks the screen"
    } else {
        "leaves the screen as it is"
    }
}

fn display_text(c: &Conditions) -> &'static str {
    if c.display {
        "stays on, too"
    } else {
        "left to macOS"
    }
}

fn wait_text(c: &Conditions) -> String {
    match c.power_wait {
        0 => "none".into(),
        s => format!("{} after the power is gone", files::human_secs(s.into())),
    }
}

/// Everything the user chose, as `status` and `set` show it.
fn choice_rows(c: &Conditions, muted: bool) -> String {
    [
        ("stay awake", choice_text(c, muted)),
        ("stops", limits_text(c)),
        ("when opened", lock_text(c).into()),
        ("when closed", heat_text(c)),
        ("display", display_text(c).into()),
        ("power wait", wait_text(c)),
    ]
    .map(|(name, text)| format!("  {name:<14} {text}\n"))
    .concat()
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
            print!("Saved:\n{}", choice_rows(&c, c.off_at.is_some()));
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
        print!("{}", choice_rows(&s.conditions, s.power_muted));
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
            "  display hold   {}",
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
        print_repairs();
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
        print_repairs();
        EXIT_NOT_RUNNING
    }
}

/// What the service can't tell about itself.
fn print_repairs() {
    if files::plist_path().exists() && !files::guard_plist_path().exists() {
        println!("  REPAIR         guard job missing: rerun `sudo lidward install`");
    }
    if let Ok(Some(RunState {
        unclean_exits: n @ 1..,
        ..
    })) = files::load_runstate()
    {
        println!("  unclean stops  {n} (see `lidward logs --grep unclean`)");
    }
}

// ---------- logs ----------

fn logs(
    lines: Option<usize>,
    follow: bool,
    since: Option<String>,
    level: Option<String>,
    grep: Option<String>,
    json: bool,
) -> i32 {
    let lines = lines.unwrap_or(if since.is_some() { usize::MAX } else { 40 });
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
            eprintln!("lidward: level must be info, warn or error");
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
    file: Option<(u64, File)>,
    partial: String,
}

impl Follow {
    fn new(path: PathBuf) -> Self {
        let file = Self::open(&path).and_then(|(ino, mut file)| {
            file.seek(SeekFrom::End(0)).ok()?;
            Some((ino, file))
        });
        Follow {
            path,
            file,
            partial: String::new(),
        }
    }

    fn open(path: &Path) -> Option<(u64, File)> {
        let file = files::open_regular(path).ok()?;
        Some((file.metadata().ok()?.ino(), file))
    }

    fn read(&mut self, mut line: impl FnMut(&str)) {
        let current = fs::metadata(&self.path).map(|m| m.ino()).ok();
        self.rest(&mut line);
        if current.is_some() && current != self.file.as_ref().map(|(ino, _)| *ino) {
            // Rotated: the old segment is read to its end by now.
            self.partial.clear();
            self.file = Self::open(&self.path);
            self.rest(&mut line);
        }
    }

    fn rest(&mut self, line: &mut impl FnMut(&str)) {
        if let Some((_, file)) = &mut self.file {
            let _ = file.read_to_string(&mut self.partial);
        }
        while let Some(end) = self.partial.find('\n') {
            let whole: String = self.partial.drain(..=end).collect();
            line(whole.trim_end());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use clap::CommandFactory;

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
            &["--heat-stop", "55"],
            &["--power-wait", "0", "--display", "off"],
        ] {
            assert!(parse(ok).is_ok(), "{ok:?}");
        }
        for bad in [
            &[][..],
            &["--on-power", "maybe"],
            &["--for", "10s"],
            &["--for", "25h"],
            &["--for", "0"],
            &["--for", "-5m"],
            &["--for", "soon"],
            &["--awake-closed", "maybe"],
            &["--heat-stop", "3"],
            &["--heat-stop", "56"],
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

    #[test]
    fn set_confirms_every_option() {
        for args in [
            ["--for", "1h"],
            ["--for", "off"],
            ["--on-power", "off"],
            ["--awake-closed", "off"],
            ["--display", "off"],
            ["--lock-on-open", "on"],
            ["--heat-stop", "45"],
            ["--power-wait", "0"],
            ["--floor", "30"],
            ["--closed-hours", "8"],
        ] {
            let Cmd::Set(choices) =
                Cli::parse_from([&["lidward", "set"][..], &args].concat()).command
            else {
                panic!("not a choice")
            };
            let before = Conditions::plugged_in();
            let after = choices.apply(before, 100);
            let rows = |c: &Conditions| choice_rows(c, c.off_at.is_some());
            assert_ne!(rows(&before), rows(&after), "{args:?}");
        }
    }

    #[test]
    fn help_names_only_the_words_on_and_off() {
        let mut cli = Cli::command();
        let set = cli.find_subcommand_mut("set").unwrap();
        let help = set.render_long_help().to_string();
        assert_eq!(help.matches("<on|off>").count(), 4);
        assert!(!help.contains("possible values"), "{help}");
    }

    #[test]
    fn following_a_log_misses_nothing_when_it_rotates() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("log");
        let add = |text: &str| {
            let mut file = fs::OpenOptions::new()
                .create(true)
                .append(true)
                .open(&path)
                .unwrap();
            io::Write::write_all(&mut file, text.as_bytes()).unwrap();
        };
        add("before\n");
        let mut log = Follow::new(path.clone());
        let mut seen = Vec::new();
        let mut read = |log: &mut Follow| log.read(|line| seen.push(line.to_owned()));
        add("one\ntw");
        read(&mut log);
        add("o\nlast\n");
        fs::rename(&path, dir.path().join("old")).unwrap();
        read(&mut log);
        add("first\n");
        read(&mut log);
        add("second\n");
        read(&mut log);
        assert_eq!(seen, ["one", "two", "last", "first", "second"]);
    }

    /// Every phase line `lidward status` prints, including the ones that flag
    /// a mismatch between the decision and what powerd reports.
    #[test]
    fn status_lines() {
        use std::fmt::Write as _;
        let mut out = String::new();
        let phases = [
            "holding",
            "released",
            "battery-low",
            "thermal",
            "closed-limit",
            "unknown-power",
        ];
        for phase in phases {
            let hold = phase == "holding";
            for actual in [Some(hold), Some(!hold), None] {
                let s = Status {
                    phase: phase.into(),
                    reason: Some("ac".into()),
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
        let clearing = Status {
            phase: "released".into(),
            sleep_disabled: Some(true),
            pending_sleep_disabled: Some(false),
            ..Status::default()
        };
        let _ = writeln!(out, "released, clearing: {}", phase_text(&clearing));
        let lingering = Status {
            phase: "holding".into(),
            reason: Some("ac".into()),
            grace_remaining_s: Some(12),
            sleep_disabled: Some(true),
            ..Status::default()
        };
        let _ = writeln!(out, "lingering: {}", phase_text(&lingering));
        let blind = Status {
            phase: "unknown-power".into(),
            ..clearing.clone()
        };
        let _ = writeln!(out, "no power reading, clearing: {}", phase_text(&blind));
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
                display: false,
                power_wait: 0,
                ..plugged
            },
        ] {
            let _ = write!(out, "chosen:\n{}", choice_rows(&c, false));
        }
        let _ = write!(out, "turned off:\n{}", choice_rows(&plugged, true));
        insta::assert_snapshot!(out);
    }
}
