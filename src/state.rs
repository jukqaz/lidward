//! Pure automatic policy. Only a confirmed supply and a hold the user
//! asked for can start one, and heat, battery and time limits end it.
//! All deadlines use the continuous monotonic clock supplied by the daemon.

use crate::conditions::{Reason, Reasons};
use std::collections::VecDeque;

/// After lidward writes `SleepDisabled`, powerd applies it to the kernel a
/// moment later. Wait this long before treating a still-cleared value as a
/// conflict, so lidward never fights its own write.
pub const SETTLE_MS: u64 = 3_000;
/// At most `WRITE_LIMIT` writes per `WRITE_WINDOW_MS`, so a tug-of-war with
/// another tool can never turn into a tight loop.
pub const WRITE_WINDOW_MS: u64 = 10_000;
pub const WRITE_LIMIT: usize = 5;
/// Reconnecting a loose cable must not pile up overlapping helpers.
pub const PROMOTE_SECONDS: u64 = 30;
/// If the Mac is still awake with the lid closed after a sleep request, ask
/// again every minute, up to this many requests in total.
pub const BAG_RETRY_MS: u64 = 60_000;
pub const BAG_MAX_REQUESTS: u32 = 3;
pub const BATTERY_FLOOR: u8 = 20;
/// A low battery clears once the Mac charges again or reads this many points
/// above the floor, so a reading hovering at the floor can't flap.
pub const FLOOR_HYSTERESIS: u8 = 5;
/// Unless chosen otherwise, a hold may keep a closed Mac awake on battery for
/// this long in total. Opening the lid or connecting power starts over.
pub const CLOSED_HOURS: u8 = 4;
/// One stray reading in a bag must not start that count over.
pub const CLOSED_RESET_MS: u64 = 5_000;
/// The power has to stay connected this long before it earns another wait,
/// so a flickering supply can't add up to a hold without an end.
pub const MET_STABLE_MS: u64 = 60_000;
/// How often to try locking after the lid opens, once per tick. The display
/// may still be waking up at the first try.
pub const LOCK_TRIES: u8 = 2;
/// Longer steps between samples are a stall or a sleep, not time spent awake.
const SAMPLE_MAX_MS: u64 = 10_000;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Power {
    Ac,
    Battery,
    Unknown,
}

impl Power {
    pub fn label(self) -> &'static str {
        match self {
            Power::Ac => "AC",
            Power::Battery => "battery",
            Power::Unknown => "unknown",
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Battery {
    /// `None` when the Mac has no battery reading.
    pub percent: Option<u8>,
    /// On battery power, or on AC but losing charge (a weak charger under load).
    pub discharging: bool,
}

#[derive(Clone, Debug)]
pub struct Inputs {
    pub now_ms: u64,
    pub power: Power,
    /// `None` when the lid state can't be read.
    pub lid_closed: Option<bool>,
    /// Whether closing the lid should cause sleep, not a monitor count.
    pub clamshell_sleeps: Option<bool>,
    /// Live kernel value. `None` when it can't be read.
    pub sleep_disabled: Option<bool>,
    pub battery: Battery,
    /// Protect below this charge while discharging.
    pub battery_floor: u8,
    /// Let go after this long awake on battery with the lid closed. 0 is never.
    pub closed_hours: u8,
    /// What the user asked for, as of now.
    pub reasons: Reasons,
    /// Hold with the lid closed, too.
    pub awake_closed: bool,
    /// Keep the display on during a hold.
    pub display: bool,
    /// Lock the screen when the lid opens on a Mac that stayed awake.
    pub lock_on_open: bool,
    /// The battery or macOS has been too hot long enough to count (the caller debounces).
    pub hot: bool,
    /// The Mac slept between the previous tick and this one.
    pub slept: bool,
}

#[derive(Clone, Debug, Default)]
pub struct Memory {
    /// Responsible for the flag until a release is observed, even on write failure.
    pub owned: bool,
    pub last_power: Option<Power>,
    pub last_promotion_at: Option<u64>,
    /// Power came back or the Mac slept: the next hold wakes it fully.
    pub promotion_pending: bool,
    pub holding: bool,
    /// Why, kept through a brief loss of the supply reading.
    pub reason: Option<Reason>,
    pub last_lid: Option<bool>,
    /// Last write dispatched and not yet confirmed. Never a rate-limited intent.
    pub pending: Option<bool>,
    /// A failed or rate-limited clear still needs to happen. Keep that
    /// responsibility separate from what the system actually received.
    pub release_requested: bool,
    /// Sleep requests made since the last release.
    pub sleep_requests: u32,
    /// When the bag check next asks for sleep. `None`: not armed.
    pub bag_due: Option<u64>,
    /// Only a brief loss of the supply reading can defer a retry.
    pub power_gap: Option<u64>,
    pub low: bool,
    pub hot: bool,
    /// Time held on battery with the lid closed, and the last sample of it.
    pub closed_ms: u64,
    pub closed_at: Option<u64>,
    /// Since when the lid has been open or power connected.
    pub relief_at: Option<u64>,
    pub limit: bool,
    /// The `off_at` seen last; 0 is never, `None` before the first look.
    pub off_at: Option<i64>,
    /// An `until` that passed or was too far away. Setting the clock doesn't
    /// bring it back.
    pub spent: Option<i64>,
    /// The user turned it off on this supply.
    pub power_muted: bool,
    /// The last sample while the hold outlasts the power, the time that took
    /// since the power was last stable, and since when it is connected.
    pub linger_at: Option<u64>,
    pub linger_ms: u64,
    pub met_at: Option<u64>,
    /// The lid closed and the Mac stayed awake, so macOS didn't lock it.
    pub closed_awake: bool,
    /// Attempts left to lock the screen. The daemon ends them on success.
    pub lock_tries: u8,
    pub last_write: Option<(bool, u64)>,
    pub writes: VecDeque<u64>,
    pub conflicts: u64,
    pub rate_limited_at: Option<u64>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Action {
    SetSleepDisabled(bool),
    SleepNow,
    LockScreen,
    /// Briefly declare user activity so a dark wake becomes a full wake and
    /// remote-access services reconnect after power comes back.
    PromoteWake,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Event {
    PowerChanged(Power),
    /// Seconds left: a cable that came loose moments ago already used some.
    Lingering(u64),
    LidOpened,
    Holding(Reason),
    Conflict,
    RateLimited,
    Released,
    SleepRequested,
    SleepRetried(u32),
    BatteryLow(Option<u8>),
    BatteryRecovered,
    ThermalStop,
    ThermalCleared,
    ClosedLimit,
    EndCancelled,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    Holding,
    Released,
    BatteryLow,
    Hot,
    ClosedLimit,
    UnknownPower,
}

impl Phase {
    pub fn label(self) -> &'static str {
        match self {
            Phase::Holding => "holding",
            Phase::Released => "released",
            Phase::BatteryLow => "battery-low",
            Phase::Hot => "thermal",
            Phase::ClosedLimit => "closed-limit",
            Phase::UnknownPower => "unknown-power",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Step {
    pub actions: Vec<Action>,
    pub events: Vec<Event>,
    pub phase: Phase,
    /// Hold the display-sleep assertion. `None`: leave it as it is.
    pub display_hold: Option<bool>,
}

impl Step {
    pub fn writes_flag(&self) -> bool {
        let writes = |a: &Action| matches!(a, Action::SetSleepDisabled(_));
        self.actions.iter().any(writes)
    }

    /// Saving ownership can take time. Recheck only for disruptive commands,
    /// keeping a confirmed release even if new readings veto the command.
    pub fn recheck_sleep(&mut self, m: &mut Memory, valid: impl FnOnce() -> Option<bool>) {
        let sleep = |a: &Action| matches!(a, Action::SleepNow);
        if !self.actions.iter().any(sleep) {
            return;
        }
        let decision = valid();
        if decision == Some(true) {
            return;
        }
        // A transient read may defer the first request, never a veto or a past sleep.
        let retry = decision.is_none() && self.events.contains(&Event::SleepRequested);
        self.actions.retain(|a| !sleep(a));
        self.events
            .retain(|e| !matches!(e, Event::SleepRequested | Event::SleepRetried(_)));
        if retry {
            m.sleep_requests = 0;
            m.bag_due = Some(0);
        } else {
            m.clear_bag();
        }
        self.events.push(Event::EndCancelled);
    }
}

fn clamshell_protected(lid_closed: Option<bool>, causes_sleep: Option<bool>) -> bool {
    match lid_closed {
        Some(false) => false,
        Some(true) => causes_sleep != Some(true),
        None => true,
    }
}

impl Inputs {
    /// A definite change vetoes sleep. Missing evidence defers the first
    /// safety check rather than cancelling it permanently.
    pub fn still_allows_sleep(
        &self,
        power: Power,
        lid: Option<bool>,
        causes_sleep: Option<bool>,
        disabled: Option<bool>,
    ) -> Option<bool> {
        if (power != Power::Unknown && power != self.power)
            || (lid.is_some() && lid != self.lid_closed)
            || (lid == Some(true) && causes_sleep == Some(false))
            || disabled == Some(true)
        {
            return Some(false);
        }
        (power != Power::Unknown
            && disabled == Some(false)
            && !clamshell_protected(lid, causes_sleep))
        .then_some(true)
    }
}

impl Memory {
    pub fn releasing(&self) -> bool {
        self.owned && (self.release_requested || self.pending == Some(false))
    }

    /// Undo only the rejected write. An earlier request may still land,
    /// and a failed attempt still consumes retry and rate-limit budget.
    pub fn flag_rejected(&mut self, previous: Option<bool>, actual: Option<bool>) {
        self.pending = previous.filter(|p| Some(*p) != actual);
        self.owned = actual != Some(false) || self.pending == Some(true);
    }

    pub fn battery_stop(&self, i: &Inputs) -> bool {
        if i.power == Power::Unknown {
            return self.low
                || (i.battery.discharging
                    && i.battery.percent.is_some_and(|p| p < i.battery_floor));
        }
        let floor = if self.low {
            i.battery_floor.saturating_add(FLOOR_HYSTERESIS)
        } else {
            i.battery_floor
        };
        i.battery.discharging && i.battery.percent.is_none_or(|p| p < floor)
    }

    /// Count only time lidward itself kept a closed Mac awake on battery.
    /// Returns true when the limit is reached.
    fn closed_limit(&mut self, i: &Inputs) -> bool {
        let known = i.power != Power::Unknown && !i.slept;
        if let Some(last) = self.closed_at.take().filter(|_| known) {
            let spent = i.now_ms.saturating_sub(last).min(SAMPLE_MAX_MS);
            self.closed_ms = self.closed_ms.saturating_add(spent);
        }
        if i.power == Power::Ac || i.lid_closed == Some(false) {
            let since = *self.relief_at.get_or_insert(i.now_ms);
            if i.now_ms.saturating_sub(since) >= CLOSED_RESET_MS {
                self.closed_ms = 0;
                self.limit = false;
            }
            return false;
        }
        self.relief_at = None;
        let counting = self.holding && i.power == Power::Battery && !i.slept;
        self.closed_at = counting.then_some(i.now_ms);
        let limit = u64::from(i.closed_hours) * 3_600_000;
        let over = limit > 0 && self.closed_ms >= limit;
        !std::mem::replace(&mut self.limit, over) && over
    }

    /// Whether nobody locked this Mac when its lid closed. Sleep locks it.
    /// Someone may unlock it again remotely.
    pub fn exposed(&self, i: &Inputs) -> bool {
        !i.slept
            && (self.closed_awake
                || (i.lid_closed == Some(true)
                    && (self.holding || i.clamshell_sleeps != Some(false))))
    }

    /// macOS locks a Mac that sleeps with the lid closed. One that was kept
    /// awake would show its desktop to whoever opens it. Only a Mac that
    /// macOS itself keeps awake, as with an external display, is left to
    /// macOS. A missing reading neither proves nor clears anything.
    fn lock_due(&mut self, i: &Inputs) -> bool {
        match i.lid_closed {
            Some(true) => {
                self.closed_awake = self.exposed(i);
                self.lock_tries = 0;
                false
            }
            Some(false) => {
                let exposed = std::mem::take(&mut self.closed_awake) && !i.slept;
                let lock = exposed && i.lock_on_open;
                if lock {
                    self.lock_tries = LOCK_TRIES;
                }
                lock
            }
            None => false,
        }
    }

    /// What still counts after the user turned it off: connected power does
    /// again once it was gone. A restart or reboot alone changes nothing.
    pub fn mute(&mut self, r: Reasons, power: Power) -> Reasons {
        let at = r.off_at.unwrap_or(0);
        if self.off_at.replace(at).is_some_and(|last| last != at) {
            self.power_muted = at != 0;
            if self.power_muted {
                // Nor does the hold outlast the power any more.
                self.reason = None;
            }
        }
        self.power_muted &= power != Power::Battery && r.on_power;
        if !r.timer {
            self.spent = r.until;
        }
        Reasons {
            timer: r.timer && r.until != self.spent,
            on_power: r.on_power && !self.power_muted,
            ..r
        }
    }

    /// Whether a hold goes on for a while after the power is gone. Heat, a
    /// low battery and the user's own changes end it at once. A missing power
    /// reading neither starts nor ends the wait, and its time counts.
    fn lingers(&mut self, i: &Inputs) -> bool {
        let last = self.linger_at.take();
        if let Some(last) = last.filter(|_| !i.slept) {
            let spent = i.now_ms.saturating_sub(last);
            self.linger_ms = self.linger_ms.saturating_add(spent);
        }
        if i.power == Power::Ac && i.reasons.on_power {
            let since = *self.met_at.get_or_insert(i.now_ms);
            if i.now_ms.saturating_sub(since) >= MET_STABLE_MS {
                self.linger_ms = 0;
            }
            return false;
        }
        self.met_at = None;
        let unknown = i.power == Power::Unknown;
        if (unknown && (i.reasons.by_hand() || (last.is_none() && i.reasons.on_power)))
            || i.slept
            || !self.holding
            || i.reasons.linger_ms == 0
            || self.reason != Some(Reason::Ac)
            || !i.reasons.on_power
        {
            return false;
        }
        self.linger_at = Some(i.now_ms);
        self.linger_ms < i.reasons.linger_ms
    }

    /// Seconds until a hold that outlasts the power ends, for the status.
    pub fn linger_left(&self, i: &Inputs) -> Option<u64> {
        self.linger_at.filter(|_| self.holding)?;
        let left = i.reasons.linger_ms.saturating_sub(self.linger_ms);
        Some(left.div_ceil(1000))
    }

    /// A restart must not end a hold the user chose for battery. If no daemon
    /// comes back, the guard releases the flag within a minute.
    pub fn releases_on_stop(&self, i: &Inputs, last: Phase) -> bool {
        self.owned
            && ((i.power == Power::Battery
                && i.reasons.on(i.power).is_none()
                && self.linger_left(i).is_none())
                || i.hot
                || self.battery_stop(i)
                || matches!(
                    last,
                    Phase::Released | Phase::BatteryLow | Phase::Hot | Phase::ClosedLimit
                )
                || self.releasing())
    }

    fn missing_reading(&mut self) {
        if self.sleep_requests > 0 && self.power_gap.is_none() {
            self.clear_bag();
        }
    }

    fn clear_bag(&mut self) {
        self.power_gap = None;
        self.bag_due = None;
        self.sleep_requests = 0;
    }
}

pub fn step(m: &mut Memory, i: &Inputs) -> Step {
    let mut s = Step {
        actions: Vec::new(),
        events: Vec::new(),
        phase: Phase::UnknownPower,
        display_hold: Some(false),
    };
    // First, and whatever the power reading says.
    if m.lock_due(i) {
        s.events.push(Event::LidOpened);
    }
    if m.lock_tries > 0 {
        s.actions.push(Action::LockScreen);
    }
    if i.power != Power::Unknown && m.last_power != Some(i.power) {
        if m.last_power.is_some() {
            // Nothing to reconnect if the hold outlasted the power cut.
            m.promotion_pending |= i.power == Power::Ac && m.linger_at.is_none();
            // A thermal release with unknown power can still be waiting for
            // its first confirmed battery reading. Never carry over retries.
            if i.power == Power::Ac || m.sleep_requests != 0 {
                m.clear_bag();
            }
            s.events.push(Event::PowerChanged(i.power));
        }
        m.last_power = Some(i.power);
    }
    // A real close on battery can follow a release with the lid still open.
    // Never infer a close from a cold start or a scheduled wake.
    let closed = m.last_lid == Some(false) && i.lid_closed == Some(true);
    if i.slept || i.lid_closed.is_some() {
        m.last_lid = i.lid_closed;
    }
    if i.slept {
        m.clear_bag();
        m.last_promotion_at = None;
        m.promotion_pending = true;
    } else if closed && m.last_power == Some(Power::Battery) && i.reasons.used() {
        // A close can coincide with a missing power sample. Remember the
        // edge on battery, but require live confirmation before acting.
        m.bag_due = Some(i.now_ms);
    }
    // A confirmed zero ends our responsibility. A later 1 on battery is
    // someone else's, even if the last command returned an error.
    if let Some(target) = m.pending.filter(|v| i.sleep_disabled == Some(*v)) {
        m.pending = None;
        if !target {
            m.owned = false;
            s.events.push(Event::Released);
        }
    }
    if !m.owned {
        m.release_requested = false;
        if i.lid_closed == Some(false) {
            m.clear_bag();
        }
    }

    // Heat already includes a debounced lid check. One open sample cannot
    // resume a hold, and a missing power reading cannot veto its release.
    if m.hot != i.hot {
        m.hot = i.hot;
        s.events.push(if m.hot {
            Event::ThermalStop
        } else {
            Event::ThermalCleared
        });
    }
    let low = m.battery_stop(i);
    if m.low != low {
        m.low = low;
        s.events.push(if low {
            Event::BatteryLow(i.battery.percent)
        } else {
            Event::BatteryRecovered
        });
    }

    if m.closed_limit(i) {
        s.events.push(Event::ClosedLimit);
    }

    // Never sleep on unknown power. Keep an outstanding retry only when
    // every other condition is still confirmed and the gap is brief.
    if m.power_gap
        .is_some_and(|start| i.now_ms.saturating_sub(start) > 3_000)
    {
        m.clear_bag();
    }
    if i.power == Power::Unknown
        && m.sleep_requests > 0
        && m.bag_due.is_some()
        && i.lid_closed == Some(true)
        && i.clamshell_sleeps == Some(true)
        && i.sleep_disabled == Some(false)
    {
        m.power_gap.get_or_insert(i.now_ms);
    } else {
        m.power_gap = None;
    }
    let waited = m.linger_at.is_some();
    let lingers = m.lingers(i);
    // The user wants a closed Mac to sleep as usual. With an external display
    // macOS keeps it in use, so the hold goes on. Without an answer from macOS
    // everything stays as it is.
    let shut =
        !i.awake_closed && i.lid_closed == Some(true) && i.clamshell_sleeps.unwrap_or(!m.holding);
    if i.power == Power::Unknown && !m.hot && !m.low {
        // Cooling before a clear succeeds must not strand our flag. Power
        // that was last seen gone stays gone. A hold that power can't
        // bring back doesn't wait for the reading either.
        let explained = i.reasons.by_hand() || (i.reasons.on_power && !waited);
        if m.releasing() || shut || !(lingers || explained) {
            release(m, i, &mut s);
            return s;
        }
        // Retain ownership for cleanup, but a hold from before sleep
        // must not arm a new sleep request after this uncertain wake.
        if i.slept {
            m.holding = false;
        }
        if i.clamshell_sleeps == Some(false) || (!m.owned && i.sleep_disabled == Some(true)) {
            m.clear_bag();
        } else {
            m.missing_reading();
        }
        if i.sleep_disabled == Some(false) && m.pending.is_none() {
            m.owned = false;
        }
        s.display_hold = None;
        return s;
    }

    let stopped = if m.hot {
        Some(Phase::Hot)
    } else if m.low {
        Some(Phase::BatteryLow)
    } else if m.limit && i.power != Power::Ac {
        Some(Phase::ClosedLimit)
    } else {
        None
    };
    let reason = i.reasons.on(i.power).filter(|_| !shut);
    let lingers = lingers && !shut && stopped.is_none() && reason.is_none();
    if lingers && !waited {
        let left = m.linger_left(i).unwrap_or_default();
        s.events.push(Event::Lingering(left));
    }
    let reason = reason.or(m.reason.filter(|_| lingers));
    if let (None, Some(reason)) = (stopped, reason) {
        m.clear_bag();
        m.release_requested = false;
        if !m.holding {
            s.events.push(Event::Holding(reason));
        }
        m.holding = true;
        m.reason = Some(reason);
        s.phase = Phase::Holding;
        if std::mem::take(&mut m.promotion_pending)
            && m.last_promotion_at
                .is_none_or(|t| i.now_ms.saturating_sub(t) >= PROMOTE_SECONDS * 1000)
        {
            m.last_promotion_at = Some(i.now_ms);
            s.actions.push(Action::PromoteWake);
        }
        hold(m, i, &mut s);
        s.display_hold = Some(i.display);
    } else {
        if stopped.is_none() {
            // Nobody asked to be awake when the power came back.
            m.promotion_pending = false;
        }
        s.phase = stopped.unwrap_or(Phase::Released);
        release(m, i, &mut s);
    }
    s
}

// The flag is global. Only undo our own write. A release, lid closure and
// actual sleep are separate events, which can arrive on different ticks.
fn release(m: &mut Memory, i: &Inputs, s: &mut Step) {
    if m.holding && m.owned && !i.slept {
        m.bag_due = Some(i.now_ms);
    }
    m.holding = false;
    m.linger_at = None;
    if i.lid_closed == Some(true) && i.clamshell_sleeps == Some(false) {
        m.clear_bag();
    } else if clamshell_protected(i.lid_closed, i.clamshell_sleeps) {
        m.missing_reading();
    }
    if m.owned {
        // An in-flight 1 can still land after this read. Countermand it.
        if i.sleep_disabled != Some(false) || m.pending == Some(true) {
            m.release_requested = true;
            write_flag(m, i, s, false);
            return;
        }
        m.release_requested = false;
        m.owned = false;
        s.events.push(Event::Released);
    }
    if i.sleep_disabled == Some(true) || i.lid_closed == Some(false) {
        m.clear_bag();
        return;
    }
    if i.power == Power::Unknown
        || i.sleep_disabled.is_none()
        || clamshell_protected(i.lid_closed, i.clamshell_sleeps)
    {
        m.missing_reading();
        return;
    }
    // Input from before unplugging, including a remote session or a Bluetooth
    // mouse in transit, must not prolong a closed-lid battery session.
    if m.bag_due.is_some_and(|due| i.now_ms >= due) {
        m.sleep_requests += 1;
        s.actions.push(Action::SleepNow);
        s.events.push(if m.sleep_requests == 1 {
            Event::SleepRequested
        } else {
            Event::SleepRetried(m.sleep_requests)
        });
        m.bag_due = (m.sleep_requests < BAG_MAX_REQUESTS).then_some(i.now_ms + BAG_RETRY_MS);
    }
}

/// A pre-existing or unreadable flag is not evidence we set it.
fn hold(m: &mut Memory, i: &Inputs, s: &mut Step) {
    if !m.owned && i.sleep_disabled.is_none() {
        return;
    }
    if i.sleep_disabled == Some(true) && m.pending != Some(false) {
        return;
    }
    if m.owned && m.pending.is_none() && i.sleep_disabled == Some(false) {
        // A fresh 1 is only ours if this tick actually sends the repair.
        m.owned = false;
        m.conflicts += 1;
        s.events.push(Event::Conflict);
    }
    write_flag(m, i, s, true);
}

fn write_flag(m: &mut Memory, i: &Inputs, s: &mut Step, on: bool) {
    // The settle delay is for retries, never for an opposite command.
    // A rate-limited first attempt owns nothing until it actually writes.
    if m.last_write
        .is_some_and(|(target, t)| target == on && i.now_ms.saturating_sub(t) < SETTLE_MS)
    {
        return;
    }
    while let Some(&t) = m.writes.front() {
        if i.now_ms.saturating_sub(t) >= WRITE_WINDOW_MS {
            m.writes.pop_front();
        } else {
            break;
        }
    }
    // Rapid adapter changes must not strand a Mac on battery. Allow the
    // first inverse write, then throttle repeated failed clears as usual.
    let releasing = !on && m.owned && m.last_write.is_some_and(|(target, _)| target);
    if m.writes.len() >= WRITE_LIMIT && !releasing {
        if m.rate_limited_at
            .is_none_or(|t| i.now_ms.saturating_sub(t) >= WRITE_WINDOW_MS)
        {
            m.rate_limited_at = Some(i.now_ms);
            s.events.push(Event::RateLimited);
        }
        return;
    }
    m.owned = true;
    m.pending = Some(on);
    m.writes.push_back(i.now_ms);
    m.last_write = Some((on, i.now_ms));
    s.actions.push(Action::SetSleepDisabled(on));
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    pub(crate) fn inp(now_s: u64, power: Power, lid: bool, sd: bool) -> Inputs {
        Inputs {
            now_ms: now_s * 1000,
            power,
            lid_closed: Some(lid),
            clamshell_sleeps: Some(true),
            sleep_disabled: Some(sd),
            battery: Battery {
                percent: Some(80),
                discharging: power == Power::Battery,
            },
            battery_floor: BATTERY_FLOOR,
            closed_hours: CLOSED_HOURS,
            awake_closed: true,
            display: true,
            lock_on_open: false,
            reasons: PLUGGED,
            hot: false,
            slept: false,
        }
    }

    // Explicitly model a flag acquired earlier, never infer ownership from 1.
    fn owned() -> Memory {
        Memory {
            owned: true,
            ..Memory::default()
        }
    }

    const NONE: Reasons = Reasons {
        timer: false,
        unlimited: false,
        until: None,
        off_at: None,
        on_power: false,
        linger_ms: 0,
    };
    const PLUGGED: Reasons = Reasons {
        on_power: true,
        ..NONE
    };
    const ALWAYS: Reasons = Reasons {
        unlimited: true,
        ..PLUGGED
    };
    const TIMER: Reasons = Reasons {
        timer: true,
        ..PLUGGED
    };
    /// How long the hold outlasts a power cut in these tests.
    const OUT: u64 = 20;
    const WAITS: Reasons = Reasons {
        linger_ms: OUT * 1000,
        ..PLUGGED
    };

    fn waits(now_s: u64, power: Power, closed: bool, flag: bool) -> Inputs {
        Inputs {
            reasons: WAITS,
            ..inp(now_s, power, closed, flag)
        }
    }

    /// The write and the macOS acknowledgement are separate ticks. Keep the
    /// ordered effects together for the behavior checks below.
    fn release_with_ack(m: &mut Memory, i: &Inputs) -> Step {
        let mut request = step(m, i);
        assert_eq!(request.actions, [Action::SetSleepDisabled(false)]);
        assert!(!request.events.contains(&Event::Released));
        assert!(m.owned && m.pending == Some(false));
        let mut next = i.clone();
        next.now_ms += 100;
        next.sleep_disabled = Some(false);
        let ack = step(m, &next);
        assert!(!m.owned && m.pending.is_none());
        request.actions.extend(ack.actions);
        request.events.extend(ack.events);
        request
    }

    #[test]
    fn failed_clear_retries_until_confirmed_and_leaves_future_holds_alone() {
        for mode in ["floor", "hot", "unplugged"] {
            let mut m = owned();
            step(&mut m, &inp(0, Power::Ac, true, true));
            let mut i = inp(OUT, Power::Battery, true, true);
            match mode {
                "floor" => i.battery.percent = Some(15),
                "hot" => i.hot = true,
                _ => {}
            }
            for t in 1..=7 {
                i.now_ms = (OUT + t) * 1000;
                i.sleep_disabled = (t != 3).then_some(true);
                let s = step(&mut m, &i);
                assert_eq!(
                    s.actions,
                    if t % 3 == 1 {
                        vec![Action::SetSleepDisabled(false)]
                    } else {
                        vec![]
                    }
                );
                assert!(m.owned && !s.events.contains(&Event::Released));
                assert_eq!(m.sleep_requests, 0);
            }
            i.now_ms += 1000;
            i.sleep_disabled = Some(false);
            let ack = step(&mut m, &i);
            assert!(!m.owned && ack.events.contains(&Event::Released));
            assert!(ack.actions.contains(&Action::SleepNow));
            i.sleep_disabled = Some(true);
            i.now_ms += BAG_RETRY_MS;
            assert_eq!(step(&mut m, &i).actions, []);
        }
    }

    #[test]
    fn reconnection_cancels_pending_sleep() {
        let mut m = owned();
        step(&mut m, &inp(0, Power::Ac, true, true));
        let i = inp(OUT, Power::Battery, true, true);
        step(&mut m, &i);
        let back = step(&mut m, &inp(OUT + 1, Power::Ac, true, true));
        assert!(back.actions.contains(&Action::SetSleepDisabled(true)));
        assert!(!back.actions.contains(&Action::SleepNow));
        assert!(m.bag_due.is_none());
        let late = step(&mut m, &inp(OUT + 2, Power::Ac, true, false));
        assert_eq!(late.actions, []);
        assert_eq!(m.conflicts, 0);
    }

    #[test]
    fn repeated_unconfirmed_writes_are_not_new_conflicts() {
        let mut m = Memory::default();
        for t in 0..=8 {
            step(&mut m, &inp(t, Power::Ac, true, false));
        }
        assert_eq!(m.conflicts, 0);
        step(&mut m, &inp(9, Power::Ac, true, true));
        for t in 10..=20 {
            step(&mut m, &inp(t, Power::Ac, true, false));
        }
        assert_eq!(m.conflicts, 1);
    }

    #[test]
    fn external_clear_then_new_hold_during_settle_belongs_to_the_other_app() {
        for power in [Power::Ac, Power::Unknown] {
            let mut m = Memory::default();
            step(&mut m, &inp(0, Power::Ac, true, false));
            step(&mut m, &inp(1, Power::Ac, true, true));
            let gap = step(&mut m, &inp(2, power, true, false));
            assert_eq!(gap.actions, []);
            step(&mut m, &inp(3, Power::Ac, true, true));
            let off = inp(4, Power::Battery, true, true);
            assert!(step(&mut m, &off).actions.is_empty() && !m.owned);
        }
    }

    #[test]
    fn ac_with_flag_cleared_sets_it_and_owns_it() {
        let mut m = Memory::default();
        let s = step(&mut m, &inp(0, Power::Ac, true, false));
        assert_eq!(s.actions, vec![Action::SetSleepDisabled(true)]);
        assert_eq!(s.events, vec![Event::Holding(Reason::Ac)]);
        assert!(m.owned);
        assert_eq!(s.phase, Phase::Holding);
        assert_eq!(s.display_hold, Some(true));
    }

    #[test]
    fn failed_flag_start_never_claims_a_later_foreign_hold() {
        let mut m = Memory::default();
        let mut i = inp(0, Power::Ac, true, false);
        step(&mut m, &i);
        m.flag_rejected(None, Some(false));
        assert!(!m.owned && m.pending.is_none());
        i.sleep_disabled = Some(true);
        step(&mut m, &i);
        i.power = Power::Battery;
        assert_eq!(step(&mut m, &i).actions, []);
        // If the rejected command was a cancellation, the older ON still counts.
        m.flag_rejected(Some(true), Some(false));
        assert!(m.owned && m.pending == Some(true));
    }

    #[test]
    fn never_clears_a_preexisting_flag_after_unplug() {
        let mut m = Memory::default();
        for power in [Power::Ac, Power::Battery] {
            let s = step(&mut m, &inp(0, power, true, true));
            assert!(s.actions.is_empty() && !m.owned);
        }
    }
    #[test]
    fn closing_during_release_uses_the_confirmed_lid_reading() {
        for closed in [false, true] {
            let mut m = owned();
            step(&mut m, &inp(0, Power::Ac, !closed, true));
            step(&mut m, &inp(1, Power::Battery, !closed, true));
            let ack = step(&mut m, &inp(2, Power::Battery, closed, false));
            assert_eq!(ack.actions.contains(&Action::SleepNow), closed);
        }
    }

    #[test]
    fn startup_without_a_live_reason_never_renews_a_cleared_hold() {
        for sd in [false, true] {
            let mut m = owned();
            let i = inp(1, Power::Battery, true, sd);
            let s = step(&mut m, &i);
            assert_eq!(s.phase, Phase::Released);
            assert_eq!(m.conflicts, 0);
            assert_eq!(
                s.actions,
                if sd {
                    vec![Action::SetSleepDisabled(false)]
                } else {
                    vec![]
                }
            );
            assert_eq!(m.owned, sd);
        }
    }

    #[test]
    fn a_restart_without_a_live_hold_only_finishes_cleanup() {
        for pending in [None, Some(false)] {
            for battery in [Some(10), Some(80), None] {
                let mut m = Memory { pending, ..owned() };
                let mut i = inp(0, Power::Battery, true, true);
                i.battery.percent = battery;

                let s = release_with_ack(&mut m, &i);
                assert_eq!(s.actions, [Action::SetSleepDisabled(false)]);
                assert!(m.bag_due.is_none());
            }
        }
    }

    #[test]
    fn only_a_short_power_gap_keeps_the_remaining_sleep_budget() {
        for (gap, fault) in [
            (1, ""),
            (3, ""),
            (4, ""),
            (1, "veto"),
            (1, "lid"),
            (1, "wake"),
            (1, "external"),
        ] {
            let mut m = owned();
            step(&mut m, &inp(0, Power::Ac, true, true));
            let first = release_with_ack(&mut m, &inp(OUT, Power::Battery, true, true));
            assert!(first.actions.contains(&Action::SleepNow));
            let mut unknown = inp(OUT + 61, Power::Unknown, true, false);
            assert!(step(&mut m, &unknown).actions.is_empty());
            unknown.now_ms += 50;
            match fault {
                "veto" => unknown.clamshell_sleeps = Some(false),
                "lid" => unknown.lid_closed = None,
                "wake" => unknown.slept = true,
                "external" => unknown.sleep_disabled = Some(true),
                _ => {}
            }
            assert!(step(&mut m, &unknown).actions.is_empty());
            let next = step(&mut m, &inp(OUT + 61 + gap, Power::Battery, true, false));
            let retry = gap <= 3 && fault.is_empty();
            assert_eq!(next.events.contains(&Event::SleepRetried(2)), retry);
            assert_eq!(next.actions.contains(&Action::SleepNow), retry);
            let last = step(&mut m, &inp(OUT + 130, Power::Battery, true, false));
            assert_eq!(last.events.contains(&Event::SleepRetried(3)), retry);
            assert!(step(&mut m, &inp(OUT + 200, Power::Battery, true, false))
                .actions
                .is_empty());
        }
    }

    #[test]
    fn low_battery_with_unknown_supply_can_release_but_cannot_request_sleep() {
        let mut m = owned();
        step(&mut m, &inp(0, Power::Ac, true, true));
        let mut i = inp(31, Power::Unknown, true, true);
        i.battery = Battery {
            percent: Some(7),
            discharging: true,
        };
        let release = release_with_ack(&mut m, &i);
        assert_eq!(release.actions, [Action::SetSleepDisabled(false)]);
        assert!(m.low);
        i.sleep_disabled = Some(false);
        i.battery.percent = Some(80);
        assert!(step(&mut m, &i).actions.is_empty());
        assert!(m.low);
    }

    #[test]
    fn uncertain_lid_or_system_veto_cancels_bag_retries() {
        for (lid, clamshell) in [
            (None, Some(true)),
            (Some(true), None),
            (Some(true), Some(false)),
        ] {
            let mut m = owned();
            step(&mut m, &inp(0, Power::Ac, true, true));
            let mut i = inp(OUT, Power::Battery, true, true);
            let s = release_with_ack(&mut m, &i);
            assert!(s.actions.contains(&Action::SleepNow));
            i.now_ms += BAG_RETRY_MS + 100;
            i.sleep_disabled = Some(false);
            i.lid_closed = lid;
            i.clamshell_sleeps = clamshell;
            assert_eq!(step(&mut m, &i).actions, []);
            assert_eq!(
                step(&mut m, &inp(180, Power::Battery, true, false)).actions,
                []
            );
        }
    }

    #[test]
    fn waits_for_the_kernel_before_writing_again() {
        let mut m = Memory::default();
        step(&mut m, &inp(0, Power::Ac, true, false));
        for t in 1..3 {
            let s = step(&mut m, &inp(t, Power::Ac, true, false));
            assert_eq!(s.actions, [], "wrote again at {t}s");
        }
        assert_eq!(m.conflicts, 0);
    }

    #[test]
    fn restores_when_another_tool_clears_the_flag() {
        let mut m = owned();
        step(&mut m, &inp(0, Power::Ac, true, true));
        let s = step(&mut m, &inp(10, Power::Ac, true, false));
        assert_eq!(s.actions, vec![Action::SetSleepDisabled(true)]);
        assert_eq!(s.events, vec![Event::Conflict]);
        assert_eq!(m.conflicts, 1);
    }

    #[test]
    fn safety_survives_slow_clear_or_one_missing_reading_but_not_a_veto() {
        for fault in ["late", "power", "lid", "policy", "veto", "slept"] {
            let mut m = owned();
            step(&mut m, &inp(0, Power::Ac, true, true));
            let mut i = inp(1, Power::Battery, true, true);
            i.battery.percent = Some(10);
            step(&mut m, &i);
            let mut gap = i.clone();
            gap.now_ms += 50;
            match fault {
                "power" => gap.power = Power::Unknown,
                "lid" => gap.lid_closed = None,
                "policy" => gap.clamshell_sleeps = None,
                "veto" => gap.clamshell_sleeps = Some(false),

                "slept" => gap.slept = true,
                _ => gap.now_ms += 75_000,
            }
            assert!(!step(&mut m, &gap).actions.contains(&Action::SleepNow));
            i.now_ms = gap.now_ms + 1000;
            i.sleep_disabled = Some(false);
            let s = step(&mut m, &i);
            assert_eq!(
                s.actions.contains(&Action::SleepNow),
                matches!(fault, "late" | "power" | "lid" | "policy"),
                "{fault}: {s:?}"
            );
        }
    }

    #[test]
    fn recovery_converges_to_the_latest_request_after_input_and_write_failures() {
        // Fixed seeds make failures reproducible. One tick here is a partial
        // sensor update, a power change or a write that may not take effect.
        for seed in 1..=4096_u64 {
            let mut r = seed;
            let mut next = || {
                r = r
                    .wrapping_mul(6_364_136_223_846_793_005)
                    .wrapping_add(1_442_695_040_888_963_407);
                r >> 31
            };
            let mut m = Memory::default();
            let mut flag = false;
            let mut now = 0;
            for _ in 0..80 {
                now += 50 + next() % 400;
                let power =
                    [Power::Ac, Power::Battery, Power::Ac, Power::Unknown][(next() % 4) as usize];
                let mut i = inp(0, power, true, flag);
                i.now_ms = now;
                i.sleep_disabled = (next() % 6 != 0).then_some(flag);
                i.lid_closed = (next() % 6 != 0).then_some(true);
                i.clamshell_sleeps = (next() % 7 != 0).then_some(true);
                i.battery.percent = Some(if next() % 5 == 0 { 10 } else { 85 });
                i.hot = next() % 6 == 0;
                i.slept = next() % 9 == 0;
                for action in step(&mut m, &i).actions {
                    match action {
                        Action::SetSleepDisabled(on) if next() % 4 != 0 => flag = on,
                        Action::SleepNow => assert!(
                            (power == Power::Battery || (power == Power::Ac && m.hot))
                                && !i.slept
                                && i.sleep_disabled == Some(false)
                                && i.lid_closed == Some(true)
                                && i.clamshell_sleeps == Some(true),
                            "seed {seed}"
                        ),

                        _ => {}
                    }
                }
            }
            // Once the errors stop, allow a full rate-limit window and an
            // acknowledgement. Neither old writes nor sleep requests may recur.
            let want = seed % 2 == 0;
            for tick in 1..=20 {
                let mut i = inp(
                    0,
                    if want { Power::Ac } else { Power::Battery },
                    false,
                    flag,
                );
                i.now_ms = now + tick * 1000;

                let s = step(&mut m, &i);
                assert_eq!(s.display_hold, Some(want), "seed {seed}");
                for a in s.actions {
                    if a == Action::PromoteWake {
                        continue;
                    }
                    assert_eq!(a, Action::SetSleepDisabled(want), "seed {seed}");
                    flag = want;
                }
                if tick * 1000 > WRITE_WINDOW_MS + 1000 {
                    assert_eq!(
                        (flag, m.owned, m.pending),
                        (want, want, None),
                        "seed {seed}"
                    );
                }
            }
        }
    }

    #[test]
    fn tug_of_war_is_rate_limited() {
        let mut m = owned();
        step(&mut m, &inp(0, Power::Ac, true, true));
        let mut writes = 0;
        for t in 1..=60 {
            let s = step(&mut m, &inp(t, Power::Ac, true, false));
            writes += s
                .actions
                .iter()
                .filter(|a| **a == Action::SetSleepDisabled(true))
                .count();
        }
        assert!(writes <= 30, "{writes} writes in 60 s");
        assert!(writes >= 15, "gave up too easily: {writes}");
    }

    #[test]
    fn release_with_lid_open_does_not_request_sleep() {
        let mut m = owned();
        step(&mut m, &inp(0, Power::Ac, false, true));
        let s = release_with_ack(&mut m, &inp(1, Power::Battery, false, true));
        assert_eq!(s.actions, vec![Action::SetSleepDisabled(false)]);
        assert_eq!(
            s.events,
            vec![Event::PowerChanged(Power::Battery), Event::Released]
        );
    }

    #[test]
    fn bag_check_retries_sleep_up_to_three_times() {
        let mut m = owned();
        step(&mut m, &inp(0, Power::Ac, true, true));
        step(&mut m, &inp(1, Power::Battery, true, true));
        step(&mut m, &inp(121, Power::Battery, true, false));
        let mut retries = Vec::new();
        for t in 122..=600 {
            let s = step(&mut m, &inp(t, Power::Battery, true, false));
            for e in s.events {
                if let Event::SleepRetried(n) = e {
                    retries.push((t, n));
                }
            }
        }
        assert_eq!(retries, vec![(181, 2), (241, 3)]);
    }

    #[test]
    fn bag_check_leaves_wakes_after_a_real_sleep_alone() {
        let mut m = owned();
        step(&mut m, &inp(0, Power::Ac, true, true));
        step(&mut m, &inp(1, Power::Battery, true, true));
        let s = step(&mut m, &inp(121, Power::Battery, true, false));
        assert!(s.events.contains(&Event::SleepRequested));
        // It slept; an hour later a Power Nap dark wake runs with the lid closed.
        let mut woke = inp(3721, Power::Battery, true, false);
        woke.slept = true;
        let mut events = step(&mut m, &woke).events;
        for t in 3722..=4000 {
            events.extend(step(&mut m, &inp(t, Power::Battery, true, false)).events);
        }
        assert!(
            events.iter().all(|e| !matches!(e, Event::SleepRetried(_))),
            "{events:?}"
        );
    }

    #[test]
    fn power_back_after_release_reclaims() {
        let mut m = owned();
        step(&mut m, &inp(0, Power::Ac, true, true));
        step(&mut m, &inp(1, Power::Battery, true, true));
        step(&mut m, &inp(121, Power::Battery, true, true));
        let s = step(&mut m, &inp(300, Power::Ac, true, false));
        assert_eq!(
            s.actions,
            vec![Action::PromoteWake, Action::SetSleepDisabled(true)]
        );
        assert!(m.owned);
    }

    #[test]
    fn never_claims_on_battery_without_a_reason() {
        let mut m = Memory::default();
        let s = step(&mut m, &inp(0, Power::Battery, true, false));
        assert_eq!(s.actions, []);
        let s = step(&mut m, &inp(500, Power::Battery, true, true));
        assert_eq!(s.actions, [], "touched a flag it does not own");
        assert!(!m.owned);
    }

    #[test]
    fn unknown_power_changes_nothing_including_the_display() {
        let mut m = owned();
        step(&mut m, &inp(0, Power::Ac, true, true));
        let s = step(&mut m, &inp(1, Power::Unknown, true, true));
        assert_eq!(s.actions, []);
        assert_eq!(s.phase, Phase::UnknownPower);
        assert_eq!(s.display_hold, None);
        assert!(m.owned);
    }

    #[test]
    fn a_clear_during_unknown_power_ends_only_a_confirmed_hold() {
        let mut m = owned();
        step(&mut m, &inp(0, Power::Ac, true, true));
        step(&mut m, &inp(1, Power::Unknown, true, false));
        let foreign = step(&mut m, &inp(2, Power::Battery, true, true));
        assert!(foreign.actions.is_empty() && !m.owned);
        let mut m = Memory::default();
        step(&mut m, &inp(0, Power::Ac, true, false));
        step(&mut m, &inp(1, Power::Unknown, true, false));
        assert!(m.owned && m.pending == Some(true));
    }

    #[test]
    fn unreadable_flag_does_not_confer_ownership() {
        let mut m = Memory::default();
        let mut i = inp(0, Power::Ac, true, false);
        i.sleep_disabled = None;
        assert_eq!(step(&mut m, &i).actions, []);
        assert!(!m.owned);
        i.sleep_disabled = Some(false);
        assert_eq!(step(&mut m, &i).actions, [Action::SetSleepDisabled(true)]);
    }

    #[test]
    fn battery_floor_applies_on_ac_when_discharging() {
        let mut m = owned();
        let mut i = inp(0, Power::Ac, true, true);
        step(&mut m, &i);
        i.battery = Battery {
            percent: Some(15),
            discharging: true,
        };
        i.now_ms = 1000;
        let s = release_with_ack(&mut m, &i);
        assert_eq!(s.phase, Phase::BatteryLow);
        assert_eq!(
            s.actions,
            vec![Action::SetSleepDisabled(false), Action::SleepNow]
        );
    }

    #[test]
    fn charging_again_clears_the_low_battery() {
        let mut m = Memory::default();
        let mut i = inp(0, Power::Battery, true, true);
        i.battery.percent = Some(10);
        step(&mut m, &i);
        assert!(m.low);
        let mut i = inp(10, Power::Ac, true, false);
        i.battery.percent = Some(10);
        let s = step(&mut m, &i);
        assert!(s.events.contains(&Event::BatteryRecovered));
        assert_eq!(s.phase, Phase::Holding);
        assert!(s.actions.contains(&Action::SetSleepDisabled(true)));
    }

    #[test]
    fn unreadable_battery_while_discharging_counts_as_low() {
        let mut m = Memory::default();
        let mut i = inp(0, Power::Battery, true, false);
        i.battery.percent = None;
        let s = step(&mut m, &i);
        assert_eq!(s.phase, Phase::BatteryLow);
        assert_eq!(s.actions, [], "nothing owned, nothing to release");
    }

    #[test]
    fn final_check_rejects_changed_or_ambiguous_readings() {
        let i = inp(0, Power::Ac, true, false);
        let yes = Some(true);
        let no = Some(false);
        for (power, lid, causes, disabled, expected) in [
            (Power::Ac, yes, yes, no, yes),
            (Power::Ac, yes, no, no, no),
            (Power::Ac, yes, None, no, None),
            (Power::Ac, None, yes, no, None),
            (Power::Ac, no, yes, no, no),
            (Power::Ac, yes, yes, yes, no),
            (Power::Ac, yes, yes, None, None),
            (Power::Battery, yes, yes, no, no),
            (Power::Unknown, yes, yes, no, None),
            (Power::Unknown, yes, no, no, no),
        ] {
            assert_eq!(i.still_allows_sleep(power, lid, causes, disabled), expected);
        }
        let open = inp(0, Power::Ac, false, false);
        assert_eq!(open.still_allows_sleep(Power::Ac, no, no, no), yes);
    }

    #[test]
    fn transient_final_read_rechecks_only_the_first_safety_request() {
        let mut m = owned();
        let mut i = inp(0, Power::Ac, true, true);
        step(&mut m, &i);
        i = inp(1, Power::Battery, true, true);
        i.battery.percent = Some(9);
        let mut s = release_with_ack(&mut m, &i);
        s.recheck_sleep(&mut m, || None);
        assert!(!s.actions.contains(&Action::SleepNow));
        assert!(!s.events.contains(&Event::SleepRequested));
        i.sleep_disabled = Some(false);
        i.now_ms += 1000;
        let first = step(&mut m, &i);
        assert_eq!(first.actions, [Action::SleepNow]);
        assert!(first.events.contains(&Event::SleepRequested));
        i.now_ms += BAG_RETRY_MS;
        let mut retry = step(&mut m, &i);
        assert!(retry.events.contains(&Event::SleepRetried(2)));
        retry.recheck_sleep(&mut m, || None);
        assert!(retry.actions.is_empty() && m.bag_due.is_none());
    }

    #[test]
    fn a_real_lid_close_after_unplug_requests_sleep_once() {
        let mut m = Memory::default();
        step(&mut m, &inp(0, Power::Battery, false, false));
        let next = inp(1, Power::Battery, true, false);
        assert_eq!(step(&mut m, &next).actions, [Action::SleepNow]);
        assert_eq!(step(&mut m, &next).actions, []);
        let mut wake = inp(3, Power::Battery, true, false);
        wake.slept = true;
        assert_eq!(step(&mut m, &wake).actions, []);
        assert_eq!(
            step(&mut m, &inp(70, Power::Battery, true, false)).actions,
            []
        );
    }

    #[test]
    fn closing_a_mac_that_was_never_turned_on_asks_for_nothing() {
        let at = |t, closed| Inputs {
            reasons: NONE,
            ..inp(t, Power::Battery, closed, false)
        };
        let mut m = Memory::default();
        for t in 0..4 {
            let s = step(&mut m, &at(t, t > 0));
            assert_eq!((s.actions, s.events), (vec![], vec![]));
        }
        let off = |t, closed| Inputs {
            reasons: Reasons {
                off_at: Some(1),
                ..NONE
            },
            ..at(t, closed)
        };
        let mut m = Memory::default();
        step(&mut m, &off(0, false));
        assert_eq!(step(&mut m, &off(1, true)).actions, [Action::SleepNow]);
    }

    #[test]
    fn battery_close_survives_missing_power_but_not_a_veto_or_wake() {
        let mut m = Memory::default();
        step(&mut m, &inp(0, Power::Battery, false, false));
        let closed = inp(2, Power::Battery, true, false);
        let missing = inp(1, Power::Unknown, true, false);
        let mut dock = missing.clone();
        dock.clamshell_sleeps = Some(false);
        let mut foreign = missing.clone();
        foreign.sleep_disabled = Some(true);
        let mut wake = missing.clone();
        wake.slept = true;
        wake.lid_closed = None;
        for sample in [dock, foreign, wake] {
            let mut branch = m.clone();
            assert!(step(&mut branch, &sample).actions.is_empty());
            assert!(step(&mut branch, &closed).actions.is_empty());
        }
        assert!(step(&mut m, &missing).actions.is_empty());
        assert_eq!(step(&mut m, &closed).actions, [Action::SleepNow]);
    }

    #[test]
    fn thermal_stop_releases_during_a_power_gap_but_waits_to_request_sleep() {
        for source in [Power::Ac, Power::Battery] {
            let mut m = owned();
            step(&mut m, &inp(0, Power::Ac, true, true));
            let mut gap = inp(59, Power::Unknown, true, true);
            assert_eq!(step(&mut m, &gap).display_hold, None);
            gap.hot = true;
            gap.now_ms = 60_000;
            let stop = step(&mut m, &gap);
            assert_eq!(stop.phase, Phase::Hot);
            assert_eq!(stop.display_hold, Some(false));
            assert_eq!(stop.actions, [Action::SetSleepDisabled(false)]);
            assert!(stop.events.contains(&Event::ThermalStop));
            gap.now_ms += SETTLE_MS;
            assert_eq!(
                step(&mut m, &gap).actions,
                [Action::SetSleepDisabled(false)]
            );
            gap.sleep_disabled = Some(false);
            for sec in 64..=400 {
                gap.now_ms = sec * 1000;
                let s = step(&mut m, &gap);
                assert!(s.actions.is_empty() && !m.owned && m.sleep_requests == 0);
                assert_eq!(s.display_hold, Some(false));
            }
            gap.power = source;
            gap.now_ms += 1000;
            assert_eq!(step(&mut m, &gap).actions, [Action::SleepNow]);
            assert!(step(&mut m, &gap).actions.is_empty());
        }
    }

    #[test]
    fn rejected_thermal_clear_survives_cooling_but_not_a_new_hold_or_foreign_flag() {
        for ac_returns in [false, true] {
            let mut m = owned();
            step(&mut m, &inp(0, Power::Ac, true, true));
            let mut i = inp(60, Power::Unknown, true, true);
            i.hot = true;
            for _ in 0..2 {
                assert_eq!(step(&mut m, &i).actions, [Action::SetSleepDisabled(false)]);
                m.flag_rejected(None, Some(true));
                assert!(m.releasing() && m.pending.is_none());
                i.now_ms += SETTLE_MS;
            }
            i.hot = false;
            if ac_returns {
                i.power = Power::Ac;
                assert!(step(&mut m, &i).actions.is_empty() && !m.releasing());
                i.power = Power::Unknown;
                i.slept = true;
                assert!(step(&mut m, &i).actions.is_empty());
                i.slept = false;
                assert!(step(&mut m, &i).actions.is_empty() && m.owned);
            } else {
                assert_eq!(step(&mut m, &i).actions, [Action::SetSleepDisabled(false)]);
                i.sleep_disabled = Some(false);
                let ack = step(&mut m, &i);
                assert!(ack.actions.is_empty() && !m.releasing() && !m.owned);
                i.sleep_disabled = Some(true);
                i.now_ms += SETTLE_MS;
                assert!(step(&mut m, &i).actions.is_empty() && !m.owned);
            }
        }
    }

    #[test]
    fn cooling_before_a_clear_is_confirmed_does_not_strand_the_flag() {
        let mut m = owned();
        step(&mut m, &inp(0, Power::Ac, true, true));
        let mut i = inp(60, Power::Unknown, true, true);
        i.hot = true;
        assert_eq!(step(&mut m, &i).actions, [Action::SetSleepDisabled(false)]);
        i.hot = false;
        i.now_ms += SETTLE_MS;
        let retry = step(&mut m, &i);
        assert_eq!(retry.phase, Phase::UnknownPower);
        assert_eq!(retry.actions, [Action::SetSleepDisabled(false)]);
        i.sleep_disabled = Some(false);
        assert!(step(&mut m, &i).actions.is_empty() && !m.owned);
        i.sleep_disabled = Some(true);
        i.now_ms += SETTLE_MS;
        assert!(step(&mut m, &i).actions.is_empty() && !m.owned);
    }

    #[test]
    fn heat_never_clears_an_external_hold_or_restarts_after_one_open_sample() {
        for ours in [true, false] {
            let mut m = Memory {
                owned: ours,
                ..Memory::default()
            };
            step(&mut m, &inp(0, Power::Ac, true, true));
            let mut i = inp(60, Power::Unknown, true, true);
            i.hot = true;
            let stop = step(&mut m, &i);
            assert_eq!(
                stop.actions.contains(&Action::SetSleepDisabled(false)),
                ours
            );
            i.sleep_disabled = Some(!ours);
            i.power = Power::Ac;
            for lid in [Some(false), Some(true), None] {
                i.now_ms += 1000;
                i.lid_closed = lid;
                let s = step(&mut m, &i);
                assert_eq!(s.phase, Phase::Hot);
                assert_eq!(s.display_hold, Some(false));
                assert!(s.actions.is_empty() && !m.owned);
            }
        }
    }

    #[test]
    fn low_battery_defers_one_reconnect_wake_until_recovery() {
        let mut m = Memory::default();
        let mut i = inp(0, Power::Battery, true, false);
        i.battery.percent = Some(10);
        step(&mut m, &i);
        for power in [Power::Ac, Power::Unknown, Power::Ac] {
            i.power = power;
            i.now_ms += 1000;
            let s = step(&mut m, &i);
            assert!(s.actions.is_empty() && m.low);
        }
        i.battery.discharging = false;
        let recovery = step(&mut m, &i);
        assert_eq!(
            recovery.actions,
            [Action::PromoteWake, Action::SetSleepDisabled(true)]
        );
        i.sleep_disabled = Some(true);
        i.now_ms += 60_000;
        assert!(step(&mut m, &i).actions.is_empty());
    }

    /// A Mac that woke only partly has no network until it wakes fully.
    #[test]
    fn a_hold_after_a_sleep_wakes_the_mac_fully() {
        for (power, slept) in [
            (Power::Ac, true),
            (Power::Battery, true),
            (Power::Ac, false),
        ] {
            let mut m = owned();
            let mut i = inp(0, Power::Ac, true, true);
            i.reasons = Reasons {
                unlimited: true,
                ..NONE
            };
            i.hot = true;
            step(&mut m, &i);
            i.power = power;
            i.sleep_disabled = Some(false);
            i.now_ms += 60_000;
            i.slept = slept;
            assert!(!step(&mut m, &i).actions.contains(&Action::PromoteWake));
            i.slept = false;
            i.hot = false;
            i.now_ms += 1000;
            let s = step(&mut m, &i);
            assert_eq!(s.phase, Phase::Holding);
            assert_eq!(s.actions.contains(&Action::PromoteWake), slept);
        }
    }

    #[test]
    fn hot_closed_mac_releases_on_either_supply() {
        for power in [Power::Ac, Power::Battery] {
            let mut m = owned();
            step(&mut m, &inp(0, Power::Ac, true, true));
            let mut i = inp(1, power, true, true);
            i.hot = true;
            let s = release_with_ack(&mut m, &i);
            assert_eq!(s.phase, Phase::Hot);
            assert_eq!(s.display_hold, Some(false));
            assert_eq!(
                s.actions,
                [Action::SetSleepDisabled(false), Action::SleepNow]
            );
            assert!(s.events.contains(&Event::ThermalStop));
            let normal = step(&mut m, &inp(3, power, true, false));
            assert_eq!(normal.phase == Phase::Holding, power == Power::Ac);
        }
    }

    #[test]
    fn a_late_veto_stops_retries_without_undoing_release() {
        let mut m = owned();
        step(&mut m, &inp(0, Power::Ac, true, true));
        let mut s = release_with_ack(&mut m, &inp(OUT, Power::Battery, true, true));
        s.recheck_sleep(&mut m, || Some(false));
        assert!(!s.actions.contains(&Action::SleepNow));
        assert!(s.events.contains(&Event::Released));
        assert!(!m.owned && m.bag_due.is_none());
    }

    #[test]
    fn uncertain_wake_releases_the_old_flag_without_another_sleep() {
        let mut m = owned();
        step(&mut m, &inp(0, Power::Ac, true, true));
        let mut wake = inp(1, Power::Unknown, true, true);
        wake.slept = true;
        assert!(step(&mut m, &wake).actions.is_empty());
        let off = release_with_ack(&mut m, &inp(2, Power::Battery, true, true));
        assert_eq!(off.actions, [Action::SetSleepDisabled(false)]);
        assert!(m.bag_due.is_none());
    }

    #[test]
    fn power_chatter_shares_a_wake_helper_until_expiry_or_real_sleep() {
        let mut m = Memory::default();
        let mut promotions = Vec::new();
        for t in 0..=35 {
            let power = if t % 2 == 0 {
                Power::Battery
            } else {
                Power::Ac
            };
            let mut i = inp(t, power, false, false);
            i.slept = t == 34;
            if step(&mut m, &i).actions.contains(&Action::PromoteWake) {
                promotions.push(t);
            }
        }
        assert_eq!(promotions, [1, 31, 35]);
    }

    #[test]
    fn cable_chatter_with_the_lid_open_never_blocks_the_last_clear() {
        let mut m = Memory::default();
        for t in 0..6 {
            let plugged = t % 2 == 0;
            let power = if plugged { Power::Ac } else { Power::Battery };
            let s = step(&mut m, &inp(t, power, false, !plugged));
            assert!(s.actions.contains(&Action::SetSleepDisabled(plugged)));
        }
        assert_eq!(m.pending, Some(false));
        let ack = step(&mut m, &inp(6, Power::Battery, true, false));
        assert!(!m.owned && ack.actions.contains(&Action::SleepNow));
    }

    #[test]
    fn a_closed_mac_waits_out_a_short_power_cut_and_sleeps_after_a_long_one() {
        for cut in [1, 5, OUT - 1, OUT] {
            let mut m = owned();
            step(&mut m, &waits(0, Power::Ac, true, true));
            for t in 1..=cut {
                let s = step(&mut m, &waits(t, Power::Battery, true, true));
                assert_eq!(s.actions, [], "{t}s");
                assert_eq!((s.phase, s.display_hold), (Phase::Holding, Some(true)));
                assert_eq!(s.events.contains(&Event::Lingering(OUT)), t == 1);
                assert_eq!(
                    m.linger_left(&waits(0, Power::Battery, true, true)),
                    Some(OUT + 1 - t)
                );
            }
            // Back in time: nothing slept, so nothing needs waking either.
            let mut kept = m.clone();
            let s = step(&mut kept, &waits(cut + 1, Power::Ac, true, true));
            assert_eq!((s.actions, kept.linger_at), (vec![], None));
            assert_eq!(kept.linger_left(&waits(0, Power::Ac, true, true)), None);
            // After a minute on power the next cut waits just as long again.
            let back = cut + 1 + MET_STABLE_MS / 1000;
            step(&mut kept, &waits(back, Power::Ac, true, true));
            for t in 1..=OUT {
                let s = step(&mut kept, &waits(back + t, Power::Battery, true, true));
                assert_eq!(s.actions, []);
            }
            let s = release_with_ack(&mut m, &waits(OUT + 1, Power::Battery, true, true));
            assert_eq!(s.actions.last(), Some(&Action::SleepNow));
            assert_eq!(
                (
                    m.linger_at,
                    m.linger_left(&waits(0, Power::Battery, true, true))
                ),
                (None, None)
            );
        }
    }

    #[test]
    fn a_flickering_supply_uses_up_the_wait() {
        let mut m = owned();
        let (mut out, mut told) = (0, vec![]);
        for t in 0..200 {
            // Off for 19 s, on for 6 s, again and again.
            let power = if t % 25 < 6 {
                Power::Ac
            } else {
                Power::Battery
            };
            let s = step(&mut m, &waits(t, power, true, true));
            out += u64::from(power == Power::Battery);
            told.extend(s.events.iter().filter_map(|e| match e {
                Event::Lingering(left) => Some(*left),
                _ => None,
            }));
            if s.actions.contains(&Action::SetSleepDisabled(false)) {
                break;
            }
        }
        assert!((OUT..=OUT + 3).contains(&out), "{out}");
        assert_eq!(told, [OUT, 1]);
        let mut m = owned();
        let lets_go = |t: &u64| {
            let power = [Power::Ac, Power::Battery][usize::from(t % 2 == 1)];
            step(&mut m, &waits(*t, power, true, true))
                .actions
                .contains(&Action::SetSleepDisabled(false))
        };
        assert_eq!((0..200).find(lets_go), Some(2 * OUT + 1));
    }

    #[test]
    fn missing_readings_never_extend_the_wait() {
        for (power, lid) in [
            (Power::Unknown, Some(true)),
            (Power::Unknown, None),
            (Power::Battery, None),
        ] {
            let mut m = owned();
            step(&mut m, &waits(0, Power::Ac, true, true));
            step(&mut m, &waits(1, Power::Battery, true, true));
            for t in 2..=OUT + 1 {
                let mut i = waits(t, power, true, true);
                i.lid_closed = lid;
                let released = step(&mut m, &i)
                    .actions
                    .contains(&Action::SetSleepDisabled(false));
                assert_eq!(released, t == OUT + 1, "{power:?} {lid:?} {t}");
            }
            // Power that is back in between keeps the hold.
            let mut m = owned();
            step(&mut m, &waits(0, Power::Ac, true, true));
            step(&mut m, &waits(1, Power::Battery, true, true));
            step(&mut m, &waits(2, Power::Unknown, true, true));
            assert_eq!(step(&mut m, &waits(3, Power::Ac, true, true)).actions, []);
        }
        // Without a confirmed cut, unknown power keeps the hold as before.
        let mut m = owned();
        step(&mut m, &waits(0, Power::Ac, true, true));
        for t in 1..200 {
            assert_eq!(
                step(&mut m, &waits(t, Power::Unknown, true, true)).actions,
                []
            );
        }
    }

    #[test]
    fn protection_and_the_user_end_the_wait_at_once() {
        for why in ["heat", "battery", "off", "slept", "timer", "unlimited"] {
            for started in [false, true] {
                let mut m = owned();
                let mut i = waits(0, Power::Ac, true, true);
                i.reasons.timer = why == "timer";
                i.reasons.unlimited = why == "unlimited";
                step(&mut m, &i);
                i.power = Power::Battery;
                i.battery.discharging = true;
                if started {
                    i.now_ms += 1000;
                    assert_eq!(step(&mut m, &i).actions, [], "{why}");
                }
                match why {
                    "heat" => i.hot = true,
                    "battery" => i.battery.percent = Some(BATTERY_FLOOR - 1),
                    "off" => i.reasons.on_power = false,
                    "slept" => i.slept = true,
                    // The chosen time ends, or the user ends it.
                    _ => i.reasons = WAITS,
                }
                i.now_ms += 1000;
                let s = step(&mut m, &i);
                assert!(
                    s.actions.contains(&Action::SetSleepDisabled(false)),
                    "{why}: {:?}",
                    s.actions
                );
                assert_eq!(m.linger_at, None);
            }
        }
    }

    #[test]
    fn a_closed_mac_sleeps_as_usual_if_the_user_wants_that() {
        for reasons in [ALWAYS, TIMER, PLUGGED, WAITS] {
            for power in [Power::Ac, Power::Battery] {
                if reasons == WAITS && power == Power::Battery {
                    continue;
                }
                let mut m = owned();
                let at = |t, closed, flag| Inputs {
                    awake_closed: false,
                    reasons: Reasons {
                        unlimited: reasons.unlimited || power == Power::Battery,
                        ..reasons
                    },
                    ..inp(t, power, closed, flag)
                };
                assert_eq!(step(&mut m, &at(0, false, true)).phase, Phase::Holding);
                let s = release_with_ack(&mut m, &at(1, true, true));
                assert_eq!(s.phase, Phase::Released, "{reasons:?} {power:?}");
                assert_eq!(s.actions.last(), Some(&Action::SleepNow));
                // A scheduled wake changes nothing, opening the lid does.
                let mut nap = at(100, true, false);
                nap.slept = true;
                assert_eq!(step(&mut m, &nap).actions, []);
                assert_eq!(step(&mut m, &at(101, true, false)).actions, []);
                let s = step(&mut m, &at(102, false, false));
                assert_eq!(s.phase, Phase::Holding);
                assert_eq!(s.actions, [Action::SetSleepDisabled(true)]);
            }
        }
        let mut m = owned();
        let mut nap = inp(0, Power::Ac, true, false);
        (nap.awake_closed, nap.clamshell_sleeps, nap.slept) = (false, None, true);
        let s = step(&mut m, &nap);
        assert_eq!((s.phase, s.actions), (Phase::Released, vec![]));
        // Only the lid can say so, and not while an external display is used.
        for (lid, clamshell) in [
            (None, Some(true)),
            (Some(true), None),
            (Some(true), Some(false)),
        ] {
            let mut m = owned();
            let mut i = inp(0, Power::Ac, false, true);
            i.awake_closed = false;
            step(&mut m, &i);
            (i.now_ms, i.lid_closed, i.clamshell_sleeps) = (1_000, lid, clamshell);
            let s = step(&mut m, &i);
            assert_eq!((s.phase, s.actions), (Phase::Holding, vec![]));
        }
        // Nor does a missing power reading keep it awake.
        let mut m = owned();
        let mut i = inp(0, Power::Ac, false, true);
        (i.awake_closed, i.reasons) = (false, ALWAYS);
        step(&mut m, &i);
        (i.now_ms, i.power, i.lid_closed) = (1_000, Power::Unknown, Some(true));
        assert_eq!(step(&mut m, &i).actions, [Action::SetSleepDisabled(false)]);
    }

    #[test]
    fn the_display_may_sleep_if_the_user_wants() {
        for display in [true, false] {
            let mut m = owned();
            let mut i = inp(0, Power::Ac, true, true);
            i.display = display;
            let s = step(&mut m, &i);
            assert_eq!((s.phase, s.display_hold), (Phase::Holding, Some(display)));
        }
    }

    #[test]
    fn power_that_comes_back_wakes_nothing_unless_asked() {
        let mut m = Memory::default();
        for (t, power) in [(0, Power::Battery), (1, Power::Ac)] {
            let mut i = inp(t, power, true, false);
            i.reasons = NONE;
            assert_eq!(step(&mut m, &i).actions, []);
        }
        let s = step(&mut m, &inp(5, Power::Ac, true, false));
        assert_eq!(s.actions, [Action::SetSleepDisabled(true)]);
    }

    #[test]
    fn without_a_time_limit_only_heat_and_the_battery_stop_it() {
        let mut m = owned();
        m.closed_ms = 100 * 3_600_000;
        let mut i = inp(10, Power::Battery, true, true);
        i.reasons = ALWAYS;
        i.closed_hours = 0;
        assert_eq!(step(&mut m, &i).phase, Phase::Holding);
        i.battery.percent = Some(BATTERY_FLOOR - 1);
        assert_eq!(step(&mut m, &i).phase, Phase::BatteryLow);
    }

    #[test]
    fn an_opened_mac_locks_once_only_if_it_stayed_awake() {
        // (closed readings, slept while closed, external display, setting, locks)
        for (gap, slept, external, on, locks) in [
            (false, false, false, true, true),
            (true, false, false, true, true),
            (false, true, false, true, false),
            (false, false, true, true, false),
            (false, false, false, false, false),
        ] {
            for power in [Power::Ac, Power::Battery, Power::Unknown] {
                let mut m = Memory::default();
                let mut i = inp(0, power, true, true);
                i.lock_on_open = on;
                i.clamshell_sleeps = Some(!external);
                let locked = |s: &Step| s.actions.contains(&Action::LockScreen);
                assert!(!locked(&step(&mut m, &i)));
                i.now_ms += 1000;
                if gap {
                    i.lid_closed = None;
                    assert!(!locked(&step(&mut m, &i)));
                }
                i.lid_closed = Some(false);
                i.slept = slept;
                let s = step(&mut m, &i);
                assert_eq!(locked(&s), locks, "{gap} {slept} {external} {on}");
                assert_eq!(s.events.contains(&Event::LidOpened), locks);
                assert!(!locks || s.actions[0] == Action::LockScreen);
                // The daemon clears this once the command worked.
                m.lock_tries = 0;
                i.slept = false;
                for _ in 0..3 {
                    i.now_ms += 1000;
                    assert!(!locked(&step(&mut m, &i)));
                }
            }
        }
    }

    #[test]
    fn a_hold_also_locks_when_macos_would_ignore_the_lid() {
        // An external display, or another app that changed the lid policy.
        let mut m = Memory::default();
        for t in 0..2 {
            let mut i = inp(t, Power::Ac, true, true);
            i.lock_on_open = true;
            i.clamshell_sleeps = Some(false);
            step(&mut m, &i);
        }
        let mut i = inp(2, Power::Ac, false, true);
        i.lock_on_open = true;
        assert!(step(&mut m, &i).actions.contains(&Action::LockScreen));
    }

    #[test]
    fn a_failed_lock_is_retried_until_the_lid_closes_again() {
        let mut m = Memory::default();
        let mut i = inp(0, Power::Ac, true, true);
        i.lock_on_open = true;
        step(&mut m, &i);
        i.lid_closed = Some(false);
        for left in (1..=LOCK_TRIES).rev() {
            assert_eq!(m.lock_tries, if left == LOCK_TRIES { 0 } else { left });
            assert!(step(&mut m, &i).actions.contains(&Action::LockScreen));
            m.lock_tries -= 1;
        }
        assert!(!step(&mut m, &i).actions.contains(&Action::LockScreen));
        m.lock_tries = 1;
        i.lid_closed = Some(true);
        assert!(!step(&mut m, &i).actions.contains(&Action::LockScreen));
    }

    #[test]
    fn a_mac_that_slept_and_woke_closed_is_exposed_again() {
        let mut m = Memory::default();
        let mut i = inp(0, Power::Ac, true, true);
        i.lock_on_open = true;
        step(&mut m, &i);
        i.slept = true;
        step(&mut m, &i);
        assert!(!m.closed_awake);
        i.slept = false;
        step(&mut m, &i);
        i.lid_closed = Some(false);
        assert!(step(&mut m, &i).actions.contains(&Action::LockScreen));
    }

    #[test]
    fn low_battery_latches_until_five_points_above_the_chosen_floor() {
        for (power, closed, reasons, floor) in [
            (Power::Ac, true, PLUGGED, 20),
            (Power::Battery, false, TIMER, 50),
        ] {
            let mut m = Memory::default();
            let mut i = inp(0, power, closed, false);
            i.reasons = reasons;
            i.battery_floor = floor;
            i.battery.discharging = true;
            for (above, low) in [(0, false), (-1, true), (4, true), (5, false)] {
                i.battery.percent = floor.checked_add_signed(above);
                let phase = step(&mut m, &i).phase;
                assert_eq!(phase == Phase::BatteryLow, low, "{floor} {above}");
            }
        }
    }

    #[test]
    fn turning_it_off_lasts_until_the_power_was_gone_once() {
        let off = |at| Reasons {
            off_at: Some(at),
            ..WAITS
        };
        // (the choice, the supply, whether power still counts)
        let steps = [
            (WAITS, Power::Ac, true),
            (off(5), Power::Ac, false),
            (off(5), Power::Unknown, false),
            (off(5), Power::Ac, false),
            (off(5), Power::Battery, true),
            (off(5), Power::Ac, true),
            (off(9), Power::Ac, false),
            // Choosing the power or a time again.
            (WAITS, Power::Ac, true),
            // Off on battery: the next connection counts.
            (off(12), Power::Battery, true),
            (off(12), Power::Ac, true),
        ];
        let mut m = Memory::default();
        for (n, (r, power, counts)) in steps.into_iter().enumerate() {
            let muted = m.mute(r, power);
            assert_eq!((muted.on_power, m.power_muted), (counts, !counts), "{n}");
            let rest = Reasons {
                on_power: true,
                ..muted
            };
            assert_eq!(rest, r, "nothing else changes");
        }
        // An old request in the file is no news to a new daemon.
        let mut m = Memory::default();
        assert!(m.mute(off(5), Power::Ac).on_power);
        // One that restarted remembers.
        let mut m = Memory {
            power_muted: true,
            ..Memory::default()
        };
        assert!(!m.mute(off(5), Power::Ac).on_power);
        // The switch for power was turned off in between.
        m.mute(NONE, Power::Ac);
        assert!(m.mute(PLUGGED, Power::Ac).on_power);
    }

    #[test]
    fn turning_it_off_ends_a_hold_at_once_even_if_it_would_wait() {
        for waiting in [false, true] {
            let mut m = owned();
            let mut i = waits(0, Power::Ac, true, true);
            i.reasons = m.mute(WAITS, i.power);
            assert_eq!(step(&mut m, &i).phase, Phase::Holding);
            if waiting {
                i.now_ms += 1_000;
                i.power = Power::Battery;
                i.reasons = m.mute(WAITS, i.power);
                assert_eq!(step(&mut m, &i).phase, Phase::Holding);
            }
            i.now_ms += 1_000;
            let ended = Reasons {
                off_at: Some(7),
                ..WAITS
            };
            i.reasons = m.mute(ended, i.power);
            let s = release_with_ack(&mut m, &i);
            assert_eq!(s.phase, Phase::Released, "{waiting}");
            assert_eq!(s.actions.last(), Some(&Action::SleepNow));
        }
    }

    #[test]
    fn a_time_that_passed_or_was_too_far_away_never_comes_back() {
        let at = |timer| Reasons {
            until: Some(100),
            timer,
            ..NONE
        };
        for first in [false, true] {
            let mut m = Memory::default();
            assert_eq!(m.mute(at(first), Power::Ac).timer, first);
            assert!(!m.mute(at(false), Power::Ac).timer);
            assert!(!m.mute(at(true), Power::Ac).timer, "the clock was set");
            let new = Reasons {
                until: Some(101),
                ..at(true)
            };
            assert!(m.mute(new, Power::Ac).timer);
        }
    }

    #[test]
    fn a_missing_power_reading_keeps_only_what_power_can_explain() {
        for (reasons, end, kept) in [
            (PLUGGED, PLUGGED, true),
            (ALWAYS, ALWAYS, true),
            (ALWAYS, NONE, false),
            (TIMER, NONE, false),
            (PLUGGED, NONE, false),
        ] {
            let mut m = owned();
            let mut i = inp(0, Power::Ac, true, true);
            i.reasons = reasons;
            step(&mut m, &i);
            i.now_ms = 1_000;
            i.power = Power::Unknown;
            i.reasons = end;
            let s = step(&mut m, &i);
            assert_eq!(s.actions.is_empty(), kept, "{reasons:?} {end:?}");
            assert!(!s.actions.contains(&Action::SleepNow));
        }
    }

    #[test]
    fn a_long_gap_in_the_power_reading_ends_no_hold_that_needs_no_power() {
        for reasons in [ALWAYS, TIMER] {
            for waiting in [false, true] {
                let mut m = owned();
                let mut i = waits(0, Power::Ac, true, true);
                step(&mut m, &i);
                if waiting {
                    // The wait after a power cut has already begun.
                    (i.now_ms, i.power) = (1_000, Power::Battery);
                    assert_eq!(step(&mut m, &i).phase, Phase::Holding);
                }
                i.power = Power::Unknown;
                i.reasons = Reasons {
                    linger_ms: OUT * 1000,
                    ..reasons
                };
                for _ in 0..3 * OUT {
                    i.now_ms += 1_000;
                    assert!(step(&mut m, &i).actions.is_empty(), "{waiting}");
                }
                i.power = Power::Battery;
                assert_eq!(step(&mut m, &i).phase, Phase::Holding);
            }
        }
    }

    #[test]
    fn a_chosen_hold_survives_unplugging_and_its_end_puts_a_closed_mac_to_sleep() {
        for (reasons, reason, end) in [
            (ALWAYS, Reason::On, PLUGGED),
            (ALWAYS, Reason::On, NONE),
            (TIMER, Reason::Timer, PLUGGED),
        ] {
            let mut m = owned();
            for (t, power) in [(0, Power::Ac), (1, Power::Battery)] {
                let mut i = inp(t, power, true, true);
                i.reasons = reasons;
                let s = step(&mut m, &i);
                assert_eq!((s.phase, s.display_hold), (Phase::Holding, Some(true)));
                assert!(!s.actions.contains(&Action::SetSleepDisabled(false)));
                assert_eq!(m.reason, Some(reason));
            }
            let mut i = inp(60, Power::Battery, true, true);
            i.reasons = end;
            let s = release_with_ack(&mut m, &i);
            assert_eq!(s.phase, Phase::Released);
            assert_eq!(s.actions.last(), Some(&Action::SleepNow));
        }
    }

    #[test]
    fn a_timer_that_ends_on_power_hands_over_without_a_gap() {
        let mut m = owned();
        let mut i = inp(0, Power::Ac, true, true);
        i.reasons = TIMER;
        step(&mut m, &i);
        assert_eq!(m.reason, Some(Reason::Timer));
        let s = step(&mut m, &inp(1, Power::Ac, true, true));
        assert_eq!((s.phase, m.reason), (Phase::Holding, Some(Reason::Ac)));
        assert!(s.actions.is_empty() && s.events.is_empty(), "{s:?}");
        // Without power, the same end releases.
        i.reasons = NONE;
        i.now_ms = 2_000;
        assert_eq!(release_with_ack(&mut m, &i).phase, Phase::Released);
    }

    #[test]
    fn switching_off_releases_on_power_too() {
        let mut m = owned();
        step(&mut m, &inp(0, Power::Ac, false, true));
        let mut i = inp(1, Power::Ac, false, true);
        i.reasons = NONE;
        let s = release_with_ack(&mut m, &i);
        assert_eq!(s.phase, Phase::Released);
        assert_eq!(s.display_hold, Some(false));
        assert!(!s.actions.contains(&Action::SleepNow));
        i.sleep_disabled = Some(false);
        i.now_ms += 60_000;
        assert!(step(&mut m, &i).actions.is_empty());
    }

    #[test]
    fn protection_outranks_every_choice() {
        for (percent, hot, phase) in [(19, false, Phase::BatteryLow), (80, true, Phase::Hot)] {
            let mut m = owned();
            let mut i = inp(0, Power::Battery, true, true);
            i.reasons = Reasons {
                timer: true,
                ..ALWAYS
            };
            assert_eq!(step(&mut m, &i).phase, Phase::Holding);
            i.now_ms = 1_000;
            i.battery.percent = Some(percent);
            i.hot = hot;
            let s = release_with_ack(&mut m, &i);
            assert_eq!(s.phase, phase);
            assert_eq!(s.actions.last(), Some(&Action::SleepNow));
        }
    }

    const FOUR_HOURS_MS: u64 = 4 * 3_600_000;

    /// Samples a hold on battery with the lid closed every five seconds.
    fn closed_for(m: &mut Memory, from_s: u64, seconds: u64) -> Vec<Event> {
        let mut events = Vec::new();
        for t in (from_s..from_s + seconds).step_by(5) {
            let mut i = inp(t, Power::Battery, true, m.owned);
            i.reasons = ALWAYS;
            events.extend(step(m, &i).events);
        }
        events
    }

    #[test]
    fn a_closed_mac_on_battery_stops_after_four_hours_until_opened_or_plugged_in() {
        let limit = 4 * 3_600;
        for reopen in [true, false] {
            let mut m = owned();
            let early = closed_for(&mut m, 0, limit - 60);
            assert!(!early.contains(&Event::ClosedLimit) && m.holding);
            // A sleep in between is not time spent awake.
            let mut woke = inp(limit * 3, Power::Battery, true, true);
            woke.reasons = ALWAYS;
            woke.slept = true;
            assert_eq!(step(&mut m, &woke).phase, Phase::Holding);
            let late = closed_for(&mut m, limit * 3 + 5, 120);
            assert!(late.contains(&Event::ClosedLimit), "{late:?}");
            assert!(m.limit && !m.holding);
            assert!(!closed_for(&mut m, limit * 3 + 200, 600).contains(&Event::ClosedLimit));
            assert!(!m.holding);
            let supply = if reopen { Power::Battery } else { Power::Ac };
            let mut i = inp(limit * 4, supply, !reopen, false);
            i.reasons = ALWAYS;
            // Power allows a hold at once. An open lid has to stay open.
            let first = step(&mut m, &i).phase;
            assert_eq!(first == Phase::Holding, !reopen, "{first:?}");
            assert!(m.limit);
            i.now_ms += CLOSED_RESET_MS;
            assert_eq!(step(&mut m, &i).phase, Phase::Holding);
            assert_eq!((m.closed_ms, m.limit), (0, false));
        }
    }

    #[test]
    fn the_chosen_limit_applies_at_once() {
        let mut m = owned();
        m.closed_ms = FOUR_HOURS_MS - 1_000;
        for (hours, phase) in [
            (8, Phase::Holding),
            (1, Phase::ClosedLimit),
            (8, Phase::Holding),
        ] {
            let mut i = inp(10, Power::Battery, true, m.owned);
            i.reasons = ALWAYS;
            i.closed_hours = hours;
            assert_eq!(step(&mut m, &i).phase, phase, "{hours}");
        }
    }

    #[test]
    fn a_stray_reading_does_not_restart_the_closed_count() {
        for (power, closed) in [(Power::Battery, false), (Power::Ac, true)] {
            for (spent, over) in [(FOUR_HOURS_MS / 2, false), (FOUR_HOURS_MS, true)] {
                let mut m = owned();
                closed_for(&mut m, 0, 10);
                m.closed_ms = spent;
                closed_for(&mut m, 10, 10);
                let limit = m.limit;
                assert_eq!(limit, over);
                let mut i = inp(20, power, closed, m.owned);
                i.reasons = ALWAYS;
                step(&mut m, &i);
                closed_for(&mut m, 21, 10);
                assert!(m.closed_ms >= spent && m.limit == limit);
                assert_eq!(m.holding, !limit);
            }
        }
    }

    #[test]
    fn a_flickering_supply_uses_up_the_closed_time() {
        let mut m = owned();
        for t in 0..100 {
            let power = [Power::Ac, Power::Battery][usize::from(t % 2 == 1)];
            let mut i = inp(t, power, true, true);
            i.reasons = ALWAYS;
            step(&mut m, &i);
        }
        assert_eq!(m.closed_ms, 49_000);
    }

    #[test]
    fn a_missing_reading_neither_counts_nor_forgives_closed_time() {
        let mut m = owned();
        closed_for(&mut m, 0, 600);
        let spent = m.closed_ms;
        assert!(spent > 500_000);
        for t in 600..1_200 {
            let mut i = inp(t, Power::Unknown, true, true);
            i.reasons = ALWAYS;
            step(&mut m, &i);
            assert_eq!(m.reason, Some(Reason::On));
        }
        assert_eq!(m.closed_ms, spent);
    }

    #[test]
    fn a_restart_keeps_only_a_hold_that_is_still_wanted() {
        let i = Inputs {
            reasons: Reasons {
                unlimited: true,
                ..NONE
            },
            battery: Battery {
                percent: Some(60),
                discharging: true,
            },
            ..inp(0, Power::Battery, true, true)
        };
        let releases = |i: &Inputs, last| owned().releases_on_stop(i, last);
        assert!(!releases(&i, Phase::Holding));
        assert!(releases(&i, Phase::ClosedLimit));
        assert!(releases(&Inputs { hot: true, ..i }, Phase::Holding));
        let low = Inputs {
            battery_floor: 61,
            ..i
        };
        assert!(releases(&low, Phase::Holding));
        // Unplugged in this very tick, turned on by that power alone.
        let unplugged = Inputs {
            reasons: PLUGGED,
            ..i
        };
        assert!(releases(&unplugged, Phase::Holding));
        assert!(!Memory::default().releases_on_stop(&i, Phase::Released));
    }
}
