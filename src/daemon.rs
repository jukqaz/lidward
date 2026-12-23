//! The `LaunchDaemon` loop: read the machine, decide (state.rs), act, report,
//! and log enough context to reconstruct any incident later.

use crate::conditions::{Conditions, Heat, Reason};
use crate::files::{self, Owner, Protection, RunState, Status};
use crate::logging::{self, Limits, Throttle};
use crate::macos::{self, DisplayAssertion, Readings};
use crate::state::{self, Action, Battery, Event, Inputs, Memory, Phase, Power};
use serde_json::{Map, Value};
use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Duration;
use tracing::{error, info, warn};

const TICK_MS: u64 = 1_000;
const VERIFY_WRITE_MS: u64 = 50;
/// How often to look for an opening lid while the screen must lock then.
const LID_WATCH_MS: u64 = 200;
const STATUS_REFRESH_MS: u64 = 10_000;
const RECENT_EVENTS: usize = 20;
const SNAPSHOT_MS: u64 = 15 * 60_000;
const WATCHDOG_STALL_MS: u64 = 30_000;
/// Thermal pressure "trapping" or worse: the system is throttling hard. Level
/// 2 ("heavy") shows up under ordinary load (`ProcessInfo` reports `fair`).
pub const HOT_LEVEL: u64 = 3;
/// Losing this much of the closed-lid total in a crash is acceptable.
const CLOSED_CHECKPOINT_MS: u64 = 60_000;
const RECOVERY_MS: u64 = 5 * TICK_MS;
const CHECKPOINT_MS: u64 = 5 * TICK_MS;
/// At normal charge levels, ignore small fluctuations in current.
const DISCHARGE_MA: i64 = -150;
const DISCHARGE_SUSTAIN_MS: u64 = 30_000;
/// Report sleeps and wall-clock steps larger than this.
const GAP_REPORT_MS: u64 = 5_000;
/// How long the last readable choice stands in for a file that can't be read.
const UNREADABLE_MS: u64 = 3_000;
/// How long a sleep request waits for a just-cleared `SleepDisabled` to
/// reach the kernel.
const SLEEP_ALLOWED_WAIT: Duration = Duration::from_secs(3);
const ERROR_WINDOW_MS: u64 = 60_000;
const STDERR_MAX_BYTES: u64 = 1024 * 1024;

static LAST_TICK: AtomicU64 = AtomicU64::new(0);

/// Dry-run inputs that can change while the loop runs, so scenario tests can
/// close the lid, pull the cable or drain the battery on a Mac nobody
/// touches. `<run dir>/simulate` holds the lasting state, for example
/// `power=battery lid=closed battery=15 thermal=3`;
/// `<run dir>/simulate-once` is read once and deleted: `sd=0` (another tool
/// clears the flag) or `slept` (the Mac just woke from sleep).
#[derive(Default)]
struct Sim {
    power: Option<Power>,
    lid_closed: Option<bool>,
    battery: Option<u8>,
    thermal: Option<u64>,
    amperage: Option<i64>,
    sd: Option<bool>,
    slept: bool,
}

impl Sim {
    fn read() -> Sim {
        let mut sim = Sim::default();
        let lasting =
            std::fs::read_to_string(files::run_dir().join("simulate")).unwrap_or_default();
        let once_path = files::run_dir().join("simulate-once");
        let once = std::fs::read_to_string(&once_path).unwrap_or_default();
        if !once.is_empty() {
            let _ = std::fs::remove_file(&once_path);
        }
        for token in lasting.split_whitespace().chain(once.split_whitespace()) {
            let (k, v) = token.split_once('=').unwrap_or((token, ""));
            match (k, v) {
                ("power", "ac") => sim.power = Some(Power::Ac),
                ("power", "battery") => sim.power = Some(Power::Battery),
                ("power", "unknown") => sim.power = Some(Power::Unknown),
                ("lid", "closed") => sim.lid_closed = Some(true),
                ("lid", "open") => sim.lid_closed = Some(false),
                ("battery", n) => sim.battery = n.parse().ok(),
                ("amperage", n) => sim.amperage = n.parse().ok(),
                ("thermal", n) => sim.thermal = n.parse().ok(),
                ("sd", "0") => sim.sd = Some(false),
                ("sd", "1") => sim.sd = Some(true),
                ("slept", _) => sim.slept = true,
                _ => {}
            }
        }
        // A field scenario supplies its own power source. Do not let the
        // host's battery, display or heat decide its outcome.
        if sim.power.is_some() {
            sim.battery.get_or_insert(80);
            sim.thermal.get_or_insert(0);
        }
        sim
    }
}

/// Pause entry across brief dropouts or an isolated contrary reading.
/// Recovery requires continuous positive evidence, even across a restart.
#[derive(Default)]
struct Debounce {
    since: Option<u64>,
    paused: Option<(u64, u64)>,
    active: bool,
}

impl Debounce {
    fn update(&mut self, sample: Option<bool>, now: u64, need_ms: u64, slept: bool) -> bool {
        if slept || (self.active && sample != Some(false)) {
            self.since = None;
            self.paused = None;
        }
        if !self.active && self.since.is_some() && sample != Some(true) {
            let (start, grace) = self.paused.get_or_insert((now, 5 * TICK_MS));
            if sample == Some(false) {
                *grace = 2 * TICK_MS;
            }
            if now.saturating_sub(*start) < *grace {
                return false;
            }
            self.since = None;
        }
        if let Some((start, grace)) = self.paused.take() {
            let gap = now.saturating_sub(start);
            self.since = self
                .since
                .filter(|_| gap <= grace)
                .map(|t| t.saturating_add(gap));
        }
        if sample == Some(!self.active) {
            let since = *self.since.get_or_insert(now);
            let threshold = if self.active { RECOVERY_MS } else { need_ms };
            if now.saturating_sub(since) >= threshold {
                self.active = !self.active;
                self.since = None;
            }
        }
        self.active
    }

    fn elapsed(&self, now: u64) -> u64 {
        if self.active {
            return 0;
        }
        self.since
            .map_or(0, |t| self.paused.map_or(now, |p| p.0).saturating_sub(t))
    }

    fn resume(&mut self, active: bool, elapsed: u64, now: u64) {
        if active {
            *self = Self {
                active: true,
                ..Self::default()
            };
        } else if !self.active && elapsed > 0 {
            self.since = Some(now.saturating_sub(elapsed));
        }
    }
}

/// What the user chose for this heat, once it has lasted long enough.
#[derive(Default)]
struct Thermal {
    heat: Debounce,
    notice: Debounce,
}

impl Thermal {
    fn update(
        &mut self,
        power: Power,
        lid: Option<bool>,
        level: Option<u64>,
        chosen: &Conditions,
        now: u64,
        slept: bool,
    ) -> Heat {
        let wanted = match lid {
            Some(false) => Some(Heat::None),
            Some(true) => level.map(|t| chosen.heat(t, power)),
            None => None,
        };
        let wait = u64::from(chosen.heat_after_s) * 1000;
        let lasting = |signal: &mut Debounce, least: Heat| {
            signal.update(wanted.map(|h| h >= least), now, wait, slept)
        };
        let notice = lasting(&mut self.notice, Heat::Notify);
        if lasting(&mut self.heat, Heat::Stop) {
            Heat::Stop
        } else if notice {
            Heat::Notify
        } else {
            Heat::None
        }
    }
}

#[derive(Default)]
struct Drain {
    signal: Debounce,
    baseline: Option<u8>,
}

/// At low charge, persistent negative current outranks a stale charging
/// bit. Without current, require a measured drop before starting the timer.
fn discharging(
    drain: &mut Drain,
    power: Power,
    bat: macos::BatteryInfo,
    floor: u8,
    low: bool,
    now: u64,
    slept: bool,
) -> bool {
    if power == Power::Battery {
        *drain = Drain::default();
        return true;
    }
    if low && !drain.signal.active {
        drain.signal.resume(true, 0, now);
    }
    if slept || bat.amperage_ma.is_some() || bat.charging == Some(true) {
        drain.baseline = None;
    }
    let below = bat.percent.is_some_and(|p| p < floor);
    let sample = match bat.amperage_ma {
        Some(a) if a < 0 && (low || below) => Some(true),
        _ if power == Power::Unknown => None,
        _ if bat.charging == Some(true) => Some(false),
        Some(a) => Some(a <= DISCHARGE_MA),
        None => bat.percent.and_then(|p| {
            let peak = drain.baseline.get_or_insert(p);
            *peak = (*peak).max(p);
            (below && p < *peak).then_some(true)
        }),
    };
    let active = drain
        .signal
        .update(sample, now, DISCHARGE_SUSTAIN_MS, slept);
    active && (low || sample == Some(true))
}

impl Protection {
    fn restore(self, mem: &mut Memory, heat: &mut Thermal, drain: &mut Drain, now: u64, up: u64) {
        // Use continuous time for freshness, awake time for sampling. Neither
        // the service outage nor a system sleep contributes to entry.
        let fresh = now
            .checked_sub(self.sampled_ms)
            .is_some_and(|age| age <= 2 * CHECKPOINT_MS);
        if fresh && self.drain_ms > 0 {
            drain.baseline = self.drain_baseline;
        }
        mem.low |= self.low;
        mem.hot |= self.hot;
        mem.closed_ms = mem.closed_ms.max(self.closed_ms);
        mem.closed_awake |= self.closed_awake;
        mem.power_muted |= self.power_muted;
        // A change since then happened while nobody was looking.
        mem.off_at = self.off_at.or(mem.off_at);
        if let Some(reason) = self.held {
            // Also so that the end of this hold lets a closed Mac sleep.
            mem.holding = true;
            mem.reason = Some(reason);
            mem.linger_ms = self.linger_ms;
            mem.linger_at = (self.linger_ms > 0).then_some(now);
        }
        heat.heat
            .resume(mem.hot, if fresh { self.heat_ms } else { 0 }, up);
        drain
            .signal
            .resume(mem.low, if fresh { self.drain_ms } else { 0 }, up);
    }

    fn checkpoint(&mut self, next: Self, stopping: bool) -> bool {
        let pending = next.heat_ms != 0 || next.drain_ms != 0;
        let close = |a: u64, b: u64| {
            a == b || (!stopping && a != 0 && b != 0 && a.abs_diff(b) < CLOSED_CHECKPOINT_MS)
        };
        if self.hot == next.hot
            && self.low == next.low
            && self.closed_awake == next.closed_awake
            && self.power_muted == next.power_muted
            && self.off_at == next.off_at
            && self.held == next.held
            && close(self.closed_ms, next.closed_ms)
            && close(self.linger_ms, next.linger_ms)
            && (self.heat_ms == 0) == (next.heat_ms == 0)
            && (self.drain_ms == 0) == (next.drain_ms == 0)
            && (next.drain_ms == 0 || self.drain_baseline == next.drain_baseline)
            && (!pending
                || (!stopping && next.sampled_ms.saturating_sub(self.sampled_ms) < CHECKPOINT_MS))
        {
            return false;
        }
        *self = next;
        true
    }
}

/// A read that fails once is no new choice. Letting go for a moment would put
/// a closed Mac to sleep.
#[derive(Default)]
struct LastGood(Option<(Conditions, u64)>);

impl LastGood {
    fn or(&mut self, read: Result<Conditions, String>, now: u64) -> Result<Conditions, String> {
        match (read, self.0) {
            (Ok(c), _) => {
                self.0 = Some((c, now));
                Ok(c)
            }
            (Err(_), Some((c, at))) if now.saturating_sub(at) < UNREADABLE_MS => Ok(c),
            (Err(e), _) => Err(e),
        }
    }
}

/// An adapter edge can precede powerd's answer. Retry a disagreement on
/// the next tick without treating the adapter alone as a power source.
#[derive(Default)]
struct PowerProbe {
    last_external: Option<bool>,
    retry: bool,
}

impl PowerProbe {
    fn read(
        &mut self,
        external: Option<bool>,
        slept: bool,
        source: impl FnOnce(bool) -> Power,
    ) -> Power {
        let changed = external.is_some_and(|now| self.last_external.replace(now) != Some(now));
        let power = source(slept || changed || self.retry);
        self.retry = matches!(
            (power, external),
            (Power::Ac, Some(false)) | (Power::Battery, Some(true))
        );
        power
    }
}

/// Only substitute battery power when two independent battery properties agree.
pub(crate) fn confirm_power(source: Power, bat: macos::BatteryInfo) -> Power {
    if source == Power::Unknown
        && bat.external == Some(false)
        && bat.charging != Some(true)
        && bat.amperage_ma.is_some_and(|a| a < 0)
    {
        Power::Battery
    } else {
        source
    }
}

/// Context attached to every event line.
struct Ctx {
    phase: &'static str,
    power: &'static str,
    lid: &'static str,
    sd: &'static str,
    pct: i64,
    reason: &'static str,
}

pub(crate) fn yes_no(v: Option<bool>, yes: &'static str, no: &'static str) -> &'static str {
    match v {
        Some(true) => yes,
        Some(false) => no,
        None => "unknown",
    }
}

#[derive(Clone, Copy)]
enum Lv {
    Info,
    Warn,
}

fn emit(lv: Lv, event: &str, msg: &str, c: &Ctx) {
    match lv {
        Lv::Info => {
            info!(event, phase = c.phase, power = c.power, lid = c.lid, sd = c.sd, pct = c.pct, reason = %c.reason, "{msg}");
        }
        Lv::Warn => {
            warn!(event, phase = c.phase, power = c.power, lid = c.lid, sd = c.sd, pct = c.pct, reason = %c.reason, "{msg}");
        }
    }
}

fn describe(event: &Event, wanted: &Conditions) -> (Lv, &'static str, String) {
    match event {
        Event::PowerChanged(p) => (Lv::Info, "power", format!("power: {}", p.label())),
        Event::Lingering => (
            Lv::Info,
            "linger",
            format!(
                "the conditions ended: staying awake for up to {} more",
                files::human_secs(wanted.linger_s.into())
            ),
        ),
        Event::LidOpened => (
            Lv::Info,
            "lid_opened",
            "the lid opened on a Mac that stayed awake: locking the screen".into(),
        ),
        Event::Holding(why) => (
            Lv::Info,
            "holding",
            format!("holding ({}) requested", why.label()),
        ),
        Event::Conflict => (
            Lv::Warn,
            "conflict",
            "SleepDisabled changed from 1 to 0 while holding; requesting 1 again".into(),
        ),
        Event::RateLimited => (
            Lv::Warn,
            "rate_limited",
            "SleepDisabled write limit reached; backing off. Run `lidward doctor`".into(),
        ),
        Event::Released => (Lv::Info, "released", "released SleepDisabled".into()),
        Event::SleepRequested => (
            Lv::Info,
            "sleep",
            "lid is closed: asked macOS to sleep".into(),
        ),
        Event::SleepRetried(n) => (
            Lv::Warn,
            "sleep",
            format!(
                "still awake with the lid closed: asked to sleep again ({n}/{})",
                state::BAG_MAX_REQUESTS
            ),
        ),
        Event::BatteryLow(p) => (
            Lv::Warn,
            "battery_low",
            format!(
                "battery {} below the {}% floor while discharging: releasing so the Mac can sleep",
                p.map_or_else(|| "unreadable".into(), |p| format!("{p}%")),
                wanted.battery_floor
            ),
        ),
        Event::BatteryRecovered => (Lv::Info, "battery_low", "battery is safe again".into()),
        Event::ThermalStop => (
            Lv::Warn,
            "thermal",
            format!(
                "too hot for {} s with the lid closed: releasing so the Mac can sleep",
                wanted.heat_after_s
            ),
        ),
        Event::ThermalCleared => (Lv::Info, "thermal", "thermal stop cleared".into()),
        Event::ClosedLimit => (
            Lv::Warn,
            "closed_limit",
            format!(
                "awake on battery with the lid closed for {} h: releasing so the Mac can sleep",
                wanted.closed_hours
            ),
        ),
        Event::EndCancelled(why) => (
            Lv::Info,
            "end_cancelled",
            format!("release follow-up cancelled: {why}"),
        ),
    }
}

/// Keep launchd's stderr file from growing without bound.
fn trim_stderr_log() {
    let path = files::stderr_log_path();
    if std::fs::metadata(&path).is_ok_and(|m| m.len() > STDERR_MAX_BYTES) {
        let _ = std::fs::rename(&path, path.with_extension("log.1"));
    }
}

fn start_watchdog(stop: Arc<AtomicBool>) {
    let _ = std::thread::Builder::new()
        .name("watchdog".into())
        .spawn(move || loop {
            std::thread::sleep(Duration::from_secs(5));
            if stop.load(Ordering::Relaxed) {
                return;
            }
            let last = LAST_TICK.load(Ordering::Relaxed);
            // Normal system sleep must never look like a stalled daemon.
            let now = macos::uptime_ms();
            if last != 0 && now.saturating_sub(last) > WATCHDOG_STALL_MS {
                let stalled = now - last;
                error!(
                    event = "watchdog",
                    stalled_ms = stalled,
                    "the daemon loop stalled; exiting so launchd restarts it"
                );
                eprintln!("lidward: loop stalled for {stalled} ms, exiting");
                // SleepDisabled stays as it is; the display assertion goes with the process.
                std::process::exit(70);
            }
        });
}

// Record responsibility before the first write so a crash cannot strand a
// new hold. A storage failure must never prevent releasing an existing one.
fn sync_owner(
    owner: &mut Owner,
    mem: &mut Memory,
    step: &mut state::Step,
    wall: i64,
    save: impl FnOnce(&Owner) -> std::io::Result<()>,
) -> std::io::Result<()> {
    let releasing = mem.releasing();
    if mem.owned == owner.owned && releasing == owner.releasing {
        return Ok(());
    }
    let next = Owner {
        owned: mem.owned,
        releasing,
        changed_at: wall,
        boot_id: owner.boot_id.clone(),
    };
    if let Err(e) = save(&next) {
        if !owner.owned && mem.owned {
            step.actions
                .retain(|a| *a != Action::SetSleepDisabled(true));
            mem.owned = false;
            mem.pending = None;
        }
        return Err(e);
    }
    *owner = next;
    Ok(())
}

#[expect(
    clippy::too_many_lines,
    reason = "the main loop keeps every recovery step in the order it runs"
)]
pub fn run(dry_run: bool) -> i32 {
    // Only isolated dry runs should inherit their own recovery history.
    let record_run = !dry_run || files::root_overridden();
    if !record_run {
        std::env::set_var("LIDWARD_ROOT", "/tmp/lidward-dry-run");
    }
    if !dry_run && !nix::unistd::geteuid().is_root() {
        eprintln!("lidward: the daemon runs as root under launchd. Install it with `sudo lidward install`.");
        return 1;
    }
    for dir in [files::support_dir(), files::log_dir()] {
        let _ = std::fs::create_dir_all(dir);
    }

    // One daemon at a time: two would fight over the same flag.
    let _lock = match files::daemon_lock() {
        Ok(lock) => lock,
        Err(e) => {
            eprintln!("lidward: another daemon or guard holds the lock, or lock failed: {e}");
            return 1;
        }
    };

    trim_stderr_log();
    if let Err(e) = logging::init(&files::log_dir(), Limits::default(), dry_run) {
        eprintln!("lidward: logging unavailable, continuing without it: {e}");
    }
    logging::install_panic_hook();

    let shutdown = Arc::new(AtomicBool::new(false));
    let signals = [signal_hook::consts::SIGTERM, signal_hook::consts::SIGINT];
    for sig in signals {
        let _ = signal_hook::flag::register(sig, Arc::clone(&shutdown));
    }
    let wake = macos::Wake::new(&signals);

    let started_at = files::now_s();
    let mut runstate = RunState {
        pid: std::process::id(),
        version: env!("CARGO_PKG_VERSION").into(),
        started_at,
        ..RunState::default()
    };

    let mut record_dirty = false;

    // Keep unreadable ownership distinct from "no file" until a valid read.
    let mut owner = Owner::default();
    let mut owner_loaded = false;
    let mut saw_clear = files::reported_clear();

    info!(
        event = "start",
        version = env!("CARGO_PKG_VERSION"),
        pid = std::process::id(),
        macos = %macos::os_version(),
        model = %macos::model(),
        dry_run = dry_run,
        "started"
    );
    LAST_TICK.store(macos::uptime_ms(), Ordering::Relaxed);
    start_watchdog(Arc::clone(&shutdown));

    let mut mem = Memory::default();
    let mut assertion = DisplayAssertion::new();
    let mut next_display_check = 0;
    let mut throttle = Throttle::new(ERROR_WINDOW_MS);
    let mut errors_total = 0u64;
    let mut last_error: Option<(String, i64)> = None;
    let mut recent: VecDeque<String> = VecDeque::new();
    let mut last_status: Option<Status> = None;
    let mut last_status_write = 0u64;
    let mut readings = Readings::default();
    let mut last_snapshot = 0u64;
    let mut prev_clocks: Option<(u64, u64, i64)> = None;
    let mut supply = PowerProbe::default();
    let mut discharge = Drain::default();
    let mut heat = Thermal::default();
    let mut conditions: Result<Conditions, String> = Ok(Conditions::default());
    let mut last_good = LastGood::default();
    let mut last_phase = Phase::UnknownPower;
    let mut last_notice = false;
    let mut dry_display = false;
    // A dry run keeps its own SleepDisabled, so scenarios don't depend on
    // what the installed daemon holds.
    let mut dry_sd = Some(false);
    // (monotonic ms, wall s) of the last conflict.
    let mut conflict_wall: Option<(u64, i64)> = None;

    loop {
        let now = macos::monotonic_ms();
        let up = macos::uptime_ms();
        let wall = files::now_s();
        LAST_TICK.store(up, Ordering::Relaxed);

        // ---- sleeps and clock steps ----
        let mut slept = false;
        if let Some((pm, pu, pw)) = prev_clocks {
            let dm = now.saturating_sub(pm);
            let du = up.saturating_sub(pu);
            if dm.saturating_sub(du) > GAP_REPORT_MS {
                slept = true;
                info!(
                    event = "system_sleep",
                    slept_s = (dm - du) / 1000,
                    "the Mac was asleep"
                );
            }
            let dw = (wall - pw) * 1000;
            if (dw - dm.cast_signed()).unsigned_abs() > GAP_REPORT_MS {
                warn!(
                    event = "clock_jump",
                    delta_s = (dw - dm.cast_signed()) / 1000,
                    "the wall clock changed"
                );
            }
        }
        prev_clocks = Some((now, up, wall));

        // ---- what the user asked for ----
        let loaded = last_good.or(Conditions::load(), now);
        // The app renews `met_until` every minute. That is no news.
        let news = |c: &Result<Conditions, String>| {
            c.clone().map(|c| Conditions {
                met_until: None,
                ..c
            })
        };
        if news(&loaded) != news(&conditions) {
            match &loaded {
                Ok(c) => info!(event = "conditions", chosen = ?c, "conditions changed"),
                Err(e) => {
                    warn!(event = "settings_invalid", error = %e, "conditions unreadable; staying awake on external power only");
                }
            }
        }
        conditions = loaded;
        let wanted = conditions.clone().unwrap_or_else(|_| Conditions {
            // Reading the file again later must not repeat an old request.
            off_at: mem.off_at.filter(|t| *t != 0),
            ..Conditions::unreadable()
        });
        let floor = wanted.battery_floor;

        // ---- read the machine ----
        let sim = if dry_run { Sim::read() } else { Sim::default() };
        let slept = slept || sim.slept;
        let bat = if sim.power.is_some() {
            macos::BatteryInfo {
                percent: sim.battery,
                amperage_ma: sim.amperage,
                ..macos::BatteryInfo::default()
            }
        } else {
            macos::battery()
        };
        let power = sim
            .power
            .unwrap_or_else(|| supply.read(bat.external, slept, macos::power_source));
        let power = confirm_power(power, bat);
        let lid = sim.lid_closed.or_else(macos::lid_closed);
        let clamshell = if sim.power.is_some() {
            Some(true)
        } else {
            macos::clamshell_causes_sleep()
        };
        if sim.sd.is_some() {
            dry_sd = sim.sd;
        }
        let sd = if dry_run {
            dry_sd
        } else {
            macos::sleep_disabled()
        };
        if record_run && runstate.boot_id.is_empty() {
            let boot = macos::boot_id();
            match files::load_runstate() {
                Ok(previous) if !boot.is_empty() => {
                    if let Some(p) = previous.as_ref().filter(|p| !p.clean_exit) {
                        warn!(event = "unclean_exit", prev_pid = p.pid, prev_version = %p.version,
                            prev_started = %files::local_time(p.started_at), same_boot = p.same_boot(&boot),
                            "the previous daemon did not stop cleanly");
                    }
                    runstate.resume(boot, previous);
                    runstate
                        .protection
                        .restore(&mut mem, &mut heat, &mut discharge, now, up);
                    record_dirty = true;
                }
                _ if throttle.check("runstate", now).is_some() => {
                    warn!(
                        event = "io",
                        "boot or recovery record unavailable; retrying"
                    );
                }
                _ => {}
            }
        }
        if !owner_loaded {
            // A later 1 cannot belong to a daemon that already released it.
            saw_clear |= sd == Some(false);
            match files::load_owner() {
                Ok(mut saved) => {
                    saved.boot_id.clone_from(&runstate.boot_id);
                    mem.owned = saved.owned && !saw_clear;
                    mem.pending = (mem.owned && saved.releasing).then_some(false);
                    owner = saved;
                    owner_loaded = true;
                    if throttle.clear("owner_read").is_some() {
                        info!(
                            event = "recovered",
                            action = "owner_read",
                            "ownership readable again"
                        );
                    }
                }
                Err(e) => {
                    if throttle.check("owner_read", now).is_some() {
                        errors_total += 1;
                        last_error = Some((format!("ownership unreadable: {e}"), wall));
                        error!(event = "io", error = %e, "can't read ownership; flag unchanged; retrying");
                    }
                }
            }
        }
        let pct = sim.battery.or(bat.percent);
        let discharging = discharging(&mut discharge, power, bat, floor, mem.low, up, slept);
        let thermal = sim.thermal.or_else(macos::thermal_pressure);
        let heat_now = heat.update(power, lid, thermal, &wanted, up, slept);
        let hot = heat_now == Heat::Stop;
        let reasons = mem.mute(wanted.reasons(wall), power);
        let inputs = Inputs {
            now_ms: now,
            power,
            lid_closed: lid,
            clamshell_sleeps: clamshell,
            sleep_disabled: owner_loaded.then_some(sd).flatten(),
            battery: Battery {
                percent: pct,
                discharging,
            },
            battery_floor: floor,
            closed_hours: wanted.closed_hours,
            reasons,
            display: wanted.display,
            lock_on_open: wanted.lock_on_open,
            lock_after_ms: u64::from(wanted.lock_after_s) * 1000,
            hot,
            slept,
        };

        let stopping = shutdown.load(Ordering::Relaxed);
        let low = mem.battery_stop(&inputs);
        if !runstate.boot_id.is_empty() {
            record_dirty |= runstate.protection.checkpoint(
                Protection {
                    hot,
                    low,
                    heat_ms: heat.heat.elapsed(up),
                    drain_ms: if pct.is_none_or(|p| p < floor) {
                        discharge.signal.elapsed(up)
                    } else {
                        0
                    },
                    drain_baseline: discharge.baseline,
                    sampled_ms: now,
                    closed_ms: mem.closed_ms,
                    closed_awake: mem.closed_awake,
                    power_muted: mem.power_muted,
                    off_at: mem.off_at,
                    held: mem.reason.filter(|_| mem.holding),
                    linger_ms: mem.linger_at.map_or(0, |_| mem.linger_ms.max(1)),
                },
                stopping,
            );
        }
        if record_dirty && !stopping {
            // Retry a failed write without counting the same previous exit again.
            match files::save_runstate(&runstate) {
                Ok(()) => record_dirty = false,
                Err(e) if throttle.check("runstate", now).is_some() => {
                    error!(event = "io", error = %e, "could not record protection; retrying");
                }
                Err(_) => {}
            }
        }

        // ---- stop ----
        if stopping {
            // Preserve a real hold across upgrades. An unconfirmed clear
            // remains ours so the next daemon or guard can finish the job.
            owner.owned = mem.owned;
            owner.releasing = releases_on_stop(&mem, &inputs, last_phase);
            owner.changed_at = files::now_s();
            if !dry_run && owner_loaded {
                if owner.releasing {
                    if let Err(e) = finish_release(&mut owner, mem.pending == Some(true)) {
                        error!(event = "action_failed", error = %e, "release on stop failed");
                    }
                }
                if let Err(e) = files::save_owner(&owner) {
                    error!(event = "io", error = %e, "can't save ownership on stop");
                }
            }
            if !runstate.boot_id.is_empty() {
                runstate.clean_exit = true;
                runstate.stopped_at = Some(files::now_s());
                if let Err(e) = files::save_runstate(&runstate) {
                    error!(event = "io", error = %e, "could not record protection on stop");
                }
            }
            let _ = assertion.set(false);
            info!(
                event = "stop",
                owned = owner.owned,
                power = power.label(),
                phase = last_phase.label(),
                "stopping; SleepDisabled {}",
                if owner.owned {
                    "left as it is"
                } else {
                    "not held"
                }
            );
            break;
        }

        // ---- decide and act ----
        let pending = mem.pending;
        let mut step = state::step(&mut mem, &inputs);
        if !dry_run && owner_loaded {
            if let Err(e) = sync_owner(&mut owner, &mut mem, &mut step, wall, files::save_owner) {
                if throttle.check("owner_file", now).is_some() {
                    errors_total += 1;
                    last_error = Some((format!("can't save ownership: {e}"), wall));
                    error!(event = "io", error = %e, "can't save ownership");
                }
            }
        }
        step.recheck_sleep(&mut mem, || {
            let (supply, lid_now, policy, disabled) = if dry_run {
                (power, lid, clamshell, sd)
            } else {
                let mut p = macos::power_source(true);
                if p == Power::Unknown {
                    p = confirm_power(p, macos::battery());
                }
                (
                    p,
                    macos::lid_closed(),
                    macos::clamshell_causes_sleep(),
                    macos::sleep_disabled(),
                )
            };
            inputs.still_allows_sleep(supply, lid_now, policy, disabled)
        });
        if let Some(target) = pending.filter(|v| sd == Some(*v)) {
            if let Some(n) = throttle.clear("pmset_disablesleep") {
                info!(
                    event = "recovered",
                    action = "pmset_disablesleep",
                    target,
                    suppressed = n,
                    "SleepDisabled confirmed"
                );
            }
        }
        let held = mem.reason.filter(|_| mem.holding);
        let ctx = Ctx {
            phase: step.phase.label(),
            power: power.label(),
            lid: yes_no(lid, "closed", "open"),
            sd: yes_no(sd, "1", "0"),
            pct: pct.map_or(-1, i64::from),
            reason: held.map_or("-", Reason::label),
        };
        for event in &step.events {
            let (lv, name, msg) = describe(event, &wanted);
            emit(lv, name, &msg, &ctx);
            recent.push_back(format!("{} {}", files::local_time(files::now_s()), msg));
            while recent.len() > RECENT_EVENTS {
                recent.pop_front();
            }
        }
        let heat_notice = heat_now == Heat::Notify && mem.holding;
        if heat_notice != last_notice {
            last_notice = heat_notice;
            info!(
                event = "heat",
                notice = heat_notice,
                thermal,
                "{}",
                if heat_notice {
                    "getting hot with the lid closed"
                } else {
                    "the heat notice ended"
                }
            );
        }
        let mut wrote_flag = false;
        let mut rejected = false;
        for action in &step.actions {
            let key = match action {
                Action::SetSleepDisabled(_) => "pmset_disablesleep",
                Action::SleepNow => "pmset_sleepnow",
                Action::LockScreen => "pmset_displaysleepnow",
                Action::PromoteWake => "caffeinate_promote",
            };
            if let Action::SetSleepDisabled(on) = action {
                wrote_flag = true;
                if pending == Some(*on) && sd != pending {
                    if let Some(suppressed) = throttle.check(key, now) {
                        warn!(
                            event = "flag_retry",
                            target = on,
                            sd = ctx.sd,
                            suppressed,
                            "SleepDisabled unconfirmed; retrying"
                        );
                    }
                }
            }
            if dry_run {
                if let Action::SetSleepDisabled(on) = action {
                    dry_sd = Some(*on);
                }
                if *action == Action::LockScreen {
                    mem.lock_tries = 0;
                }
                info!(event = "action", action = key, detail = ?action, "[dry-run] would run");
                continue;
            }
            if *action == Action::PromoteWake {
                info!(
                    event = "action",
                    action = key,
                    "power is back: waking the Mac fully for 30 s so the network reconnects"
                );
            }
            let result = match action {
                Action::SetSleepDisabled(on) => macos::set_sleep_disabled(*on),
                Action::SleepNow => macos::sleep_now(),
                Action::LockScreen => macos::lock_screen(),
                Action::PromoteWake => macos::promote_wake(state::PROMOTE_SECONDS),
            };
            match result {
                // A command exit alone doesn't confirm the kernel value.
                Ok(()) if matches!(action, Action::SetSleepDisabled(_)) => {}
                Ok(()) => {
                    if *action == Action::LockScreen {
                        mem.lock_tries = 0;
                    }
                    if let Some(n) = throttle.clear(key) {
                        info!(
                            event = "recovered",
                            action = key,
                            suppressed = n,
                            "{key} works again"
                        );
                    }
                }
                Err(e) => {
                    if *action == Action::PromoteWake {
                        mem.last_promotion_at = None;
                    }
                    if *action == Action::LockScreen {
                        mem.lock_tries -= 1;
                    }
                    if let Action::SetSleepDisabled(on) = action {
                        // A timeout can still apply. Roll back only a failure
                        // to start or a rejected command with contrary readback.
                        rejected = match e {
                            macos::CmdError::Spawn { .. } => true,
                            macos::CmdError::Failed { .. } => macos::sleep_disabled() == Some(!on),
                            macos::CmdError::Timeout { .. } | macos::CmdError::NotLocked => false,
                        };
                    }
                    errors_total += 1;
                    last_error = Some((e.to_string(), files::now_s()));
                    if let Some(suppressed) = throttle.check(key, now) {
                        error!(event = "action_failed", action = key, error = %e, suppressed, phase = ctx.phase, power = ctx.power, "action failed");
                    }
                }
            }
        }
        if rejected {
            mem.flag_rejected(pending, sd);
            if let Err(e) = sync_owner(&mut owner, &mut mem, &mut step, wall, files::save_owner) {
                error!(event = "io", error = %e, "could not roll back ownership; retrying");
            }
        }
        if let Some(want) = step.display_hold {
            let mut verified = false;
            if !dry_run && assertion.held() && (slept || now >= next_display_check) {
                next_display_check = now + STATUS_REFRESH_MS;
                let active = macos::display_active(runstate.pid);
                verified = active.is_some();
                if assertion.forget_if_lost(active) && want {
                    warn!(
                        event = "display_lost",
                        "display assertion disappeared; restoring"
                    );
                } else if active.is_none() && throttle.check("display_check", now).is_some() {
                    warn!(
                        event = "display_check",
                        "cannot verify display assertion; keeping its ID"
                    );
                }
            }
            let held = if dry_run {
                dry_display
            } else {
                assertion.held()
            };
            if want != held {
                if dry_run {
                    dry_display = want;
                    info!(
                        event = "display_hold",
                        held = want,
                        "[dry-run] would {} the display assertion",
                        if want { "take" } else { "release" }
                    );
                } else {
                    match assertion.set(want) {
                        Ok(()) => {
                            verified = true;
                            next_display_check = now + STATUS_REFRESH_MS;
                            info!(
                                event = "display_hold",
                                held = want,
                                lid = ctx.lid,
                                "{}",
                                if want {
                                    "holding the display awake so the screen doesn't lock"
                                } else {
                                    "released the display assertion"
                                }
                            );
                        }
                        Err(e) => {
                            // A failed release may already have taken effect.
                            next_display_check = 0;
                            errors_total += 1;
                            last_error = Some((e.clone(), files::now_s()));
                            if throttle.check("display_assertion", now).is_some() {
                                error!(event = "action_failed", action = "display_assertion", error = %e, "display assertion failed");
                            }
                        }
                    }
                }
            }
            if verified && assertion.held() == want {
                if let Some(n) = throttle.clear("display_assertion") {
                    info!(
                        event = "recovered",
                        action = "display_assertion",
                        held = want,
                        suppressed = n,
                        "display assertion matches policy"
                    );
                }
            }
        }
        last_phase = step.phase;

        // ---- report ----
        // Convert the conflict time to wall time once; recomputing it every
        // tick would wobble by a second and rewrite the status for nothing.
        if let Some(t) = mem.last_conflict_at {
            if conflict_wall.map(|(m, _)| m) != Some(t) {
                conflict_wall = Some((t, wall - (now.saturating_sub(t) / 1000).cast_signed()));
            }
        }
        let due = now.saturating_sub(last_status_write) >= STATUS_REFRESH_MS;
        if due && sim.power.is_none() {
            readings = macos::readings();
        }
        let status = Status {
            version: env!("CARGO_PKG_VERSION").into(),
            pid: std::process::id(),
            updated_at: 0,
            started_at,
            dry_run,
            power: power.label().into(),
            battery_percent: pct,
            discharging,
            lid_closed: lid,
            clamshell_sleeps: clamshell,
            sleep_disabled: sd,
            pending_sleep_disabled: mem.pending,
            owned: mem.owned,
            phase: step.phase.label().into(),
            reason: held.map(|r| r.label().into()),
            grace_remaining_s: mem.linger_left(&inputs),
            power_muted: mem.power_muted,
            closed_min: mem.closed_ms / 60_000,
            conditions: Conditions {
                until: wanted.until.filter(|_| inputs.reasons.timer),
                ..wanted
            },
            display_requested: step.display_hold,
            display_held: if dry_run {
                dry_display
            } else {
                assertion.held()
            },
            thermal_pressure: thermal,
            heat_notice,
            readings,
            settings_error: conditions.as_ref().err().cloned(),
            conflicts: mem.conflicts,
            last_conflict_at: mem.last_conflict_at.and(conflict_wall.map(|(_, w)| w)),
            errors: errors_total,
            last_error: last_error.as_ref().map(|(e, _)| e.clone()),
            last_error_at: last_error.as_ref().map(|(_, t)| *t),
            recent: recent.iter().cloned().collect(),
        };
        if due || last_status.as_ref() != Some(&status) {
            let mut stamped = status.clone();
            stamped.updated_at = files::now_s();
            if let Err(e) = files::write_status(&stamped) {
                if throttle.check("status_file", now).is_some() {
                    error!(event = "io", error = %e, "can't write the status file");
                }
            } else {
                last_status_write = now;
                last_status = Some(status);
            }
        }
        if last_snapshot == 0 || now.saturating_sub(last_snapshot) >= SNAPSHOT_MS {
            last_snapshot = now;
            info!(
                event = "snapshot",
                phase = ctx.phase,
                reason = ctx.reason,
                power = ctx.power,
                lid = ctx.lid,
                clamshell_sleeps = clamshell,
                sd = ctx.sd,
                pct,
                amperage = bat.amperage_ma,
                discharging,
                thermal,
                owned = mem.owned,
                display_held = assertion.held() || dry_display,
                conflicts = mem.conflicts,
                errors = errors_total,
                "periodic snapshot"
            );
        }

        // A slow write can outlast the retry interval. Publish pending
        // state above even when every single tick has a write.
        if wrote_flag {
            wake.wait(VERIFY_WRITE_MS, &shutdown);
        } else if lid == Some(true) && wanted.lock_on_open && sim.lid_closed.is_none() {
            // Until the lock, the desktop is open to whoever opened the lid.
            for _ in 0..TICK_MS / LID_WATCH_MS {
                wake.wait(LID_WATCH_MS, &shutdown);
                if shutdown.load(Ordering::Relaxed) || macos::lid_closed() == Some(false) {
                    break;
                }
            }
        } else {
            wake.wait(TICK_MS, &shutdown);
        }
    }
    0
}

/// Shutdown and guard only restore our own setting. A stale owner record
/// never authorizes a fresh sleep request.
pub(crate) fn finish_release(owner: &mut Owner, pending_on: bool) -> Result<(), String> {
    owner.releasing = true;
    if pending_on || macos::sleep_disabled() != Some(false) {
        macos::set_sleep_disabled(false).map_err(|e| e.to_string())?;
        if !macos::wait_sleep_allowed(SLEEP_ALLOWED_WAIT) {
            return Err("release not confirmed by the kernel".into());
        }
    }
    owner.owned = false;
    owner.releasing = false;
    Ok(())
}

// ---------- guard ----------

#[derive(serde::Serialize, serde::Deserialize, Default)]
struct GuardState {
    last_kick: i64,
    last_warn: i64,
}

/// A restart must not end a hold the user chose for battery. If no daemon comes
/// back, the guard releases the flag within a minute.
fn releases_on_stop(mem: &Memory, i: &Inputs, last: Phase) -> bool {
    mem.owned
        && ((i.power == Power::Battery
            && i.reasons.on(i.power).is_none()
            && mem.linger_left(i).is_none())
            || i.hot
            || mem.battery_stop(i)
            || matches!(
                last,
                Phase::Released | Phase::BatteryLow | Phase::Hot | Phase::ClosedLimit
            )
            || mem.releasing())
}

fn guard_due(now: i64, last: i64, interval: i64) -> bool {
    // A future timestamp after a clock correction must not suppress recovery.
    !(0..interval).contains(&now.saturating_sub(last))
}

/// A separate launchd job, run every minute. If the daemon stopped reporting,
/// ask launchd to restart it, and on battery release the flag lidward set so a
/// dead daemon can never keep a Mac awake in a bag.
#[expect(
    clippy::too_many_lines,
    reason = "each safety check runs in sequence with its own early exit"
)]
pub fn guard() -> i32 {
    if !nix::unistd::geteuid().is_root() {
        eprintln!("lidward guard runs as root under launchd");
        return 1;
    }
    let reporting = || {
        files::read_status()
            .is_some_and(|s| files::status_is_fresh(&s, files::now_s()) && !s.dry_run)
    };
    if reporting() || !files::plist_path().exists() {
        return 0;
    }
    // launchd can run the guard before the daemon's first tick on wake.
    std::thread::sleep(Duration::from_millis(TICK_MS * 2));
    if reporting() {
        return 0;
    }
    let now = files::now_s();
    let dir = files::log_dir();
    let mut gs: GuardState = files::read_small(&files::guard_state_path())
        .ok()
        .flatten()
        .and_then(|b| serde_json::from_str(&b).ok())
        .unwrap_or_default();
    let restart = |gs: &mut GuardState| {
        gs.last_kick = now;
        let target = format!("system/{}", files::LABEL);
        let r = macos::run(
            "/bin/launchctl",
            &["kickstart", "-k", &target],
            Duration::from_secs(10),
        );
        let mut f = Map::new();
        f.insert(
            "result".into(),
            Value::String(r.map_or_else(|e| e.to_string(), |_| "ok".into())),
        );
        logging::append_line(
            &dir,
            "WARN",
            "guard",
            "the daemon stopped reporting; asked launchd to restart it",
            f,
        );
    };
    // A frozen daemon holds the lock even after its heartbeat expires.
    // On battery, don't wait five minutes to restart it. Re-acquire or
    // leave the write-ahead record to the replacement daemon.
    let mut lock = files::daemon_lock();
    if let Err(e) = &lock {
        if e.kind() != std::io::ErrorKind::WouldBlock {
            logging::append_line(
                &dir,
                "ERROR",
                "guard",
                &format!("daemon lock: {e}"),
                Map::new(),
            );
        } else if files::load_runstate().ok().flatten().is_some_and(|r| {
            !r.clean_exit
                && (0..30).contains(&now.saturating_sub(r.started_at))
                && r.same_boot(&macos::boot_id())
        }) {
            return 0;
        } else if !reporting()
            && (guard_due(now, gs.last_kick, 300)
                || confirm_power(macos::power(), macos::battery()) == Power::Battery)
        {
            restart(&mut gs);
            std::thread::sleep(Duration::from_millis(TICK_MS * 2));
            lock = files::daemon_lock();
        }
    }
    if reporting() {
        return 0;
    }
    let bat = macos::battery();
    let power = confirm_power(macos::power_source(true), bat);
    let sd = macos::sleep_disabled();
    let mut owner = files::load_owner().unwrap_or_else(|e| {
        logging::append_line(
            &dir,
            "ERROR",
            "guard",
            &format!("ownership unreadable: {e}"),
            Map::new(),
        );
        Owner::default()
    });
    let floor = Conditions::load()
        .unwrap_or_else(|_| Conditions::unreadable())
        .battery_floor;
    let mut fields = Map::new();
    fields.insert("power".into(), Value::String(power.label().into()));
    fields.insert("sd".into(), Value::String(yes_no(sd, "1", "0").into()));
    fields.insert("owned".into(), Value::Bool(owner.owned));
    fields.insert("pct".into(), bat.percent.map_or(Value::Null, Value::from));

    let ac_low = power == Power::Ac
        && bat.charging != Some(true)
        && bat.amperage_ma.is_some_and(|a| a <= DISCHARGE_MA)
        && bat.percent.is_none_or(|p| p < floor);
    let cleared = sd == Some(false) || files::reported_clear();
    let stopped = lock.is_ok()
        && owner.owned
        && files::load_runstate().ok().flatten().is_some_and(|r| {
            (r.protection.hot || r.protection.low) && r.same_boot(&macos::boot_id())
        });
    if lock.is_ok() && owner.owned && (cleared || power == Power::Battery || ac_low || stopped) {
        let result = if cleared {
            owner.owned = false;
            owner.releasing = false;
            Ok(())
        } else {
            finish_release(&mut owner, false)
        };
        owner.changed_at = files::now_s();
        let saved = files::save_owner(&owner).map_err(|e| e.to_string());
        let mut f = fields.clone();
        f.insert(
            "result".into(),
            Value::String(result.and(saved).err().unwrap_or_else(|| "ok".into())),
        );
        logging::append_line(
            &dir,
            "ERROR",
            "guard_release",
            if owner.owned {
                "daemon not reporting: release unconfirmed"
            } else {
                "daemon not reporting: ownership ended after confirmed clear"
            },
            f,
        );
    } else if guard_due(now, gs.last_warn, 1800) {
        gs.last_warn = now;
        logging::append_line(
            &dir,
            "WARN",
            "guard",
            "the daemon isn't reporting; nothing to release",
            fields.clone(),
        );
    }
    drop(lock);
    if guard_due(now, gs.last_kick, 300) && !reporting() {
        restart(&mut gs);
    }

    if let Ok(data) = serde_json::to_vec(&gs) {
        let _ = files::write_atomic(&files::guard_state_path(), &data, 0o644, false);
    }
    0
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::conditions::Reasons;

    const FLOOR: u8 = state::BATTERY_FLOOR;
    const HOT_SUSTAIN_MS: u64 = 60_000;

    impl Thermal {
        fn stops(
            &mut self,
            power: Power,
            lid: Option<bool>,
            level: Option<u64>,
            now: u64,
            slept: bool,
        ) -> bool {
            let c = Conditions::default();
            self.update(power, lid, level, &c, now, slept) == Heat::Stop
        }
    }

    #[test]
    fn a_notice_comes_first_and_the_chosen_wait_applies() {
        let c = Conditions {
            heat_warm: Heat::Notify,
            heat_after_s: 15,
            ..Conditions::default()
        };
        let mut t = Thermal::default();
        let mut at =
            |power, lid, level, sec: u64| t.update(power, lid, level, &c, sec * 1000, false);
        let closed = Some(true);
        for sec in 0..=20 {
            let expected = if sec < 15 { Heat::None } else { Heat::Notify };
            assert_eq!(at(Power::Ac, closed, Some(1), sec), expected, "{sec}");
        }
        // Worse for as long again: stop, but not before.
        assert_eq!(at(Power::Ac, closed, Some(3), 21), Heat::Notify);
        assert_eq!(at(Power::Ac, closed, Some(3), 36), Heat::Stop);
        // One missing reading changes nothing. Cooling down needs a moment.
        assert_eq!(at(Power::Ac, closed, None, 37), Heat::Stop);
        assert_eq!(at(Power::Ac, closed, Some(0), 38), Heat::Stop);
        assert_eq!(at(Power::Ac, closed, Some(0), 43), Heat::None);
        // With the lid open macOS looks after the heat itself.
        for sec in 44..=70 {
            assert_eq!(at(Power::Ac, Some(false), Some(3), sec), Heat::None);
        }
    }

    fn plugged_in() -> Reasons {
        Conditions::plugged_in().reasons(0)
    }

    #[test]
    fn guard_backoff_cannot_stall_after_a_clock_reset() {
        assert!(guard_due(100, 3600, 300));
        assert!(!guard_due(399, 100, 300));
        assert!(guard_due(400, 100, 300));
        assert!(guard_due(100, i64::MIN, 1800));
        assert!(guard_due(100, i64::MAX, 1800));
    }

    #[test]
    fn a_restart_keeps_only_a_hold_that_is_still_wanted() {
        let mem = Memory {
            owned: true,
            ..Memory::default()
        };
        let i = Inputs {
            now_ms: 0,
            power: Power::Battery,
            lid_closed: Some(true),
            clamshell_sleeps: Some(true),
            sleep_disabled: Some(true),
            battery: Battery {
                percent: Some(60),
                discharging: true,
            },
            battery_floor: FLOOR,
            closed_hours: state::CLOSED_HOURS,
            display: true,
            lock_on_open: true,
            lock_after_ms: 0,
            reasons: Reasons {
                unlimited: true,
                ..Reasons::default()
            },
            hot: false,
            slept: false,
        };
        let releases = |i: &Inputs, last| releases_on_stop(&mem, i, last);
        assert!(!releases(&i, Phase::Holding));
        assert!(releases(&i, Phase::ClosedLimit));
        assert!(releases(&Inputs { hot: true, ..i }, Phase::Holding));
        assert!(releases(
            &Inputs {
                battery_floor: 61,
                ..i
            },
            Phase::Holding
        ));
        // Unplugged in this very tick, with only the power trigger.
        assert!(releases(
            &Inputs {
                reasons: plugged_in(),
                ..i
            },
            Phase::Holding
        ));
        assert!(!releases_on_stop(&Memory::default(), &i, Phase::Released));
    }

    #[test]
    fn owner_write_failure_blocks_only_new_holds_and_retries() {
        let mut i = Inputs {
            now_ms: 0,
            power: Power::Ac,
            lid_closed: Some(true),
            clamshell_sleeps: Some(true),
            sleep_disabled: Some(false),
            battery: Battery::default(),
            battery_floor: FLOOR,
            closed_hours: state::CLOSED_HOURS,
            display: true,
            lock_on_open: true,
            lock_after_ms: 0,
            reasons: plugged_in(),
            hot: false,
            slept: false,
        };
        let mut owner = Owner::default();
        let mut mem = Memory::default();
        let fail = |_: &Owner| Err(std::io::Error::other("disk full"));
        let mut s = state::step(&mut mem, &i);
        assert!(sync_owner(&mut owner, &mut mem, &mut s, 10, fail).is_err());
        assert!(s.actions.is_empty() && !mem.owned && !owner.owned);
        i.now_ms = 1_000;
        assert_eq!(state::step(&mut mem, &i).actions, []);
        assert_eq!(mem.pending, None);
        i.now_ms = state::SETTLE_MS;
        let mut s = state::step(&mut mem, &i);
        sync_owner(&mut owner, &mut mem, &mut s, 13, |_| Ok(())).unwrap();
        assert!(owner.owned && mem.owned);
        assert_eq!(s.actions, [Action::SetSleepDisabled(true)]);
        i.power = Power::Battery;
        i.lid_closed = Some(false);
        i.sleep_disabled = Some(true);
        let mut s = state::step(&mut mem, &i);
        assert!(sync_owner(&mut owner, &mut mem, &mut s, 14, fail).is_err());
        let both = [Action::LockScreen, Action::SetSleepDisabled(false)];
        assert_eq!(s.actions, both);
        assert!(mem.owned && owner.owned);
        mem.flag_rejected(None, Some(true));
        assert_eq!(mem.pending, None);
        sync_owner(&mut owner, &mut mem, &mut s, 15, |_| Ok(())).unwrap();
        assert!(owner.owned && owner.releasing);
    }

    #[test]
    fn protection_needs_continuous_entry_and_confirmed_recovery_even_after_wake() {
        for limit in [HOT_SUSTAIN_MS, DISCHARGE_SUSTAIN_MS] {
            let mut d = Debounce::default();
            assert!(!d.update(Some(true), 0, limit, false));
            assert!(!d.update(Some(true), limit - 1, limit, false));
            assert!(!d.update(Some(true), limit, limit, true));
            assert!(d.update(Some(true), 2 * limit, limit, false));
            assert!(d.update(Some(true), 3 * limit, limit, true));
            assert!(d.update(None, 4 * limit, limit, false));
            assert!(d.update(Some(false), 5 * limit, limit, false));
            assert!(d.update(Some(true), 5 * limit + 1_000, limit, false));
            assert!(d.update(Some(false), 6 * limit, limit, false));
            assert!(!d.update(Some(false), 6 * limit + RECOVERY_MS, limit, false));
        }
    }

    #[test]
    fn brief_noise_pauses_entry_without_authorizing_recovery() {
        for (lid, level, gap) in [
            (None, Some(4), 1),
            (Some(false), Some(4), 1),
            (Some(true), None, 4),
            (Some(true), Some(2), 1),
        ] {
            let mut t = Thermal::default();
            for sec in 0..=120 {
                let (closed, pressure) = if (40..40 + gap).contains(&sec) || (75..79).contains(&sec)
                {
                    (lid, level)
                } else {
                    (Some(true), Some(4))
                };
                assert_eq!(
                    t.stops(Power::Ac, closed, pressure, sec * TICK_MS, false),
                    sec >= 60 + gap
                );
            }
        }
    }

    #[test]
    fn negative_current_and_falling_capacity_protect_only_after_sustained_drain() {
        for power in [Power::Unknown, Power::Ac] {
            let mut drain = Drain::default();
            for sec in 0..=90 {
                let bat = macos::BatteryInfo {
                    percent: Some(10),
                    charging: Some(true),
                    amperage_ma: Some(if sec % 19 == 0 { -120 } else { -800 }),
                    ..Default::default()
                };
                assert_eq!(
                    discharging(&mut drain, power, bat, FLOOR, false, sec * TICK_MS, false),
                    sec >= 30
                );
            }
        }
        let mut drain = Drain::default();
        for sec in 0..=90 {
            let bat = macos::BatteryInfo {
                percent: Some(if sec < 40 { 12 } else { 11 }),
                ..Default::default()
            };
            assert_eq!(
                discharging(
                    &mut drain,
                    Power::Ac,
                    bat,
                    FLOOR,
                    false,
                    sec * TICK_MS,
                    false
                ),
                sec >= 70
            );
        }
    }

    #[test]
    fn checkpoints_are_quiet_when_idle_and_never_count_service_downtime() {
        let mut r = Protection::default();
        for sec in 0..100 {
            assert!(!r.checkpoint(
                Protection {
                    sampled_ms: sec * TICK_MS,
                    ..Protection::default()
                },
                false
            ));
        }
        let next = Protection {
            heat_ms: 48_000,
            drain_ms: 22_000,
            drain_baseline: Some(12),
            sampled_ms: 100_000,
            ..Protection::default()
        };
        assert!(r.checkpoint(next, false));
        assert!(!r.checkpoint(
            Protection {
                sampled_ms: 101_000,
                ..next
            },
            false
        ));
        assert!(r.checkpoint(next, true));
        for (now, fresh) in [(99_000, false), (106_000, true), (111_000, false)] {
            let mut h = Thermal::default();
            let mut d = Drain::default();
            r.restore(&mut Memory::default(), &mut h, &mut d, now, now);
            assert_eq!(h.heat.elapsed(now), if fresh { 48_000 } else { 0 });
            assert_eq!(d.signal.elapsed(now), if fresh { 22_000 } else { 0 });
            let bat = macos::BatteryInfo {
                percent: Some(11),
                ..Default::default()
            };
            assert!(!discharging(
                &mut d,
                Power::Ac,
                bat,
                FLOOR,
                false,
                now,
                false
            ));
            assert_eq!(
                discharging(&mut d, Power::Ac, bat, FLOOR, false, now + 8_000, false),
                fresh
            );
            assert_eq!(
                h.stops(Power::Ac, Some(true), Some(3), now + 12_000, false),
                fresh
            );
        }
    }

    #[test]
    fn adapter_edges_retry_a_stale_source_without_a_second_notification() {
        for (old, new) in [(Power::Ac, Power::Battery), (Power::Battery, Power::Ac)] {
            for first in [None, Some(old == Power::Ac)] {
                let mut probe = PowerProbe::default();
                let external = Some(new == Power::Ac);
                probe.read(first, false, |_| old);
                probe.read(None, false, |force| {
                    assert!(!force);
                    old
                });
                // The first forced read still sees the old supply. It is not
                // safe to act on just the adapter, in either direction.
                let stale = probe.read(external, false, |force| {
                    assert!(force);
                    old
                });
                assert_eq!(stale, old);
                let retry = probe.read(external, false, |force| if force { new } else { stale });
                assert_eq!(retry, new);
                for _ in 0..60 {
                    probe.read(external, false, |force| {
                        assert!(!force);
                        new
                    });
                }
                probe.read(external, true, |force| {
                    assert!(force);
                    new
                });
            }
        }
    }

    #[test]
    fn heat_pauses_only_for_brief_missing_temperature_not_for_sleep_or_a_real_cooldown() {
        let mut t = Thermal::default();
        let closed = Some(true);
        for sec in 0..=600 {
            let level = (sec % 60 != 59).then_some(HOT_LEVEL);
            assert_eq!(
                t.stops(Power::Ac, closed, level, sec * 1000, false),
                sec >= 61
            );
        }
        assert!(t.stops(Power::Ac, Some(false), Some(3), 601_000, false));
        assert!(t.stops(Power::Ac, closed, Some(3), 602_000, false));
        assert!(t.stops(Power::Ac, closed, Some(0), 603_000, false));
        assert!(t.stops(Power::Ac, closed, None, 604_000, false));
        assert!(t.stops(Power::Ac, closed, Some(0), 606_000, false));
        assert!(!t.stops(Power::Ac, closed, Some(0), 611_000, false));

        for (lid, level, slept, resumed) in [
            (closed, None, false, 65_000),
            (None, Some(3), false, 65_000),
            (closed, Some(2), false, 65_000),
            (closed, None, true, 60_000),
        ] {
            let mut t = Thermal::default();
            assert!(!t.stops(Power::Ac, closed, Some(3), 0, false));
            assert!(!t.stops(Power::Ac, lid, level, 59_000, slept));
            assert!(!t.stops(Power::Ac, closed, Some(3), resumed, false));
            assert!(!t.stops(Power::Ac, closed, Some(3), resumed + 59_999, false));
            assert!(t.stops(Power::Ac, closed, Some(3), resumed + 60_000, false));
        }
    }

    #[test]
    fn low_battery_needs_stable_recovery_across_weak_reconnects_and_unknown_current() {
        let mut d = Drain::default();
        let mut bat = macos::BatteryInfo {
            amperage_ma: Some(-800),
            charging: Some(false),
            ..Default::default()
        };
        let mut m = Memory::default();
        let mut tick = |now_ms, power, bat, slept| {
            let input = Inputs {
                now_ms,
                power,
                lid_closed: Some(true),
                clamshell_sleeps: Some(true),
                sleep_disabled: Some(false),
                battery: Battery {
                    percent: Some(10),
                    discharging: discharging(&mut d, power, bat, FLOOR, m.low, now_ms, slept),
                },
                battery_floor: FLOOR,
                closed_hours: state::CLOSED_HOURS,
                display: true,
                lock_after_ms: 0,
                lock_on_open: true,
                reasons: plugged_in(),
                hot: false,
                slept,
            };
            state::step(&mut m, &input)
        };
        for t in 0..=360 {
            let power = if t % 21 < 4 {
                Power::Battery
            } else {
                Power::Ac
            };
            let s = tick(t * 1_000, power, bat, false);
            assert_eq!(s.phase, Phase::BatteryLow);
            assert_eq!(s.display_hold, Some(false));
            assert!(s.actions.is_empty());
        }
        for (sec, current, slept) in [
            (361, Some(-149), false),
            (362, Some(200), false),
            (364, None, false),
            (365, Some(200), false),
            (368, Some(200), true),
            (370, Some(200), false),
        ] {
            bat.amperage_ma = current;
            let s = tick(sec * 1_000, Power::Ac, bat, slept);
            assert_eq!(s.phase, Phase::BatteryLow);
            assert!(s.actions.is_empty());
        }
        let good = tick(373_000, Power::Ac, bat, false);
        assert_eq!(good.phase, Phase::Holding);
        assert_eq!(good.actions, [Action::SetSleepDisabled(true)]);
    }

    #[test]
    fn a_good_charger_does_not_start_a_new_stop_during_drain_recovery() {
        let mut d = Drain::default();
        let mut bat = macos::BatteryInfo {
            amperage_ma: Some(-150),
            ..Default::default()
        };
        assert!(!discharging(&mut d, Power::Ac, bat, FLOOR, false, 0, false));
        assert!(discharging(
            &mut d,
            Power::Ac,
            bat,
            FLOOR,
            false,
            30_000,
            false
        ));
        bat.amperage_ma = None;
        bat.charging = Some(true);
        assert!(!discharging(
            &mut d,
            Power::Ac,
            bat,
            FLOOR,
            false,
            31_000,
            false
        ));
        assert!(discharging(
            &mut d,
            Power::Ac,
            bat,
            FLOOR,
            true,
            32_000,
            false
        ));
        assert!(!discharging(
            &mut d,
            Power::Ac,
            bat,
            FLOOR,
            true,
            36_000,
            false
        ));
    }

    #[test]
    fn unknown_source_needs_corroborated_battery_drain() {
        let mut b = macos::BatteryInfo {
            external: Some(false),
            ..Default::default()
        };
        assert_eq!(confirm_power(Power::Unknown, b), Power::Unknown);
        b.amperage_ma = Some(-250);
        assert_eq!(confirm_power(Power::Ac, b), Power::Ac);
        assert_eq!(confirm_power(Power::Unknown, b), Power::Battery);
        b.external = None;
        assert_eq!(confirm_power(Power::Unknown, b), Power::Unknown);
    }

    #[test]
    fn every_event_has_a_description() {
        let events = [
            Event::PowerChanged(Power::Ac),
            Event::Holding(Reason::Timer),
            Event::Conflict,
            Event::RateLimited,
            Event::Released,
            Event::SleepRequested,
            Event::SleepRetried(2),
            Event::BatteryLow(None),
            Event::BatteryRecovered,
            Event::ThermalStop,
            Event::ThermalCleared,
            Event::ClosedLimit,
            Event::EndCancelled("test"),
        ];
        for e in events {
            let (_, name, msg) = describe(&e, &Conditions::default());
            assert_ne!(name, "", "{e:?}");
            assert_ne!(msg, "", "{e:?}");
        }
        assert!(describe(&Event::BatteryLow(None), &Conditions::default())
            .2
            .contains("unreadable"));
    }

    #[test]
    fn heat_limit_is_one_level_lower_on_battery_with_the_lid_closed() {
        for (power, lid, level, stops) in [
            (Power::Ac, true, 2, false),
            (Power::Ac, true, 3, true),
            (Power::Battery, true, 1, false),
            (Power::Battery, true, 2, true),
            (Power::Battery, false, 4, false),
            (Power::Unknown, true, 2, false),
        ] {
            let mut t = Thermal::default();
            let mut hot = false;
            for sec in 0..=60 {
                hot = t.stops(power, Some(lid), Some(level), sec * TICK_MS, false);
            }
            assert_eq!(hot, stops, "{power:?} {lid} {level}");
        }
    }

    #[test]
    fn closed_time_survives_a_restart_with_few_writes() {
        let mut saved = Protection::default();
        let at = |closed_ms| Protection {
            closed_ms,
            ..Protection::default()
        };
        assert!(saved.checkpoint(at(1_000), false));
        let writes = (2..=600).filter(|s| saved.checkpoint(at(s * 1_000), false));
        assert_eq!(writes.count(), 9);
        assert!(saved.checkpoint(at(601_500), true));
        let mut mem = Memory::default();
        saved.restore(
            &mut mem,
            &mut Thermal::default(),
            &mut Drain::default(),
            0,
            0,
        );
        assert_eq!((mem.closed_ms, mem.closed_awake), (601_500, false));
        assert!(saved.checkpoint(at(0), false));
    }

    #[test]
    fn a_wait_goes_on_after_a_restart_and_ends_with_sleep() {
        let reasons = Conditions {
            linger_s: 60,
            others: true,
            ..Conditions::default()
        }
        .reasons(0);
        let mut i = Inputs {
            now_ms: 1_000_000,
            power: Power::Ac,
            lid_closed: Some(true),
            clamshell_sleeps: Some(true),
            sleep_disabled: Some(true),
            battery: Battery {
                percent: Some(80),
                discharging: false,
            },
            battery_floor: state::BATTERY_FLOOR,
            closed_hours: state::CLOSED_HOURS,
            reasons,
            display: true,
            lock_on_open: false,
            lock_after_ms: 0,
            hot: false,
            slept: false,
        };
        let mut saved = Protection::default();
        let waiting = Protection {
            held: Some(Reason::Trigger),
            linger_ms: 40_000,
            ..Protection::default()
        };
        assert!(saved.checkpoint(waiting, false), "written at once");
        let later = |linger_ms| Protection {
            linger_ms,
            ..waiting
        };
        assert!(!saved.checkpoint(later(41_000), false), "but not each time");
        assert!(saved.checkpoint(later(42_000), true));
        let mut mem = Memory {
            owned: true,
            ..Memory::default()
        };
        let (mut heat, mut drain) = (Thermal::default(), Drain::default());
        saved.restore(&mut mem, &mut heat, &mut drain, i.now_ms, 0);
        for power in [Power::Ac, Power::Battery] {
            i.power = power;
            assert!(!releases_on_stop(&mem, &i, Phase::Holding), "{power:?}");
        }
        i.power = Power::Ac;
        i.now_ms += 1_000;
        assert_eq!(state::step(&mut mem, &i).phase, Phase::Holding);
        assert_eq!(mem.linger_left(&i), Some(17));
        i.now_ms += 17_000;
        state::step(&mut mem, &i);
        i.now_ms += 1_000;
        i.sleep_disabled = Some(false);
        let s = state::step(&mut mem, &i);
        assert_eq!(s.actions, [Action::SleepNow]);
    }

    #[test]
    fn one_failed_read_is_no_new_choice() {
        let chosen = Conditions {
            unlimited: true,
            ..Conditions::default()
        };
        let bad = || Err("bad".to_owned());
        let mut last = LastGood::default();
        assert_eq!(last.or(bad(), 0), bad(), "nothing to go back to");
        assert_eq!(last.or(Ok(chosen), 10_000), Ok(chosen));
        for (t, read) in [(1_000, Ok(chosen)), (2_999, Ok(chosen)), (3_000, bad())] {
            assert_eq!(last.or(bad(), 10_000 + t), read, "{t}");
        }
        let off = Conditions::default();
        assert_eq!(last.or(Ok(off), 20_000), Ok(off));
        assert_eq!(last.or(bad(), 20_001), Ok(off));
    }

    #[test]
    fn turning_it_off_during_a_restart_counts() {
        for (seen, counts) in [(Some(0), false), (Some(7), true), (None, true)] {
            let saved = Protection {
                off_at: seen,
                ..Protection::default()
            };
            let mut mem = Memory::default();
            let (mut heat, mut drain) = (Thermal::default(), Drain::default());
            saved.restore(&mut mem, &mut heat, &mut drain, 0, 0);
            let off = Conditions {
                off_at: Some(7),
                ..Conditions::plugged_in()
            };
            assert_eq!(mem.mute(off.reasons(0), Power::Ac).on_power, counts);
        }
    }

    #[test]
    fn opening_the_lid_during_a_restart_still_locks() {
        let mut saved = Protection::default();
        let closed = Protection {
            closed_awake: true,
            power_muted: true,
            ..Protection::default()
        };
        assert!(saved.checkpoint(closed, false), "written at once");
        let mut mem = Memory::default();
        let (mut heat, mut drain) = (Thermal::default(), Drain::default());
        saved.restore(&mut mem, &mut heat, &mut drain, 0, 0);
        assert!(mem.closed_awake && mem.power_muted);
        assert!(saved.checkpoint(Protection::default(), false));
    }
}
