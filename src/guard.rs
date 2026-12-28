//! The safety net: a job of its own that looks after a daemon that went silent.

use crate::conditions::Conditions;
use crate::daemon::{finish_release, yes_no};
use crate::files::{self, Owner};
use crate::logging::{self, complain};
use crate::macos;
use crate::sense::{confirm_power, DISCHARGE_MA, TICK_MS};
use crate::state::Power;
use serde_json::{Map, Value};
use std::time::Duration;

#[derive(serde::Serialize, serde::Deserialize, Default)]
struct GuardState {
    last_kick: i64,
    last_warn: i64,
}

impl GuardState {
    fn save(&self) -> std::io::Result<()> {
        let data = serde_json::to_vec(self)?;
        files::write_atomic(&files::guard_state_path(), &data, 0o644, false)
    }
}

fn due(now: i64, last: i64, interval: i64) -> bool {
    // A future timestamp after a clock correction must not suppress recovery.
    !(0..interval).contains(&now.saturating_sub(last))
}

/// A separate launchd job, run every minute. If the daemon stopped reporting,
/// ask launchd to restart it, and on battery release the flag lidward set so a
/// dead daemon can never keep a Mac awake in a bag.
pub fn run() -> i32 {
    if !nix::unistd::geteuid().is_root() {
        complain!("lidward guard runs as root under launchd");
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
        // On a full disk a healthy daemon can't report either. Restarting it
        // every minute would start its heat and time limits over. One that
        // hangs ends itself.
        if gs.save().is_err() {
            return;
        }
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
            && (due(now, gs.last_kick, 300)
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
    } else if due(now, gs.last_warn, 1800) {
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
    if due(now, gs.last_kick, 300) && !reporting() {
        restart(&mut gs);
    }

    let _ = gs.save();
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn backoff_cannot_stall_after_a_clock_reset() {
        assert!(due(100, 3600, 300));
        assert!(!due(399, 100, 300));
        assert!(due(400, 100, 300));
        assert!(due(100, i64::MIN, 1800));
        assert!(due(100, i64::MAX, 1800));
    }
}
