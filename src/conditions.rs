//! What the user chose. The app and `lidward set` write one small file; the
//! daemon only reads it. Nothing stays awake unless asked to, and no value
//! can turn off the stop on overheating or an almost empty battery.

use crate::files;
use crate::state::{Power, BATTERY_FLOOR, CLOSED_HOURS};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::io;
use std::ops::RangeInclusive;

pub const FLOORS: RangeInclusive<i64> = 10..=50;
/// 0 is no limit.
pub const CLOSED_LIMITS: RangeInclusive<i64> = 0..=12;
/// Battery temperature in °C.
pub const HEAT_STOPS: RangeInclusive<i64> = 40..=55;
/// How long the heat has to last.
pub const HEAT_SECS: u64 = 60;
/// How long a hold outlasts the power, in seconds.
pub const POWER_WAITS: RangeInclusive<i64> = 0..=600;
/// The thermal pressure at which macOS itself calls the Mac overheated. It
/// ends a hold whatever the battery's temperature is.
pub const OVERHEATED: u64 = 3;
/// How much sooner a closed Mac stops on battery, in °C.
pub const SOONER: i64 = 5;
/// How far it has to cool down again, so a reading at the limit can't flap.
const COOLED: i64 = 3;
/// Also bounds a timer after the wall clock is set back.
pub const TIMER_MAX_S: i64 = 24 * 3600;

/// How hot the Mac is, as far as it can be read.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Heat {
    /// What macOS reports, 0 to 4.
    pub pressure: Option<u64>,
    /// Of the battery.
    pub celsius: Option<i64>,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(default)]
pub struct Conditions {
    /// Stay awake until this wall-clock second.
    pub until: Option<i64>,
    /// Stay awake until told otherwise.
    pub unlimited: bool,
    /// When the user last turned it off. Power that was connected then has to
    /// come back before it counts again.
    pub off_at: Option<i64>,
    /// Turn on by itself while external power is connected.
    pub on_power: bool,
    /// Stay awake with the lid closed, too.
    pub awake_closed: bool,
    /// Keep the display on, too.
    pub display: bool,
    /// Lock the screen when the lid opens on a Mac that stayed awake.
    pub lock_on_open: bool,
    /// The battery temperature in °C that ends a hold with the lid closed. On
    /// battery it is `SOONER` less.
    pub heat_stop: u8,
    /// How long to stay awake after the power is gone, in seconds.
    pub power_wait: u16,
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
            awake_closed: true,
            display: true,
            lock_on_open: false,
            heat_stop: 50,
            power_wait: 20,
            battery_floor: BATTERY_FLOOR,
            closed_hours: CLOSED_HOURS,
        }
    }
}

impl Conditions {
    /// On by itself while external power is connected.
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
        let fields: Map<String, Value> = serde_json::from_str(text).map_err(|e| e.to_string())?;
        let names: Vec<_> = fields.keys().cloned().collect();
        let c: Conditions =
            serde_json::from_value(Value::Object(fields)).map_err(|e| e.to_string())?;
        let known = serde_json::to_value(c).map_err(|e| e.to_string())?;
        if let Some(name) = names.iter().find(|n| known.get(n).is_none()) {
            return Err(format!("unknown field {name}"));
        }
        for (name, value, range) in [
            ("battery_floor", c.battery_floor.into(), FLOORS),
            ("closed_hours", c.closed_hours.into(), CLOSED_LIMITS),
            ("heat_stop", c.heat_stop.into(), HEAT_STOPS),
            ("power_wait", c.power_wait.into(), POWER_WAITS),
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
            until: self.until,
            timer: self.timer(now_s).is_some(),
            unlimited: self.unlimited,
            off_at: self.off_at,
            on_power: self.on_power,
            linger_ms: u64::from(self.power_wait) * 1000,
        }
    }

    /// Whether a closed Mac is too hot, or still is after a stop. On battery,
    /// where it may be in a bag, both signals count sooner.
    pub fn too_hot(&self, heat: Heat, power: Power, stopped: bool) -> Option<bool> {
        let sooner = power == Power::Battery;
        let limit = i64::from(self.heat_stop)
            - if sooner { SOONER } else { 0 }
            - if stopped { COOLED } else { 0 };
        if heat.celsius.is_some_and(|c| c >= limit) {
            return Some(true);
        }
        heat.pressure.map(|p| p >= OVERHEATED - u64::from(sooner))
    }
}

/// Why the Mac stays awake.
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Reason {
    Timer,
    /// Without an end.
    On,
    Ac,
}

impl Reason {
    pub fn label(self) -> &'static str {
        match self {
            Reason::Timer => "timer",
            Reason::On => "on",
            Reason::Ac => "ac",
        }
    }
}

/// What the user asked for, as of now.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Reasons {
    pub until: Option<i64>,
    /// That time is still to come.
    pub timer: bool,
    pub unlimited: bool,
    pub off_at: Option<i64>,
    pub on_power: bool,
    pub linger_ms: u64,
}

impl Reasons {
    /// Why to hold on this supply. Unknown power never starts or ends a hold.
    pub fn on(self, power: Power) -> Option<Reason> {
        match power {
            Power::Unknown => None,
            _ if self.timer => Some(Reason::Timer),
            _ if self.unlimited => Some(Reason::On),
            _ => (power == Power::Ac && self.on_power).then_some(Reason::Ac),
        }
    }

    /// Whether the user ever asked for anything.
    pub fn used(self) -> bool {
        self.on_power || self.unlimited || self.until.is_some() || self.off_at.is_some()
    }

    /// Turned on by hand: it holds on any supply, even an unknown one.
    pub fn by_hand(self) -> bool {
        self.timer || self.unlimited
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
        }
        assert!(!c.lock_on_open && c.awake_closed && c.heat_stop == 50);
        assert_eq!(
            Conditions::plugged_in().reasons(0).on(Power::Ac),
            Some(Reason::Ac)
        );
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
            r#"{"heat_stop":0}"#,
            r#"{"heat_stop":39}"#,
            r#"{"heat_stop":56}"#,
            r#"{"power_wait":601}"#,
            r#"{"until":"tomorrow"}"#,
            r#"{"on_power":1}"#,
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
    fn a_chosen_time_outranks_power_and_then_gives_way_to_it() {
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
    fn heat_stops_at_the_chosen_temperature_and_sooner_on_battery() {
        let at = |c: &Conditions, power, celsius, pressure, stopped| {
            let heat = Heat {
                pressure: Some(pressure),
                celsius,
            };
            c.too_hot(heat, power, stopped) == Some(true)
        };
        let c = Conditions::default();
        for (power, limit, pressure) in [
            (Power::Ac, 50, 3),
            (Power::Unknown, 50, 3),
            (Power::Battery, 45, 2),
        ] {
            assert!(!at(&c, power, Some(limit - 1), 0, false));
            assert!(at(&c, power, Some(limit), 0, false));
            // It has to cool down by three degrees.
            assert!(at(&c, power, Some(limit - 3), 0, true));
            assert!(!at(&c, power, Some(limit - 4), 0, true));
            // macOS outranks the temperature, also without one.
            for celsius in [None, Some(20)] {
                assert!(!at(&c, power, celsius, pressure - 1, false));
                assert!(at(&c, power, celsius, pressure, false));
            }
        }
        let only = |celsius| Heat {
            pressure: None,
            celsius: Some(celsius),
        };
        assert_eq!(c.too_hot(only(50), Power::Ac, false), Some(true));
        assert_eq!(c.too_hot(only(49), Power::Ac, false), None);
    }

    proptest! {
        #[test]
        fn accepted_files_round_trip(
            (until, off_at) in any::<(Option<i64>, Option<i64>)>(),
            (unlimited, on_power, awake_closed) in any::<(bool, bool, bool)>(),
            (display, lock_on_open) in any::<(bool, bool)>(),
            (heat_stop, power_wait) in (40..=55u8, 0..=600u16),
            battery_floor in 10..=50u8, closed_hours in 0..=12u8,
            noise in "\\PC{0,80}",
        ) {
            let c = Conditions {
                until, unlimited, off_at, on_power, awake_closed, display, lock_on_open,
                heat_stop, power_wait, battery_floor, closed_hours,
            };
            let text = serde_json::to_string(&c).unwrap();
            prop_assert_eq!(Conditions::parse(&text).unwrap(), c);
            for power in [Power::Ac, Power::Battery, Power::Unknown] {
                let heat = Heat { pressure: Some(OVERHEATED), celsius: None };
                prop_assert_eq!(c.too_hot(heat, power, false), Some(true));
            }
            if let Ok(parsed) = Conditions::parse(&noise) {
                prop_assert!(FLOORS.contains(&parsed.battery_floor.into()));
                prop_assert!(CLOSED_LIMITS.contains(&parsed.closed_hours.into()));
            }
        }
    }
}
