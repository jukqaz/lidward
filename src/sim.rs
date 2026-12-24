//! Inputs of a dry run.

use crate::files;
use crate::state::Power;

/// Dry-run inputs that can change while the loop runs, so scenario tests can
/// close the lid, pull the cable or drain the battery on a Mac nobody
/// touches. `<run dir>/simulate` holds the lasting state, for example
/// `power=battery lid=closed battery=15 thermal=3`;
/// `<run dir>/simulate-once` is read once and deleted: `sd=0` (another tool
/// clears the flag) or `slept` (the Mac just woke from sleep).
#[derive(Default)]
pub struct Sim {
    pub power: Option<Power>,
    pub lid_closed: Option<bool>,
    pub battery: Option<u8>,
    pub thermal: Option<u64>,
    pub celsius: Option<i64>,
    pub amperage: Option<i64>,
    pub sd: Option<bool>,
    pub slept: bool,
}

impl Sim {
    pub fn read() -> Sim {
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
                ("celsius", n) => sim.celsius = n.parse().ok(),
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
