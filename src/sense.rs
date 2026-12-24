//! Turns readings that flicker into facts the policy can rely on, and carries
//! them over a restart.

use crate::conditions::{Conditions, Heat, HEAT_SECS};
use crate::files::Protection;
use crate::macos;
use crate::state::{Memory, Power};

/// How often the daemon reads the machine.
pub const TICK_MS: u64 = 1_000;
const RECOVERY_MS: u64 = 5 * TICK_MS;
const CHECKPOINT_MS: u64 = 5 * TICK_MS;
/// Losing this much of the closed-lid total in a crash is acceptable.
const CLOSED_CHECKPOINT_MS: u64 = 60_000;
/// At normal charge levels, ignore small fluctuations in current.
pub const DISCHARGE_MA: i64 = -150;
const DISCHARGE_SUSTAIN_MS: u64 = 30_000;
/// How long the last readable choice stands in for a file that can't be read.
const UNREADABLE_MS: u64 = 3_000;

/// Pause entry across brief dropouts or an isolated contrary reading.
/// Recovery requires continuous positive evidence, even across a restart.
#[derive(Default)]
pub struct Debounce {
    since: Option<u64>,
    paused: Option<(u64, u64)>,
    active: bool,
}

impl Debounce {
    pub fn update(&mut self, sample: Option<bool>, now: u64, need_ms: u64, slept: bool) -> bool {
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

    pub fn elapsed(&self, now: u64) -> u64 {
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

/// An update or a move to another folder takes far less.
const GONE_MS: u64 = 10 * 60_000;
/// Nobody depends on a closed Mac any more, and the screen had time to lock.
const OPEN_MS: u64 = 60_000;

/// Whether the app went to the Trash and its service has to go, too.
#[derive(Default)]
pub struct Abandoned {
    gone: Option<u64>,
    open: Option<u64>,
}

impl Abandoned {
    /// A dry run doesn't wait for the app to come back.
    pub fn update(&mut self, gone: bool, lid: Option<bool>, now: u64, dry: bool) -> bool {
        let lasts = |since: &mut Option<u64>, so: bool, need: u64| {
            *since = so.then(|| since.unwrap_or(now));
            since.is_some_and(|t| now.saturating_sub(t) >= need)
        };
        let gone = lasts(&mut self.gone, gone, if dry { 0 } else { GONE_MS });
        lasts(&mut self.open, lid == Some(false), OPEN_MS) && gone
    }
}

/// A temperature nobody could read again counts for this long.
pub const CELSIUS_MS: u64 = 5 * 60_000;

/// Whether heat with the lid closed has lasted long enough. With the lid open
/// macOS looks after it alone.
pub fn overheated(
    signal: &mut Debounce,
    heat: Heat,
    power: Power,
    lid: Option<bool>,
    chosen: &Conditions,
    now: u64,
    slept: bool,
) -> bool {
    let sample = match lid {
        Some(true) => chosen.too_hot(heat, power, signal.active),
        open => open,
    };
    signal.update(sample, now, HEAT_SECS * 1000, slept)
}

#[derive(Default)]
pub struct Drain {
    pub signal: Debounce,
    pub baseline: Option<u8>,
}

/// At low charge, persistent negative current outranks a stale charging
/// bit. Without current, require a measured drop before starting the timer.
pub fn discharging(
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
    pub fn restore(
        self,
        mem: &mut Memory,
        heat: &mut Debounce,
        drain: &mut Drain,
        now: u64,
        up: u64,
    ) {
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
        heat.resume(mem.hot, if fresh { self.heat_ms } else { 0 }, up);
        drain
            .signal
            .resume(mem.low, if fresh { self.drain_ms } else { 0 }, up);
    }

    pub fn checkpoint(&mut self, next: Self, stopping: bool) -> bool {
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
pub struct LastGood(Option<(Conditions, u64)>);

impl LastGood {
    pub fn or(&mut self, read: Result<Conditions, String>, now: u64) -> Result<Conditions, String> {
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
pub struct PowerProbe {
    last_external: Option<bool>,
    retry: bool,
}

impl PowerProbe {
    pub fn read(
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
pub fn confirm_power(source: Power, bat: macos::BatteryInfo) -> Power {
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::conditions::{Reason, Reasons};
    use crate::state::{self, Action, Battery, Inputs, Phase};

    const FLOOR: u8 = state::BATTERY_FLOOR;

    #[test]
    fn only_an_app_gone_for_minutes_and_an_open_lid_end_the_service() {
        let mut a = Abandoned::default();
        let open = Some(false);
        assert!(!a.update(true, open, 0, false));
        assert!(!a.update(true, open, GONE_MS - 1, false));
        // An update puts it back in between.
        assert!(!a.update(false, open, GONE_MS, false));
        assert!(!a.update(true, open, GONE_MS + 1, false));
        assert!(!a.update(true, open, 2 * GONE_MS, false));
        assert!(a.update(true, open, 2 * GONE_MS + 1, false));
        // Someone may be connected to a closed Mac, and a lid that just
        // opened still has to lock the screen.
        let later = 9 * GONE_MS;
        assert!(!a.update(true, Some(true), later, false));
        assert!(!a.update(true, None, later, false));
        assert!(!a.update(true, open, later, false));
        assert!(!a.update(true, open, later + OPEN_MS - 1, false));
        assert!(a.update(true, open, later + OPEN_MS, false));
        let mut dry = Abandoned::default();
        assert!(!dry.update(true, open, 5, true));
        assert!(dry.update(true, open, 5 + OPEN_MS, true));
    }

    #[derive(Default)]
    struct Hot(Debounce, Conditions);

    impl Hot {
        fn stops(
            &mut self,
            power: Power,
            lid: Option<bool>,
            pressure: Option<u64>,
            now: u64,
            slept: bool,
        ) -> bool {
            let heat = Heat {
                pressure,
                celsius: None,
            };
            overheated(&mut self.0, heat, power, lid, &self.1, now, slept)
        }

        fn reaches(&mut self, lid: bool, celsius: i64, sec: u64) -> bool {
            let heat = Heat {
                pressure: Some(0),
                celsius: Some(celsius),
            };
            let now = sec * 1000;
            overheated(&mut self.0, heat, Power::Ac, Some(lid), &self.1, now, false)
        }
    }

    fn plugged_in() -> Reasons {
        Conditions::plugged_in().reasons(0)
    }

    #[test]
    fn a_hot_battery_stops_after_a_minute_and_goes_on_three_degrees_below() {
        let mut t = Hot(
            Debounce::default(),
            Conditions {
                heat_stop: 45,
                ..Conditions::default()
            },
        );
        for sec in 0..=100 {
            assert!(!t.reaches(true, 44, sec));
        }
        assert!(!t.reaches(true, 45, 101));
        assert!(!t.reaches(true, 45, 160));
        assert!(t.reaches(true, 45, 161));
        for sec in 162..=200 {
            assert!(t.reaches(true, 42, sec), "still too warm to go on");
        }
        assert!(t.reaches(true, 41, 201));
        assert!(!t.reaches(true, 41, 206));
        // With the lid open macOS looks after the heat itself.
        for sec in 207..=300 {
            assert!(!t.reaches(false, 55, sec));
        }
    }

    #[test]
    fn protection_needs_continuous_entry_and_confirmed_recovery_even_after_wake() {
        for limit in [60_000, DISCHARGE_SUSTAIN_MS] {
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
            let mut t = Hot::default();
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
            let mut h = Debounce::default();
            let mut d = Drain::default();
            r.restore(&mut Memory::default(), &mut h, &mut d, now, now);
            assert_eq!(h.elapsed(now), if fresh { 48_000 } else { 0 });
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
            let mut h = Hot(h, Conditions::default());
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
        let mut t = Hot::default();
        let closed = Some(true);
        for sec in 0..=600 {
            let level = (sec % 60 != 59).then_some(3);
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
            let mut t = Hot::default();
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
                awake_closed: true,
                display: true,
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
    fn heat_limit_is_one_level_lower_on_battery_with_the_lid_closed() {
        for (power, lid, level, stops) in [
            (Power::Ac, true, 2, false),
            (Power::Ac, true, 3, true),
            (Power::Battery, true, 1, false),
            (Power::Battery, true, 2, true),
            (Power::Battery, false, 4, false),
            (Power::Unknown, true, 2, false),
        ] {
            let mut t = Hot::default();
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
            &mut Debounce::default(),
            &mut Drain::default(),
            0,
            0,
        );
        assert_eq!((mem.closed_ms, mem.closed_awake), (601_500, false));
        assert!(saved.checkpoint(at(0), false));
    }

    #[test]
    fn a_wait_goes_on_after_a_restart_and_ends_with_sleep() {
        let reasons = plugged_in();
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
            awake_closed: true,
            reasons,
            display: true,
            lock_on_open: false,
            hot: false,
            slept: false,
        };
        let mut saved = Protection::default();
        let waiting = Protection {
            held: Some(Reason::Ac),
            linger_ms: 4_000,
            ..Protection::default()
        };
        assert!(saved.checkpoint(waiting, false), "written at once");
        let later = |linger_ms| Protection {
            linger_ms,
            ..waiting
        };
        assert!(!saved.checkpoint(later(5_000), false), "but not each time");
        assert!(saved.checkpoint(later(6_000), true));
        let mut mem = Memory {
            owned: true,
            ..Memory::default()
        };
        let (mut heat, mut drain) = (Debounce::default(), Drain::default());
        saved.restore(&mut mem, &mut heat, &mut drain, i.now_ms, 0);
        for power in [Power::Ac, Power::Battery] {
            i.power = power;
            assert!(!mem.releases_on_stop(&i, Phase::Holding), "{power:?}");
        }
        i.now_ms += 1_000;
        assert_eq!(state::step(&mut mem, &i).phase, Phase::Holding);
        assert_eq!(mem.linger_left(&i), Some(13));
        i.now_ms += 13_000;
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
            let (mut heat, mut drain) = (Debounce::default(), Drain::default());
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
        let (mut heat, mut drain) = (Debounce::default(), Drain::default());
        saved.restore(&mut mem, &mut heat, &mut drain, 0, 0);
        assert!(mem.closed_awake && mem.power_muted);
        assert!(saved.checkpoint(Protection::default(), false));
    }
}
