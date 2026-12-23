//! What the user chose. The app and `lidward set` write one small file; the
//! daemon only reads it. Nothing stays awake unless asked to, and no value
//! can turn off the stop on overheating or an almost empty battery.

use crate::files;
use crate::state::{Power, BATTERY_FLOOR, CLOSED_HOURS};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::io;
use std::ops::RangeInclusive;

pub const FLOORS: RangeInclusive<u8> = 10..=50;
/// 0 is no limit.
pub const CLOSED_LIMITS: RangeInclusive<u8> = 0..=12;
pub const HEAT_WAITS: RangeInclusive<u8> = 15..=60;
pub const LINGER_MAX_S: u16 = 30 * 60;
pub const LOCK_AFTER_MAX_S: u16 = 60 * 60;
/// Also bounds a timer after the wall clock is set back.
pub const TIMER_MAX_S: i64 = 24 * 3600;
/// The app renews its answer every minute. One that stopped can't keep the
/// Mac awake for longer than this.
pub const MET_MAX_S: i64 = 5 * 60;

/// `Conditions::plugged_in` in the words that every version understands.
pub const PLUGGED_IN: &str = r#"{"power":true}"#;

/// What to do about heat with the lid closed. The power mode in System
/// Settings is the user's and stays as it is.
#[derive(
    Serialize,
    Deserialize,
    clap::ValueEnum,
    Clone,
    Copy,
    Debug,
    Default,
    PartialEq,
    Eq,
    PartialOrd,
    Ord,
)]
#[serde(rename_all = "lowercase")]
pub enum Heat {
    #[default]
    None,
    /// The app shows a notification
    Notify,
    /// Let the Mac sleep
    Stop,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(default)]
#[expect(
    clippy::struct_excessive_bools,
    reason = "each one is a switch in the settings"
)]
pub struct Conditions {
    /// Stay awake until this wall-clock second.
    pub until: Option<i64>,
    /// Stay awake until told otherwise.
    pub unlimited: bool,
    /// When the user last turned it off. Power that was connected then has to
    /// come back before it counts again.
    pub off_at: Option<i64>,
    /// Trigger: external power.
    pub on_power: bool,
    /// Triggers only the app can see, such as a running app. It answers for
    /// all of them at once with `met_until`; the daemon never learns more.
    pub others: bool,
    pub met_until: Option<i64>,
    /// Stay awake this much longer once the triggers end.
    pub linger_s: u16,
    /// Keep the display on, too.
    pub display: bool,
    /// Lock the screen when the lid opens on a Mac that stayed awake,
    pub lock_on_open: bool,
    /// if it was closed for at least this long.
    pub lock_after_s: u16,
    pub heat_warm: Heat,
    pub heat_hot: Heat,
    /// One level sooner on battery, where the Mac may be in a bag.
    pub heat_early: bool,
    pub heat_after_s: u8,
    pub battery_floor: u8,
    /// How long a closed Mac may stay awake on battery.
    pub closed_hours: u8,
}

/// Nothing is on until the user turns it on.
impl Default for Conditions {
    fn default() -> Self {
        Conditions {
            until: None,
            unlimited: false,
            off_at: None,
            on_power: false,
            others: false,
            met_until: None,
            linger_s: 0,
            display: true,
            lock_on_open: false,
            lock_after_s: 0,
            heat_warm: Heat::None,
            heat_hot: Heat::None,
            heat_early: true,
            heat_after_s: *HEAT_WAITS.end(),
            battery_floor: BATTERY_FLOOR,
            closed_hours: CLOSED_HOURS,
        }
    }
}

impl Conditions {
    /// What every version before 0.9 did without being asked.
    pub fn plugged_in() -> Self {
        Conditions {
            on_power: true,
            ..Conditions::default()
        }
    }

    /// In place of a file nobody can read: someone may depend on reaching a
    /// closed Mac on power, but nothing extends a hold on battery and the
    /// screen doesn't stay open.
    pub fn unreadable() -> Self {
        Conditions {
            lock_on_open: true,
            ..Conditions::plugged_in()
        }
    }

    pub fn parse(text: &str) -> Result<Self, String> {
        let mut fields: Map<String, Value> =
            serde_json::from_str(text).map_err(|e| e.to_string())?;
        if !fields.contains_key("on_power") {
            upgrade(&mut fields)?;
        }
        let names: Vec<_> = fields.keys().cloned().collect();
        let c: Conditions =
            serde_json::from_value(Value::Object(fields)).map_err(|e| e.to_string())?;
        let known = serde_json::to_value(c).map_err(|e| e.to_string())?;
        if let Some(name) = names.iter().find(|n| known.get(n).is_none()) {
            return Err(format!("unknown field {name}"));
        }
        for (name, value, range) in [
            ("battery_floor", c.battery_floor, FLOORS),
            ("closed_hours", c.closed_hours, CLOSED_LIMITS),
            ("heat_after_s", c.heat_after_s, HEAT_WAITS),
        ] {
            if !range.contains(&value) {
                return Err(format!("{name} must be {range:?}"));
            }
        }
        for (name, value, most) in [
            ("linger_s", c.linger_s, LINGER_MAX_S),
            ("lock_after_s", c.lock_after_s, LOCK_AFTER_MAX_S),
        ] {
            if value > most {
                return Err(format!("{name} must be at most {most}"));
            }
        }
        Ok(c)
    }

    pub fn load() -> Result<Self, String> {
        match files::read_small(&files::conditions_path()) {
            Ok(None) => Ok(Self::default()),
            Ok(Some(text)) => Self::parse(&text),
            Err(e) => Err(e.to_string()),
        }
    }

    pub fn save(&self) -> io::Result<()> {
        let data = serde_json::to_vec(self).map_err(io::Error::other)?;
        files::write_atomic(&files::conditions_path(), &data, 0o644, true)
    }

    /// The end of a running timer.
    pub fn timer(&self, now_s: i64) -> Option<i64> {
        self.until
            .filter(|t| (1..=TIMER_MAX_S).contains(&t.saturating_sub(now_s)))
    }

    pub fn reasons(&self, now_s: i64) -> Reasons {
        Reasons {
            until: self.until,
            timer: self.timer(now_s).is_some(),
            unlimited: self.unlimited,
            off_at: self.off_at,
            on_power: self.on_power,
            others: self.others,
            met: self
                .met_until
                .is_some_and(|t| (1..=MET_MAX_S).contains(&t.saturating_sub(now_s))),
            linger_ms: u64::from(self.linger_s) * 1000,
        }
    }

    /// What to do at this thermal pressure (0 to 4) with the lid closed. The
    /// Mac throttles hard from 3 on, and always stops there.
    pub fn heat(&self, pressure: u64, power: Power) -> Heat {
        let early = self.heat_early && power == Power::Battery && pressure > 0;
        match pressure + u64::from(early) {
            0 => Heat::None,
            1 => self.heat_warm,
            2 => self.heat_warm.max(self.heat_hot),
            _ => Heat::Stop,
        }
    }
}

/// Instead of the separate choices, 0.8 had one mode, and 0.6 a switch for
/// external power and one for tasks.
fn upgrade(fields: &mut Map<String, Value>) -> Result<(), String> {
    fields.remove("task");
    let power = match fields.remove("power") {
        None | Some(Value::Bool(true)) => "auto",
        Some(Value::Bool(false)) => "off",
        Some(_) => return Err("power must be true or false".into()),
    };
    let mode = fields.remove("mode").unwrap_or_else(|| power.into());
    let (on_power, unlimited) = match mode.as_str() {
        Some("off") => (false, false),
        Some("auto") => (true, false),
        Some("on") => (false, true),
        _ => return Err("mode must be off, auto or on".into()),
    };
    fields.insert("on_power".into(), on_power.into());
    fields.entry("unlimited").or_insert(unlimited.into());
    Ok(())
}

/// Why the Mac stays awake.
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Reason {
    Timer,
    /// Without an end.
    On,
    Ac,
    Trigger,
}

impl Reason {
    pub fn label(self) -> &'static str {
        match self {
            Reason::Timer => "timer",
            Reason::On => "on",
            Reason::Ac => "ac",
            Reason::Trigger => "trigger",
        }
    }
}

/// What the user asked for, as of now.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
#[expect(clippy::struct_excessive_bools, reason = "mirrors `Conditions`")]
pub struct Reasons {
    pub until: Option<i64>,
    /// That time is still to come.
    pub timer: bool,
    pub unlimited: bool,
    pub off_at: Option<i64>,
    pub on_power: bool,
    pub others: bool,
    /// One of the app's triggers is met.
    pub met: bool,
    pub linger_ms: u64,
}

impl Reasons {
    /// Why to hold on this supply. Unknown power never starts or ends a hold.
    pub fn on(self, power: Power) -> Option<Reason> {
        match power {
            Power::Unknown => None,
            _ if self.timer => Some(Reason::Timer),
            _ if self.unlimited => Some(Reason::On),
            _ => self.triggered(power),
        }
    }

    pub fn triggered(self, power: Power) -> Option<Reason> {
        match power {
            Power::Unknown => None,
            Power::Ac if self.on_power => Some(Reason::Ac),
            _ => (self.others && self.met).then_some(Reason::Trigger),
        }
    }

    /// Whether it holds on any supply, even an unknown one.
    pub fn regardless(self) -> bool {
        self.timer || self.unlimited || (self.others && self.met)
    }

    /// Whether the user still wants the trigger behind this reason.
    pub fn wants(self, reason: Reason) -> bool {
        match reason {
            Reason::Timer | Reason::On => false,
            Reason::Ac => self.on_power,
            Reason::Trigger => self.others,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    #[test]
    fn a_new_install_does_nothing_until_asked() {
        let c = Conditions::default();
        for power in [Power::Ac, Power::Battery, Power::Unknown] {
            assert_eq!(c.reasons(0).on(power), None);
            for pressure in 0..=1 {
                assert_eq!(c.heat(pressure, power), Heat::None);
            }
        }
        assert!(!c.lock_on_open && c.linger_s == 0);
        assert_eq!(Conditions::parse(PLUGGED_IN), Ok(Conditions::plugged_in()));
        assert_eq!(
            Conditions::plugged_in().reasons(0).on(Power::Ac),
            Some(Reason::Ac)
        );
    }

    #[test]
    fn a_file_from_an_earlier_version_keeps_the_choice() {
        for (old, on_power, unlimited) in [
            (
                r#"{"mode":"auto","until":null,"battery_floor":30}"#,
                true,
                false,
            ),
            (
                r#"{"mode":"off","battery_floor":30,"closed_hours":4}"#,
                false,
                false,
            ),
            (
                r#"{"mode":"on","power":false,"battery_floor":30}"#,
                false,
                true,
            ),
            (
                r#"{"power":true,"task":false,"battery_floor":30}"#,
                true,
                false,
            ),
            (
                r#"{"power":false,"task":true,"battery_floor":30}"#,
                false,
                false,
            ),
            (r#"{"battery_floor":30}"#, true, false),
        ] {
            let c = Conditions::parse(old).unwrap();
            assert_eq!((c.on_power, c.unlimited), (on_power, unlimited), "{old}");
            let rest = Conditions {
                on_power,
                unlimited,
                battery_floor: 30,
                ..Conditions::default()
            };
            assert_eq!(c, rest, "nothing else turns on by itself");
            let saved = serde_json::to_string(&c).unwrap();
            for old in ["\"mode\"", "\"power\"", "\"task\""] {
                assert!(!saved.contains(old), "{saved}");
            }
            assert_eq!(Conditions::parse(&saved).unwrap(), c);
        }
    }

    #[test]
    fn unsafe_or_unknown_values_are_rejected() {
        for bad in [
            "",
            r#"{"battery_floor":0}"#,
            r#"{"battery_floor":9}"#,
            r#"{"battery_floor":51}"#,
            r#"{"battery_floor":null}"#,
            r#"{"closed_hours":13}"#,
            r#"{"closed_hours":-1}"#,
            r#"{"heat_after_s":14}"#,
            r#"{"heat_after_s":61}"#,
            r#"{"heat_warm":"saver"}"#,
            r#"{"heat_hot":"fan"}"#,
            r#"{"linger_s":1801}"#,
            r#"{"lock_after_s":3601}"#,
            r#"{"until":"tomorrow"}"#,
            r#"{"on_power":1}"#,
            r#"{"power":1}"#,
            r#"{"mode":"always"}"#,
            r#"{"mode":"On"}"#,
            r#"{"always":true}"#,
            r#"{"on_power":true,"auto":true}"#,
            r#"{"on_power":true,"mode":"on"}"#,
        ] {
            assert!(Conditions::parse(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn a_timer_ends_on_time_and_never_outlives_a_day() {
        let c = Conditions {
            until: Some(1_000),
            ..Conditions::default()
        };
        assert_eq!(c.timer(999), Some(1_000));
        assert_eq!(c.timer(1_000), None);
        assert_eq!(c.timer(1_000 - TIMER_MAX_S), Some(1_000));
        assert_eq!(c.timer(999 - TIMER_MAX_S), None);
        let forever = Conditions {
            until: Some(i64::MAX),
            ..c
        };
        assert_eq!(forever.timer(i64::MIN), None);
        assert_eq!(forever.timer(0), None);
    }

    #[test]
    fn the_app_answers_for_minutes_at_most() {
        let met = |until, now| {
            let c = Conditions {
                met_until: until,
                ..Conditions::default()
            };
            c.reasons(now).met
        };
        assert!(met(Some(1_000), 999) && met(Some(1_000), 1_000 - MET_MAX_S));
        assert!(!met(Some(1_000), 1_000) && !met(Some(1_000), 999 - MET_MAX_S));
        assert!(!met(None, 0) && !met(Some(i64::MAX), i64::MIN));
    }

    #[test]
    fn a_chosen_time_outranks_the_triggers_and_then_gives_way_to_them() {
        let plugged = Conditions::plugged_in();
        for (c, ac, battery) in [
            (Conditions::default(), None, None),
            (plugged, Some(Reason::Ac), None),
            (
                Conditions {
                    unlimited: true,
                    ..plugged
                },
                Some(Reason::On),
                Some(Reason::On),
            ),
        ] {
            let c = Conditions {
                until: Some(1_000),
                ..c
            };
            let on = |now, power| c.reasons(now).on(power);
            for power in [Power::Ac, Power::Battery] {
                assert_eq!(on(999, power), Some(Reason::Timer));
            }
            assert_eq!(on(1_000, Power::Ac), ac);
            assert_eq!(on(1_000, Power::Battery), battery);
            assert_eq!(on(999, Power::Unknown), None);
            assert_eq!(on(1_000, Power::Unknown), None);
        }
    }

    #[test]
    fn any_trigger_is_enough() {
        // on_power, others, then: AC and met, AC, met on battery, neither
        for (on_power, others, expected) in [
            (
                true,
                false,
                [Some(Reason::Ac), Some(Reason::Ac), None, None],
            ),
            (
                false,
                true,
                [Some(Reason::Trigger), None, Some(Reason::Trigger), None],
            ),
            (
                true,
                true,
                [
                    Some(Reason::Ac),
                    Some(Reason::Ac),
                    Some(Reason::Trigger),
                    None,
                ],
            ),
            (false, false, [None; 4]),
        ] {
            let samples = [
                (Power::Ac, true),
                (Power::Ac, false),
                (Power::Battery, true),
                (Power::Battery, false),
            ];
            for ((power, met), want) in samples.into_iter().zip(expected) {
                let r = Reasons {
                    on_power,
                    others,
                    met,
                    ..Reasons::default()
                };
                assert_eq!(r.on(power), want, "{r:?} {power:?}");
                assert_eq!(r.on(Power::Unknown), None);
            }
        }
    }

    #[test]
    fn heat_is_handled_by_level_and_always_stops_at_the_top() {
        use Heat::{None, Notify, Stop};
        let c = Conditions {
            heat_hot: Notify,
            ..Conditions::default()
        };
        let on = |c: &Conditions, power| [0, 1, 2, 3, 4].map(|p| c.heat(p, power));
        let plugged = [None, None, Notify, Stop, Stop];
        assert_eq!(on(&c, Power::Ac), plugged);
        assert_eq!(on(&c, Power::Unknown), plugged);
        assert_eq!(on(&c, Power::Battery), [None, Notify, Stop, Stop, Stop]);
        let late = Conditions {
            heat_early: false,
            ..c
        };
        assert_eq!(on(&late, Power::Battery), plugged);
        // Getting hotter never does less.
        let odd = Conditions {
            heat_warm: Stop,
            ..late
        };
        assert_eq!(on(&odd, Power::Ac), [None, Stop, Stop, Stop, Stop]);
    }

    fn heat() -> impl Strategy<Value = Heat> {
        prop::sample::select(vec![Heat::None, Heat::Notify, Heat::Stop])
    }

    proptest! {
        #[test]
        fn accepted_files_round_trip(
            (until, off_at, met_until) in any::<(Option<i64>, Option<i64>, Option<i64>)>(),
            (unlimited, on_power, others) in any::<(bool, bool, bool)>(),
            (display, lock_on_open, heat_early) in any::<(bool, bool, bool)>(),
            linger_s in 0..=LINGER_MAX_S, lock_after_s in 0..=LOCK_AFTER_MAX_S,
            heat_warm in heat(), heat_hot in heat(), heat_after_s in HEAT_WAITS,
            battery_floor in FLOORS, closed_hours in CLOSED_LIMITS,
            noise in "\\PC{0,80}",
        ) {
            let c = Conditions {
                until, unlimited, off_at, on_power, others, met_until, linger_s, display,
                lock_on_open, lock_after_s, heat_warm, heat_hot, heat_early, heat_after_s,
                battery_floor, closed_hours,
            };
            let text = serde_json::to_string(&c).unwrap();
            prop_assert_eq!(Conditions::parse(&text).unwrap(), c);
            for power in [Power::Ac, Power::Battery, Power::Unknown] {
                prop_assert_eq!(c.heat(3, power), Heat::Stop);
            }
            if let Ok(parsed) = Conditions::parse(&noise) {
                prop_assert!(FLOORS.contains(&parsed.battery_floor));
                prop_assert!(CLOSED_LIMITS.contains(&parsed.closed_hours));
            }
        }
    }
}
