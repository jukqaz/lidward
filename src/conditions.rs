//! When to stay awake: one switch for external power, and a task or a timer
//! for battery. The app and `lidward set` write one small file; the
//! daemon only reads it. A missing file means external power only, and no
//! value can turn off the battery, heat or closed-lid limits.
//!
//! The app also reports a coding agent at work in a second file, because
//! agents rarely ask macOS to stay awake. Only a recent report counts.

use crate::files;
use crate::state::{Power, BATTERY_FLOOR};
use serde::{Deserialize, Serialize};
use std::io;
use std::ops::RangeInclusive;

pub const FLOORS: RangeInclusive<u8> = 10..=50;
/// Also bounds a timer after the wall clock is set back.
pub const TIMER_MAX_S: i64 = 24 * 3600;

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(default, deny_unknown_fields)]
pub struct Conditions {
    /// While external power is connected.
    pub power: bool,
    /// On battery, while a coding agent works or a command-line tool asks
    /// macOS to stay awake.
    pub task: bool,
    /// On battery, until this wall-clock second.
    pub until: Option<i64>,
    pub battery_floor: u8,
}

impl Default for Conditions {
    fn default() -> Self {
        Conditions {
            power: true,
            task: false,
            until: None,
            battery_floor: BATTERY_FLOOR,
        }
    }
}

impl Conditions {
    pub fn parse(text: &str) -> Result<Self, String> {
        let c: Conditions = serde_json::from_str(text).map_err(|e| e.to_string())?;
        if FLOORS.contains(&c.battery_floor) {
            Ok(c)
        } else {
            Err(format!(
                "battery_floor must be {} to {}",
                FLOORS.start(),
                FLOORS.end()
            ))
        }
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

    /// Names of the conditions that are switched on, for the status file.
    pub fn enabled(&self, now_s: i64) -> Vec<String> {
        [
            ("ac", self.power),
            ("task", self.task),
            ("timer", self.timer(now_s).is_some()),
        ]
        .into_iter()
        .filter(|(_, on)| *on)
        .map(|(name, _)| name.to_string())
        .collect()
    }
}

/// A coding agent at work, as the app last saw it.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Working {
    name: String,
    at: i64,
}

/// The app looks every 10 s. A report from the future or from an app that
/// stopped must not keep the Mac awake.
const REPORT_MAX_AGE_S: i64 = 30;

fn parse_working(text: &str, now_s: i64) -> Option<String> {
    let w: Working = serde_json::from_str(text).ok()?;
    let recent = (0..=REPORT_MAX_AGE_S).contains(&now_s.saturating_sub(w.at));
    let shown = (1..=32).contains(&w.name.chars().count()) && !w.name.contains(char::is_control);
    (recent && shown).then_some(w.name)
}

pub fn working_agent(now_s: i64) -> Option<String> {
    let text = files::read_small(&files::working_path()).ok()??;
    parse_working(&text, now_s)
}

/// Conditions that are true right now.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Reasons {
    pub power: bool,
    pub task: bool,
    pub timer: bool,
}

impl Reasons {
    /// Why to hold on this supply. Unknown power never starts or ends a hold.
    pub fn on(self, power: Power) -> Option<&'static str> {
        match power {
            Power::Ac if self.power => Some("ac"),
            Power::Battery if self.task => Some("task"),
            Power::Battery if self.timer => Some("timer"),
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
        assert_eq!(c.enabled(0), ["ac"]);
        assert_eq!(c.battery_floor, 20);
    }

    #[test]
    fn unsafe_or_unknown_values_are_rejected() {
        for bad in [
            "",
            r#"{"battery_floor":0}"#,
            r#"{"battery_floor":9}"#,
            r#"{"battery_floor":51}"#,
            r#"{"battery_floor":null}"#,
            r#"{"until":"tomorrow"}"#,
            r#"{"power":1}"#,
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
    fn only_a_recent_plain_report_names_an_agent() {
        let at = |name: &str, at: i64| format!(r#"{{"name":"{name}","at":{at}}}"#);
        for age in [0, 30] {
            let found = parse_working(&at("Claude Code", 1_000 - age), 1_000);
            assert_eq!(found.as_deref(), Some("Claude Code"), "{age}");
        }
        for bad in [
            at("Codex", 969),
            at("Codex", 1_001),
            at("Codex", i64::MIN),
            at("", 1_000),
            at(&"x".repeat(33), 1_000),
            at("a\\nb", 1_000),
            r#"{"name":null,"at":1000}"#.into(),
            r#"{"name":"Codex","at":1000,"until":1}"#.into(),
            String::new(),
        ] {
            assert_eq!(parse_working(&bad, 1_000), None, "{bad}");
        }
    }

    #[test]
    fn each_supply_follows_its_own_choice() {
        let all = Reasons {
            power: true,
            task: true,
            timer: true,
        };
        let power = Reasons {
            power: true,
            ..Reasons::default()
        };
        assert_eq!(all.on(Power::Ac), Some("ac"));
        assert_eq!(all.on(Power::Battery), Some("task"));
        assert_eq!(all.on(Power::Unknown), None);
        assert_eq!(power.on(Power::Battery), None);
        let battery = Reasons {
            power: false,
            ..all
        };
        assert_eq!(battery.on(Power::Battery), Some("task"));
        assert_eq!(battery.on(Power::Ac), None);
        assert_eq!(Reasons::default().on(Power::Ac), None);
    }

    proptest! {
        #[test]
        fn accepted_files_round_trip(power in any::<bool>(), task in any::<bool>(),
            until in any::<Option<i64>>(), battery_floor in FLOORS, noise in "\\PC{0,80}") {
            let c = Conditions { power, task, until, battery_floor };
            let text = serde_json::to_string(&c).unwrap();
            prop_assert_eq!(Conditions::parse(&text).unwrap(), c);
            if let Ok(parsed) = Conditions::parse(&noise) {
                prop_assert!(FLOORS.contains(&parsed.battery_floor));
            }
        }
    }
}
