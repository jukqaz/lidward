//! When to stay awake: one lasting choice, and a timer that outranks it for a
//! while. The app and `lidward set` write one small file; the daemon only
//! reads it and never changes the choice. A missing file means automatic, and
//! no value can turn off the battery, heat or closed-lid limits.

use crate::files;
use crate::state::{Power, BATTERY_FLOOR, CLOSED_HOURS};
use serde::{Deserialize, Serialize};
use std::io;
use std::ops::RangeInclusive;

pub const FLOORS: RangeInclusive<u8> = 10..=50;
pub const CLOSED_LIMITS: RangeInclusive<u8> = 1..=12;
/// Also bounds a timer after the wall clock is set back.
pub const TIMER_MAX_S: i64 = 24 * 3600;

/// The lasting choice. Only the user changes it.
#[derive(Serialize, Deserialize, clap::ValueEnum, Clone, Copy, Debug, Default, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Mode {
    /// Sleep as usual
    Off,
    /// Stay awake while external power is connected
    #[default]
    Auto,
    /// Stay awake on battery too
    On,
}

impl Mode {
    pub fn label(self) -> &'static str {
        match self {
            Mode::Off => "off",
            Mode::Auto => "auto",
            Mode::On => "on",
        }
    }
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(from = "Saved")]
pub struct Conditions {
    pub mode: Mode,
    /// Stay awake until this wall-clock second, whatever the mode.
    pub until: Option<i64>,
    pub battery_floor: u8,
    /// How long a closed Mac may stay awake on battery.
    pub closed_hours: u8,
    /// Lock the screen when the lid opens on a Mac that stayed awake.
    pub lock_on_open: bool,
}

/// The file as written by this version or by 0.6, which had one switch for
/// external power instead of a mode, and one for running tasks.
#[derive(Deserialize)]
#[serde(default, deny_unknown_fields)]
struct Saved {
    mode: Option<Mode>,
    power: bool,
    /// Accepted from 0.6 and ignored.
    task: bool,
    until: Option<i64>,
    battery_floor: u8,
    closed_hours: u8,
    lock_on_open: bool,
}

impl Default for Saved {
    fn default() -> Self {
        Saved {
            mode: None,
            power: true,
            task: false,
            until: None,
            battery_floor: BATTERY_FLOOR,
            closed_hours: CLOSED_HOURS,
            lock_on_open: true,
        }
    }
}

impl From<Saved> for Conditions {
    fn from(s: Saved) -> Self {
        let previous = if s.power { Mode::Auto } else { Mode::Off };
        Conditions {
            mode: s.mode.unwrap_or(previous),
            until: s.until,
            battery_floor: s.battery_floor,
            closed_hours: s.closed_hours,
            lock_on_open: s.lock_on_open,
        }
    }
}

impl Default for Conditions {
    fn default() -> Self {
        Saved::default().into()
    }
}

impl Conditions {
    pub fn parse(text: &str) -> Result<Self, String> {
        let c: Conditions = serde_json::from_str(text).map_err(|e| e.to_string())?;
        for (name, value, range) in [
            ("battery_floor", c.battery_floor, FLOORS),
            ("closed_hours", c.closed_hours, CLOSED_LIMITS),
        ] {
            if !range.contains(&value) {
                return Err(format!("{name} must be {range:?}"));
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
            mode: self.mode,
            timer: self.timer(now_s).is_some(),
        }
    }
}

/// What the user asked for, as of now.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Reasons {
    pub mode: Mode,
    pub timer: bool,
}

impl Reasons {
    /// Why to hold on this supply. Unknown power never starts or ends a hold.
    pub fn on(self, power: Power) -> Option<&'static str> {
        match (power, self.mode) {
            (Power::Unknown, _) => None,
            _ if self.timer => Some("timer"),
            (_, Mode::On) => Some("on"),
            (Power::Ac, Mode::Auto) => Some("ac"),
            _ => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    #[test]
    fn defaults_match_the_service_without_a_file() {
        let c = Conditions::parse("{}").unwrap();
        assert_eq!(c, Conditions::default());
        assert_eq!((c.mode, c.until), (Mode::Auto, None));
        assert_eq!((c.battery_floor, c.closed_hours), (20, 4));
        assert!(c.lock_on_open, "a file from 0.8 has no lock setting either");
    }

    #[test]
    fn a_file_from_the_previous_version_keeps_the_choice() {
        for (old, mode) in [
            (
                r#"{"power":true,"task":false,"until":null,"battery_floor":30}"#,
                Mode::Auto,
            ),
            (
                r#"{"power":false,"task":true,"until":null,"battery_floor":30}"#,
                Mode::Off,
            ),
            (r#"{"power":false,"battery_floor":30}"#, Mode::Off),
            (
                r#"{"mode":"on","power":false,"battery_floor":30}"#,
                Mode::On,
            ),
        ] {
            let c = Conditions::parse(old).unwrap();
            assert_eq!((c.mode, c.battery_floor), (mode, 30), "{old}");
            assert_eq!(c.closed_hours, CLOSED_HOURS);
            let saved = serde_json::to_string(&c).unwrap();
            assert!(!saved.contains("power") && !saved.contains("task"));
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
            r#"{"closed_hours":0}"#,
            r#"{"closed_hours":13}"#,
            r#"{"until":"tomorrow"}"#,
            r#"{"power":1}"#,
            r#"{"mode":"always"}"#,
            r#"{"mode":"On"}"#,
            r#"{"always":true}"#,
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
    fn a_timer_outranks_the_mode_and_then_gives_way_to_it() {
        for (mode, ac, battery) in [
            (Mode::Off, None, None),
            (Mode::Auto, Some("ac"), None),
            (Mode::On, Some("on"), Some("on")),
        ] {
            let c = Conditions {
                mode,
                until: Some(1_000),
                ..Conditions::default()
            };
            let on = |now, power| c.reasons(now).on(power);
            for power in [Power::Ac, Power::Battery] {
                assert_eq!(on(999, power), Some("timer"));
            }
            assert_eq!(on(1_000, Power::Ac), ac);
            assert_eq!(on(1_000, Power::Battery), battery);
            assert_eq!(on(999, Power::Unknown), None);
            assert_eq!(on(1_000, Power::Unknown), None);
        }
    }

    proptest! {
        #[test]
        fn accepted_files_round_trip(mode in prop::sample::select(vec![Mode::Off, Mode::Auto, Mode::On]),
            until in any::<Option<i64>>(), battery_floor in FLOORS,
            closed_hours in CLOSED_LIMITS, lock_on_open: bool, noise in "\\PC{0,80}") {
            let c = Conditions { mode, until, battery_floor, closed_hours, lock_on_open };
            let text = serde_json::to_string(&c).unwrap();
            prop_assert_eq!(Conditions::parse(&text).unwrap(), c);
            if let Ok(parsed) = Conditions::parse(&noise) {
                prop_assert!(FLOORS.contains(&parsed.battery_floor));
                prop_assert!(CLOSED_LIMITS.contains(&parsed.closed_hours));
            }
        }
    }
}
