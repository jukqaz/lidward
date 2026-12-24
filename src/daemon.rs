//! The `LaunchDaemon` loop: read the machine, decide (state.rs), act, report,
//! and log enough context to reconstruct any incident later.

use crate::conditions::{Conditions, Heat, Reason, HEAT_SECS};
use crate::files::{self, Owner, Protection, RunState, Status};
use crate::install;
use crate::logging::{self, Limits, Throttle};
use crate::macos::{self, DisplayAssertion, Readings};
use crate::sense::{
    confirm_power, discharging, overheated, Abandoned, Debounce, Drain, LastGood, PowerProbe,
    CELSIUS_MS, TICK_MS,
};
use crate::sim::Sim;
use crate::state::{self, Action, Battery, Event, Inputs, Memory, Phase, Power, Step};
use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Duration;
use tracing::{error, info, warn};

const VERIFY_WRITE_MS: u64 = 50;
/// How often to look for an opening lid while the screen must lock then.
const LID_WATCH_MS: u64 = 200;
const STATUS_REFRESH_MS: u64 = 10_000;
const RECENT_EVENTS: usize = 20;
const SNAPSHOT_MS: u64 = 15 * 60_000;
const WATCHDOG_STALL_MS: u64 = 30_000;
/// Report sleeps and wall-clock steps larger than this.
const GAP_REPORT_MS: u64 = 5_000;
/// How long a sleep request waits for a just-cleared `SleepDisabled` to
/// reach the kernel.
const SLEEP_ALLOWED_WAIT: Duration = Duration::from_secs(3);
const ERROR_WINDOW_MS: u64 = 60_000;
const STDERR_MAX_BYTES: u64 = 1024 * 1024;

static LAST_TICK: AtomicU64 = AtomicU64::new(0);

/// One moment on the three clocks.
#[derive(Clone, Copy)]
struct Now {
    /// Monotonic, also while the Mac sleeps.
    ms: u64,
    /// Monotonic, only while it is awake.
    up: u64,
    /// Seconds on the wall clock.
    wall: i64,
}

impl Now {
    fn read() -> Self {
        Now {
            ms: macos::monotonic_ms(),
            up: macos::uptime_ms(),
            wall: files::now_s(),
        }
    }
}

/// What one tick read from the machine.
struct Reading {
    sim: Sim,
    slept: bool,
    battery: macos::BatteryInfo,
    power: Power,
    lid: Option<bool>,
    clamshell: Option<bool>,
    /// The live `SleepDisabled`.
    flag: Option<bool>,
    thermal: Option<u64>,
}

impl Reading {
    fn percent(&self) -> Option<u8> {
        self.sim.battery.or(self.battery.percent)
    }
}

/// A dry run keeps its own `SleepDisabled` and display hold, so scenarios
/// don't depend on what the installed daemon holds.
struct Dry {
    flag: Option<bool>,
    display: bool,
}

/// Failures since the start, for the status.
#[derive(Default)]
struct Failures {
    total: u64,
    last: Option<(String, i64)>,
}

impl Failures {
    fn add(&mut self, text: String, wall: i64) {
        self.total += 1;
        self.last = Some((text, wall));
    }
}

/// How long to rest until the next tick.
enum Rest {
    /// Until the flag just written can be read back.
    Verify,
    /// A tick that ends early when the lid opens.
    UntilOpen,
    Tick,
}

/// What the loop remembers from tick to tick.
struct Daemon {
    /// Set in a dry run, which changes nothing on the Mac.
    dry: Option<Dry>,
    /// Only isolated dry runs should inherit their own recovery history.
    record_run: bool,
    started_at: i64,
    shutdown: Arc<AtomicBool>,
    wake: macos::Wake,

    runstate: RunState,
    record_dirty: bool,
    /// Unreadable ownership stays distinct from "no file" until a valid read.
    owner: Option<Owner>,
    saw_clear: bool,

    mem: Memory,
    last_phase: Phase,
    last_facts: Option<Facts>,
    supply: PowerProbe,
    discharge: Drain,
    heat: Debounce,
    /// The battery's temperature and the uptime at which it was read.
    celsius: Option<(i64, u64)>,
    conditions: Result<Conditions, String>,
    last_good: LastGood,
    abandoned: Abandoned,
    /// Turned off, and about to remove itself.
    leaving: bool,
    app_gone: bool,
    last_app_check: u64,
    last_tick: Option<Now>,

    assertion: DisplayAssertion,
    next_display_check: u64,

    throttle: Throttle,
    failures: Failures,
    recent: VecDeque<String>,
    /// (monotonic ms, wall s) of the last conflict.
    conflict: Option<(u64, i64)>,
    readings: Readings,
    last_status: Option<Status>,
    last_status_write: u64,
    last_readings: u64,
    last_snapshot: u64,
}

pub fn run(dry_run: bool) -> i32 {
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

    let mut daemon = Daemon::new(dry_run, record_run);
    info!(
        event = "start",
        version = env!("CARGO_PKG_VERSION"),
        pid = std::process::id(),
        macos = %macos::os_version(),
        model = %macos::model(),
        dry_run = dry_run,
        // Little after a reboot, much after a restart of the service alone.
        awake_s = macos::uptime_ms() / 1000,
        "started"
    );
    LAST_TICK.store(macos::uptime_ms(), Ordering::Relaxed);
    start_watchdog(Arc::clone(&daemon.shutdown));
    while let Some(rest) = daemon.tick() {
        daemon.rest(&rest);
    }
    0
}

impl Daemon {
    fn new(dry_run: bool, record_run: bool) -> Self {
        let shutdown = Arc::new(AtomicBool::new(false));
        let signals = [signal_hook::consts::SIGTERM, signal_hook::consts::SIGINT];
        for sig in signals {
            let _ = signal_hook::flag::register(sig, Arc::clone(&shutdown));
        }
        let started_at = files::now_s();
        Daemon {
            dry: dry_run.then_some(Dry {
                flag: Some(false),
                display: false,
            }),
            record_run,
            started_at,
            shutdown,
            wake: macos::Wake::new(&signals),
            runstate: RunState {
                pid: std::process::id(),
                version: env!("CARGO_PKG_VERSION").into(),
                started_at,
                ..RunState::default()
            },
            record_dirty: false,
            owner: None,
            saw_clear: files::reported_clear(),
            mem: Memory::default(),
            last_phase: Phase::UnknownPower,
            last_facts: None,
            supply: PowerProbe::default(),
            discharge: Drain::default(),
            heat: Debounce::default(),
            celsius: None,
            // Differs from any choice, so the log starts with it.
            conditions: Err(String::new()),
            last_good: LastGood::default(),
            abandoned: Abandoned::default(),
            leaving: false,
            app_gone: false,
            last_app_check: 0,
            last_tick: None,
            assertion: DisplayAssertion::new(),
            next_display_check: 0,
            throttle: Throttle::new(ERROR_WINDOW_MS),
            failures: Failures::default(),
            recent: VecDeque::new(),
            conflict: None,
            readings: Readings::default(),
            last_status: None,
            last_status_write: 0,
            last_readings: 0,
            last_snapshot: 0,
        }
    }

    /// Reads, decides, acts and reports once. `None` after a stop signal.
    fn tick(&mut self) -> Option<Rest> {
        let now = Now::read();
        LAST_TICK.store(now.up, Ordering::Relaxed);
        let slept = self.compare_clocks(now);
        let mut wanted = self.read_choice(now);
        let seen = self.read_machine(slept);
        self.leaving = self.is_abandoned(now, seen.lid);
        if self.leaving {
            wanted = Conditions::default();
        }
        if self.record_run && self.runstate.boot_id.is_empty() {
            self.resume(now);
        }
        if self.owner.is_none() {
            self.read_owner(now, seen.flag);
        }
        let inputs = self.judge(now, &wanted, &seen);

        let stopping = self.shutdown.load(Ordering::Relaxed);
        self.checkpoint(now, &inputs, stopping);
        if stopping {
            self.stop(&inputs);
            return None;
        }

        let pending = self.mem.pending;
        let mut step = state::step(&mut self.mem, &inputs);
        self.claim(now, &mut step);
        self.recheck_sleep(&mut step, &inputs, &seen);
        if let Some(target) = pending.filter(|v| seen.flag == Some(*v)) {
            if let Some(n) = self.throttle.clear("pmset_disablesleep") {
                info!(
                    event = "recovered",
                    action = "pmset_disablesleep",
                    target,
                    suppressed = n,
                    "SleepDisabled confirmed"
                );
            }
        }
        let warmth = self.warmth(now, &seen);
        let ctx = Ctx {
            phase: step.phase.label(),
            power: seen.power.label(),
            lid: yes_no(seen.lid, "closed", "open"),
            sd: yes_no(seen.flag, "1", "0"),
            pct: seen.percent().map_or(-1, i64::from),
            reason: self.held().map_or("-", Reason::label),
            owned: yes_no(Some(self.mem.owned), "yes", "no"),
            clamshell_sleeps: yes_no(seen.clamshell, "yes", "no"),
            celsius: warmth.celsius,
            thermal: warmth.pressure,
        };
        self.compare(&ctx);
        self.announce(&step.events, &wanted, &ctx);
        let writes = step.writes_flag();
        self.act(now, &mut step, pending, seen.flag, &ctx);
        if let Some(want) = step.display_hold {
            self.hold_display(now, want, seen.slept, &ctx);
        }
        self.last_phase = step.phase;
        self.report(now, wanted, &inputs, &seen, &step);
        self.snapshot(now, &inputs, &seen, &ctx);
        // An unreadable record may still name a hold of ours.
        let let_go = self.owner.is_some() && !self.mem.holding && !self.mem.owned;
        if self.leaving && let_go && self.leave(now) {
            return None;
        }

        // A slow write can outlast the retry interval. The status above shows
        // it as pending even when every single tick has a write.
        Some(if writes {
            Rest::Verify
        } else if seen.lid == Some(true) && wanted.lock_on_open && seen.sim.lid_closed.is_none() {
            Rest::UntilOpen
        } else {
            Rest::Tick
        })
    }

    fn rest(&self, rest: &Rest) {
        match rest {
            Rest::Verify => self.wake.wait(VERIFY_WRITE_MS, &self.shutdown),
            Rest::Tick => self.wake.wait(TICK_MS, &self.shutdown),
            Rest::UntilOpen => {
                // Until the lock, the desktop is open to whoever opened the lid.
                for _ in 0..TICK_MS / LID_WATCH_MS {
                    self.wake.wait(LID_WATCH_MS, &self.shutdown);
                    if self.shutdown.load(Ordering::Relaxed) || macos::lid_closed() == Some(false) {
                        break;
                    }
                }
            }
        }
    }

    /// Why it holds, while it does.
    fn held(&self) -> Option<Reason> {
        self.mem.reason.filter(|_| self.mem.holding)
    }

    fn display_held(&self) -> bool {
        match &self.dry {
            Some(dry) => dry.display,
            None => self.assertion.held(),
        }
    }

    // ---------- read ----------

    /// Notes sleeps and clock steps. True if the Mac slept since the last tick.
    fn compare_clocks(&mut self, now: Now) -> bool {
        let Some(last) = self.last_tick.replace(now) else {
            return false;
        };
        let passed = now.ms.saturating_sub(last.ms);
        let awake = now.up.saturating_sub(last.up);
        let slept = passed.saturating_sub(awake) > GAP_REPORT_MS;
        if slept {
            info!(
                event = "system_sleep",
                slept_s = (passed - awake) / 1000,
                "the Mac was asleep"
            );
        }
        let step = (now.wall - last.wall) * 1000 - passed.cast_signed();
        if step.unsigned_abs() > GAP_REPORT_MS {
            warn!(
                event = "clock_jump",
                delta_s = step / 1000,
                "the wall clock changed"
            );
        }
        slept
    }

    /// What the user asked for.
    fn read_choice(&mut self, now: Now) -> Conditions {
        let loaded = self.last_good.or(Conditions::load(), now.ms);
        if loaded != self.conditions {
            match &loaded {
                Ok(c) => info!(event = "conditions", chosen = ?c, "conditions changed"),
                Err(e) => {
                    warn!(event = "settings_invalid", error = %e, "conditions unreadable; staying awake on external power only");
                }
            }
        }
        // The margin above the floor is there against flicker, not against the user.
        if let (Ok(old), Ok(new)) = (&self.conditions, &loaded) {
            if new.battery_floor < old.battery_floor {
                self.mem.low = false;
            }
        }
        self.conditions = loaded;
        self.conditions.clone().unwrap_or_else(|_| Conditions {
            // Reading the file again later must not repeat an old request.
            off_at: self.mem.off_at.filter(|t| *t != 0),
            ..Conditions::unreadable()
        })
    }

    /// Whether the app went to the Trash. Without it nothing here can be
    /// turned off, and the screen of a closed Mac stays lit.
    fn is_abandoned(&mut self, now: Now, lid: Option<bool>) -> bool {
        if now.ms.saturating_sub(self.last_app_check) >= STATUS_REFRESH_MS {
            self.last_app_check = now.ms;
            self.app_gone = files::app_gone();
        }
        let dry = self.dry.is_some();
        if !self.abandoned.update(self.app_gone, lid, now.up, dry) {
            return false;
        }
        // The last look was up to 10 s ago, and the app may be back.
        if !files::app_gone() || (!self.leaving && !dry && macos::app_runs()) {
            self.abandoned = Abandoned::default();
            return false;
        }
        if !self.leaving {
            info!(
                event = "abandoned",
                "the app is gone: turning off and removing the service"
            );
        }
        true
    }

    fn read_machine(&mut self, slept: bool) -> Reading {
        let sim = if self.dry.is_some() {
            Sim::read()
        } else {
            Sim::default()
        };
        let slept = slept || sim.slept;
        let battery = if sim.power.is_some() {
            macos::BatteryInfo {
                percent: sim.battery,
                amperage_ma: sim.amperage,
                ..macos::BatteryInfo::default()
            }
        } else {
            macos::battery()
        };
        let power = sim.power.unwrap_or_else(|| {
            self.supply
                .read(battery.external, slept, macos::power_source)
        });
        Reading {
            slept,
            battery,
            power: confirm_power(power, battery),
            lid: sim.lid_closed.or_else(macos::lid_closed),
            clamshell: if sim.power.is_some() {
                Some(true)
            } else {
                macos::clamshell_causes_sleep()
            },
            flag: match &mut self.dry {
                Some(dry) => {
                    dry.flag = sim.sd.or(dry.flag);
                    dry.flag
                }
                None => macos::sleep_disabled(),
            },
            thermal: sim.thermal.or_else(macos::thermal_pressure),
            sim,
        }
    }

    /// Goes on where the last daemon of this boot stopped.
    fn resume(&mut self, now: Now) {
        let boot = macos::boot_id();
        match files::load_runstate() {
            Ok(previous) if !boot.is_empty() => {
                if let Some(p) = previous.as_ref().filter(|p| !p.clean_exit) {
                    warn!(event = "unclean_exit", prev_pid = p.pid, prev_version = %p.version,
                        prev_started = %files::local_time(p.started_at), same_boot = p.same_boot(&boot),
                        "the previous daemon did not stop cleanly");
                }
                self.runstate.resume(boot, previous);
                self.runstate.protection.restore(
                    &mut self.mem,
                    &mut self.heat,
                    &mut self.discharge,
                    now.ms,
                    now.up,
                );
                self.record_dirty = true;
            }
            _ if self.throttle.check("runstate", now.ms).is_some() => {
                warn!(
                    event = "io",
                    "boot or recovery record unavailable; retrying"
                );
            }
            _ => {}
        }
    }

    fn read_owner(&mut self, now: Now, flag: Option<bool>) {
        // A later 1 cannot belong to a daemon that already released it.
        self.saw_clear |= flag == Some(false);
        match files::load_owner() {
            Ok(mut saved) => {
                saved.boot_id.clone_from(&self.runstate.boot_id);
                self.mem.owned = saved.owned && !self.saw_clear;
                self.mem.pending = (self.mem.owned && saved.releasing).then_some(false);
                self.owner = Some(saved);
                if self.throttle.clear("owner_read").is_some() {
                    info!(
                        event = "recovered",
                        action = "owner_read",
                        "ownership readable again"
                    );
                }
            }
            Err(e) => {
                if self.throttle.check("owner_read", now.ms).is_some() {
                    self.failures
                        .add(format!("ownership unreadable: {e}"), now.wall);
                    error!(event = "io", error = %e, "can't read ownership; flag unchanged; retrying");
                }
            }
        }
    }

    /// An old temperature says nothing about now.
    fn warmth(&self, now: Now, seen: &Reading) -> Heat {
        Heat {
            pressure: seen.thermal,
            celsius: self
                .celsius
                .filter(|(_, at)| now.up.saturating_sub(*at) < CELSIUS_MS)
                .map(|(c, _)| c),
        }
    }

    // ---------- decide ----------

    /// The facts for the policy, without what flickers.
    fn judge(&mut self, now: Now, wanted: &Conditions, seen: &Reading) -> Inputs {
        let discharging = discharging(
            &mut self.discharge,
            seen.power,
            seen.battery,
            wanted.battery_floor,
            self.mem.low,
            now.up,
            seen.slept,
        );
        let warmth = self.warmth(now, seen);
        let hot = overheated(
            &mut self.heat,
            warmth,
            seen.power,
            seen.lid,
            wanted,
            now.up,
            seen.slept,
        );
        Inputs {
            now_ms: now.ms,
            power: seen.power,
            lid_closed: seen.lid,
            clamshell_sleeps: seen.clamshell,
            sleep_disabled: self.owner.as_ref().and(seen.flag),
            battery: Battery {
                percent: seen.percent(),
                discharging,
            },
            battery_floor: wanted.battery_floor,
            closed_hours: wanted.closed_hours,
            reasons: self.mem.mute(wanted.reasons(now.wall), seen.power),
            awake_closed: wanted.awake_closed,
            display: wanted.display,
            lock_on_open: wanted.lock_on_open,
            hot,
            slept: seen.slept,
        }
    }

    /// Records what a restart must not forget.
    fn checkpoint(&mut self, now: Now, inputs: &Inputs, stopping: bool) {
        if !self.runstate.boot_id.is_empty() {
            let mem = &self.mem;
            let next = Protection {
                hot: inputs.hot,
                low: mem.battery_stop(inputs),
                heat_ms: self.heat.elapsed(now.up),
                drain_ms: if inputs
                    .battery
                    .percent
                    .is_none_or(|p| p < inputs.battery_floor)
                {
                    self.discharge.signal.elapsed(now.up)
                } else {
                    0
                },
                drain_baseline: self.discharge.baseline,
                sampled_ms: now.ms,
                closed_ms: mem.closed_ms,
                closed_awake: mem.closed_awake,
                power_muted: mem.power_muted,
                off_at: mem.off_at,
                held: self.held(),
                linger_ms: mem.linger_at.map_or(0, |_| mem.linger_ms.max(1)),
            };
            self.record_dirty |= self.runstate.protection.checkpoint(next, stopping);
        }
        if self.record_dirty && !stopping {
            // Retry a failed write without counting the same previous exit again.
            match files::save_runstate(&self.runstate) {
                Ok(()) => self.record_dirty = false,
                Err(e) if self.throttle.check("runstate", now.ms).is_some() => {
                    error!(event = "io", error = %e, "could not record protection; retrying");
                }
                Err(_) => {}
            }
        }
    }

    fn stop(&mut self, inputs: &Inputs) {
        // Preserve a real hold across upgrades. An unconfirmed clear
        // remains ours so the next daemon or guard can finish the job.
        let loaded = self.owner.is_some();
        let mut owner = self.owner.take().unwrap_or_default();
        owner.owned = self.mem.owned;
        owner.releasing = self.mem.releases_on_stop(inputs, self.last_phase);
        owner.changed_at = files::now_s();
        if self.dry.is_none() && loaded {
            if owner.releasing {
                if let Err(e) = finish_release(&mut owner, self.mem.pending == Some(true)) {
                    error!(event = "action_failed", error = %e, "release on stop failed");
                }
            }
            if let Err(e) = files::save_owner(&owner) {
                error!(event = "io", error = %e, "can't save ownership on stop");
            }
        }
        if !self.runstate.boot_id.is_empty() {
            self.runstate.clean_exit = true;
            self.runstate.stopped_at = Some(files::now_s());
            if let Err(e) = files::save_runstate(&self.runstate) {
                error!(event = "io", error = %e, "could not record protection on stop");
            }
        }
        let _ = self.assertion.set(false);
        info!(
            event = "stop",
            owned = owner.owned,
            power = inputs.power.label(),
            phase = self.last_phase.label(),
            "stopping; SleepDisabled {}",
            if owner.owned {
                "left as it is"
            } else {
                "not held"
            }
        );
    }

    /// Takes the service off the Mac. False if that failed or is a dry run.
    fn leave(&mut self, now: Now) -> bool {
        if self.throttle.check("leave", now.ms).is_none() {
            return false;
        }
        if self.dry.is_some() {
            info!(event = "removed", "would remove the service");
            return false;
        }
        if let Err(e) = install::remove_service() {
            error!(event = "io", error = %e, "can't remove the service; retrying");
            return false;
        }
        info!(event = "removed", "the service is removed");
        // launchd would start it again if it left on its own.
        if let Err(e) = macos::unload(files::LABEL) {
            error!(event = "io", error = %e, "can't unload the service");
        }
        self.wake.wait(STATUS_REFRESH_MS, &self.shutdown);
        true
    }

    // ---------- act ----------

    /// Records the responsibility before the write that needs it.
    fn claim(&mut self, now: Now, step: &mut Step) {
        let Some(owner) = self.owner.as_mut().filter(|_| self.dry.is_none()) else {
            return;
        };
        if let Err(e) = sync_owner(owner, &mut self.mem, step, now.wall, files::save_owner) {
            if self.throttle.check("owner_file", now.ms).is_some() {
                self.failures
                    .add(format!("can't save ownership: {e}"), now.wall);
                error!(event = "io", error = %e, "can't save ownership");
            }
        }
    }

    fn recheck_sleep(&mut self, step: &mut Step, inputs: &Inputs, seen: &Reading) {
        let dry_run = self.dry.is_some();
        step.recheck_sleep(&mut self.mem, || {
            if dry_run {
                return inputs.still_allows_sleep(seen.power, seen.lid, seen.clamshell, seen.flag);
            }
            let mut power = macos::power_source(true);
            if power == Power::Unknown {
                power = confirm_power(power, macos::battery());
            }
            inputs.still_allows_sleep(
                power,
                macos::lid_closed(),
                macos::clamshell_causes_sleep(),
                macos::sleep_disabled(),
            )
        });
    }

    /// Logs which facts moved since the last tick. A command only asks for
    /// something; this line shows that it happened, and when.
    fn compare(&mut self, ctx: &Ctx) {
        let facts = ctx.facts();
        let before = self.last_facts.replace(facts).unwrap_or(facts);
        let moved: Vec<String> = facts
            .iter()
            .zip(before)
            .filter(|(now, was)| *now != was)
            .map(|((name, now), (_, was))| format!("{name} {was} -> {now}"))
            .collect();
        if !moved.is_empty() {
            emit(Lv::Info, "changed", &moved.join(", "), ctx);
        }
    }

    fn announce(&mut self, events: &[Event], wanted: &Conditions, ctx: &Ctx) {
        for event in events {
            let (lv, name, msg) = describe(event, wanted);
            emit(lv, name, &msg, ctx);
            self.recent
                .push_back(format!("{} {}", files::local_time(files::now_s()), msg));
            while self.recent.len() > RECENT_EVENTS {
                self.recent.pop_front();
            }
        }
    }

    /// Runs what was decided. `pending` and `flag` are from before the decision.
    fn act(
        &mut self,
        now: Now,
        step: &mut Step,
        pending: Option<bool>,
        flag: Option<bool>,
        ctx: &Ctx,
    ) {
        let mut rejected = false;
        for &action in &step.actions {
            let key = command(action);
            if let Action::SetSleepDisabled(on) = action {
                if pending == Some(on) && flag != pending {
                    if let Some(suppressed) = self.throttle.check(key, now.ms) {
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
            if let Some(dry) = &mut self.dry {
                if let Action::SetSleepDisabled(on) = action {
                    dry.flag = Some(on);
                }
                if action == Action::LockScreen {
                    self.mem.lock_tries = 0;
                }
                info!(event = "action", action = key, detail = ?action, "[dry-run] would run");
                continue;
            }
            if action == Action::PromoteWake {
                info!(
                    event = "action",
                    action = key,
                    "power is back: waking the Mac fully for 30 s so the network reconnects"
                );
            }
            match perform(action) {
                Ok(()) => self.succeeded(action),
                Err(e) => rejected |= self.failed(now, action, &e, ctx),
            }
        }
        if rejected {
            self.mem.flag_rejected(pending, flag);
            let Some(owner) = &mut self.owner else {
                return;
            };
            if let Err(e) = sync_owner(owner, &mut self.mem, step, now.wall, files::save_owner) {
                error!(event = "io", error = %e, "could not roll back ownership; retrying");
            }
        }
    }

    fn succeeded(&mut self, action: Action) {
        match action {
            // A command exit alone doesn't confirm the kernel value.
            Action::SetSleepDisabled(_) => return,
            Action::LockScreen => {
                self.mem.lock_tries = 0;
                info!(event = "locked", "the screen is locked");
            }
            Action::SleepNow | Action::PromoteWake => {}
        }
        let key = command(action);
        if let Some(n) = self.throttle.clear(key) {
            info!(
                event = "recovered",
                action = key,
                suppressed = n,
                "{key} works again"
            );
        }
    }

    /// True if macOS certainly didn't take a new `SleepDisabled`.
    fn failed(&mut self, now: Now, action: Action, e: &macos::CmdError, ctx: &Ctx) -> bool {
        let rejected = match action {
            // A timeout can still apply. Roll back only a failure
            // to start or a rejected command with contrary readback.
            Action::SetSleepDisabled(on) => match e {
                macos::CmdError::Spawn { .. } => true,
                macos::CmdError::Failed { .. } => macos::sleep_disabled() == Some(!on),
                macos::CmdError::Timeout { .. } | macos::CmdError::NotLocked => false,
            },
            Action::PromoteWake => {
                self.mem.last_promotion_at = None;
                false
            }
            Action::LockScreen => {
                self.mem.lock_tries -= 1;
                false
            }
            Action::SleepNow => false,
        };
        self.failures.add(e.to_string(), files::now_s());
        let key = command(action);
        if let Some(suppressed) = self.throttle.check(key, now.ms) {
            error!(event = "action_failed", action = key, error = %e, suppressed, phase = ctx.phase, power = ctx.power, "action failed");
        }
        rejected
    }

    /// Takes or releases the display assertion, and restores a lost one.
    fn hold_display(&mut self, now: Now, want: bool, slept: bool, ctx: &Ctx) {
        if let Some(dry) = &mut self.dry {
            if want != dry.display {
                dry.display = want;
                info!(
                    event = "display_hold",
                    held = want,
                    "[dry-run] would {} the display assertion",
                    if want { "take" } else { "release" }
                );
            }
            return;
        }
        let mut verified = false;
        if self.assertion.held() && (slept || now.ms >= self.next_display_check) {
            self.next_display_check = now.ms + STATUS_REFRESH_MS;
            let active = macos::display_active(self.runstate.pid);
            verified = active.is_some();
            if self.assertion.forget_if_lost(active) && want {
                warn!(
                    event = "display_lost",
                    "display assertion disappeared; restoring"
                );
            } else if active.is_none() && self.throttle.check("display_check", now.ms).is_some() {
                warn!(
                    event = "display_check",
                    "cannot verify display assertion; keeping its ID"
                );
            }
        }
        if want != self.assertion.held() {
            match self.assertion.set(want) {
                Ok(()) => {
                    verified = true;
                    self.next_display_check = now.ms + STATUS_REFRESH_MS;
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
                    self.next_display_check = 0;
                    self.failures.add(e.clone(), files::now_s());
                    if self.throttle.check("display_assertion", now.ms).is_some() {
                        error!(event = "action_failed", action = "display_assertion", error = %e, "display assertion failed");
                    }
                }
            }
        }
        if verified && self.assertion.held() == want {
            if let Some(n) = self.throttle.clear("display_assertion") {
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

    // ---------- report ----------

    /// Writes the status file when something changed, and as a heartbeat.
    fn report(
        &mut self,
        now: Now,
        wanted: Conditions,
        inputs: &Inputs,
        seen: &Reading,
        step: &Step,
    ) {
        // Convert the conflict time to wall time once; recomputing it every
        // tick would wobble by a second and rewrite the status for nothing.
        if let Some(t) = self.mem.last_conflict_at {
            if self.conflict.map(|(m, _)| m) != Some(t) {
                let ago = (now.ms.saturating_sub(t) / 1000).cast_signed();
                self.conflict = Some((t, now.wall - ago));
            }
        }
        let due = now.ms.saturating_sub(self.last_status_write) >= STATUS_REFRESH_MS;
        // On their own clock: a countdown rewrites the status every second.
        let supply = self.last_status.as_ref().map(|s| s.power.as_str());
        if supply != Some(seen.power.label())
            || now.ms.saturating_sub(self.last_readings) >= STATUS_REFRESH_MS
        {
            self.last_readings = now.ms;
            self.readings = if seen.sim.power.is_some() {
                Readings {
                    celsius: seen.sim.celsius,
                    ..Readings::default()
                }
            } else {
                macos::readings()
            };
            self.celsius = self.readings.celsius.map(|c| (c, now.up)).or(self.celsius);
        }
        let status = Status {
            version: env!("CARGO_PKG_VERSION").into(),
            pid: std::process::id(),
            updated_at: 0,
            started_at: self.started_at,
            dry_run: self.dry.is_some(),
            power: seen.power.label().into(),
            battery_percent: seen.percent(),
            discharging: inputs.battery.discharging,
            lid_closed: seen.lid,
            clamshell_sleeps: seen.clamshell,
            sleep_disabled: seen.flag,
            pending_sleep_disabled: self.mem.pending,
            owned: self.mem.owned,
            phase: step.phase.label().into(),
            reason: self.held().map(|r| r.label().into()),
            grace_remaining_s: self.mem.linger_left(inputs),
            power_muted: self.mem.power_muted,
            closed_min: self.mem.closed_ms / 60_000,
            conditions: Conditions {
                until: wanted.until.filter(|_| inputs.reasons.timer),
                ..wanted
            },
            display_requested: step.display_hold,
            display_held: self.display_held(),
            thermal_pressure: seen.thermal,
            readings: self.readings,
            settings_error: self.conditions.as_ref().err().cloned(),
            conflicts: self.mem.conflicts,
            last_conflict_at: self.mem.last_conflict_at.and(self.conflict.map(|(_, w)| w)),
            errors: self.failures.total,
            last_error: self.failures.last.as_ref().map(|(e, _)| e.clone()),
            last_error_at: self.failures.last.as_ref().map(|(_, t)| *t),
            recent: self.recent.iter().cloned().collect(),
        };
        if !due && self.last_status.as_ref() == Some(&status) {
            return;
        }
        let mut stamped = status.clone();
        stamped.updated_at = files::now_s();
        match files::write_status(&stamped) {
            Ok(()) => {
                self.last_status_write = now.ms;
                self.last_status = Some(status);
            }
            Err(e) => {
                if self.throttle.check("status_file", now.ms).is_some() {
                    error!(event = "io", error = %e, "can't write the status file");
                }
            }
        }
    }

    fn snapshot(&mut self, now: Now, inputs: &Inputs, seen: &Reading, ctx: &Ctx) {
        if self.last_snapshot != 0 && now.ms.saturating_sub(self.last_snapshot) < SNAPSHOT_MS {
            return;
        }
        self.last_snapshot = now.ms;
        info!(
            event = "snapshot",
            version = env!("CARGO_PKG_VERSION"),
            phase = ctx.phase,
            reason = ctx.reason,
            power = ctx.power,
            lid = ctx.lid,
            clamshell_sleeps = seen.clamshell,
            sd = ctx.sd,
            pct = seen.percent(),
            amperage = seen.battery.amperage_ma,
            discharging = inputs.battery.discharging,
            thermal = seen.thermal,
            celsius = ctx.celsius,
            charging = self.readings.charging,
            owned = self.mem.owned,
            display_held = self.display_held(),
            conflicts = self.mem.conflicts,
            errors = self.failures.total,
            "periodic snapshot"
        );
    }
}

/// The command behind an action, as it is called in the log.
fn command(action: Action) -> &'static str {
    match action {
        Action::SetSleepDisabled(_) => "pmset_disablesleep",
        Action::SleepNow => "pmset_sleepnow",
        Action::LockScreen => "pmset_displaysleepnow",
        Action::PromoteWake => "caffeinate_promote",
    }
}

fn perform(action: Action) -> Result<(), macos::CmdError> {
    match action {
        Action::SetSleepDisabled(on) => macos::set_sleep_disabled(on),
        Action::SleepNow => macos::sleep_now(),
        Action::LockScreen => macos::lock_screen(),
        Action::PromoteWake => macos::promote_wake(state::PROMOTE_SECONDS),
    }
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

type Facts = [(&'static str, &'static str); 7];

/// Context attached to every event line.
struct Ctx {
    phase: &'static str,
    power: &'static str,
    lid: &'static str,
    sd: &'static str,
    pct: i64,
    reason: &'static str,
    owned: &'static str,
    clamshell_sleeps: &'static str,
    celsius: Option<i64>,
    thermal: Option<u64>,
}

impl Ctx {
    fn facts(&self) -> Facts {
        [
            ("phase", self.phase),
            ("reason", self.reason),
            ("power", self.power),
            ("lid", self.lid),
            ("sd", self.sd),
            ("owned", self.owned),
            ("clamshell_sleeps", self.clamshell_sleeps),
        ]
    }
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
            info!(event, phase = c.phase, power = c.power, lid = c.lid, sd = c.sd, pct = c.pct, reason = %c.reason, celsius = c.celsius, thermal = c.thermal, "{msg}");
        }
        Lv::Warn => {
            warn!(event, phase = c.phase, power = c.power, lid = c.lid, sd = c.sd, pct = c.pct, reason = %c.reason, celsius = c.celsius, thermal = c.thermal, "{msg}");
        }
    }
}

fn describe(event: &Event, wanted: &Conditions) -> (Lv, &'static str, String) {
    match event {
        Event::PowerChanged(p) => (Lv::Info, "power", format!("power: {}", p.label())),
        Event::Lingering(left) => (
            Lv::Info,
            "linger",
            format!(
                "the power is gone: staying awake for {} more",
                files::human_secs(*left)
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
            "SleepDisabled write limit reached; backing off. See `lidward status`".into(),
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
                "too hot for {} with the lid closed: releasing so the Mac can sleep",
                files::human_secs(HEAT_SECS)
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::conditions::Reasons;

    #[test]
    fn owner_write_failure_blocks_only_new_holds_and_retries() {
        let mut i = Inputs {
            now_ms: 0,
            power: Power::Ac,
            lid_closed: Some(true),
            clamshell_sleeps: Some(true),
            sleep_disabled: Some(false),
            battery: Battery::default(),
            battery_floor: state::BATTERY_FLOOR,
            closed_hours: state::CLOSED_HOURS,
            awake_closed: true,
            display: true,
            lock_on_open: true,
            reasons: Conditions::plugged_in().reasons(0),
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
        i.reasons = Reasons::default();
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
}
