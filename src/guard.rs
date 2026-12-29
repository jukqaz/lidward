use crate::conditions::Conditions;
use crate::daemon::{finish_release, yes_no};
use crate::files::{self, Owner};
use crate::install;
use crate::logging::{self, complain};
use crate::macos;
use crate::sense::{confirm_power, DISCHARGE_MA, TICK_MS};
use crate::state::Power;
use serde_json::{Map, Value};
use std::fs::File;
use std::time::Duration;

const APP_GONE_S: i64 = 600;

#[derive(serde::Serialize, serde::Deserialize, Default)]
struct GuardState {
    last_kick: i64,
    last_warn: i64,
    app_gone: Option<(i64, i64)>,
}

impl GuardState {
    fn load() -> Self {
        files::read_small(&files::guard_state_path())
            .ok()
            .flatten()
            .and_then(|b| serde_json::from_str(&b).ok())
            .unwrap_or_default()
    }

    fn save(&self) -> std::io::Result<()> {
        let data = serde_json::to_vec(self)?;
        files::write_atomic(&files::guard_state_path(), &data, 0o644, false)
    }
}

fn gone_since(before: Option<(i64, i64)>, quit_at: i64, now: i64) -> i64 {
    before
        .filter(|&(quit, since)| quit == quit_at && since <= now)
        .map_or(now, |(_, since)| since)
}

fn ended() -> Option<File> {
    let lock = files::daemon_lock().ok()?;
    let owned = files::load_owner().ok()?.owned;
    (!owned && files::quit_at().is_some()).then_some(lock)
}

fn follow_app(quit_at: i64) {
    let now = files::now_s();
    let mut gs = GuardState::load();
    let gone = files::app_gone().then(|| (quit_at, gone_since(gs.app_gone, quit_at, now)));
    if gone.is_none_or(|(_, since)| now - since < APP_GONE_S) {
        if gone != gs.app_gone {
            gs.app_gone = gone;
            let _ = gs.save();
        }
        return;
    }
    let Some(_lock) = ended() else { return };
    let removed = install::remove_service(files::LABEL);
    let (level, text) = match &removed {
        Ok(()) => ("INFO", "the app is gone: the service is removed".into()),
        Err(e) => ("ERROR", format!("can't remove the service: {e}")),
    };
    logging::append_line(&files::log_dir(), level, "removed", &text, Map::new());
    if removed.is_ok() && macos::unload(files::GUARD_LABEL).is_ok() {
        std::thread::sleep(Duration::from_secs(10));
    }
}

fn due(now: i64, last: i64, interval: i64) -> bool {
    !(0..interval).contains(&now.saturating_sub(last))
}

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
    let quit = files::quit_at();
    if let Some(at) = quit.filter(|_| ended().is_some()) {
        follow_app(at);
        return 0;
    }
    std::thread::sleep(Duration::from_millis(TICK_MS * 2));
    if reporting() {
        return 0;
    }
    let _restart = files::restart_lock();
    let now = files::now_s();
    let dir = files::log_dir();
    let mut gs = GuardState::load();
    let restart = |gs: &mut GuardState| {
        gs.last_kick = now;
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
    if lock.is_ok()
        && owner.owned
        && (cleared
            || quit.is_some()
            || owner.releasing
            || power == Power::Battery
            || ac_low
            || stopped)
    {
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
    fn a_missing_app_is_timed_anew_after_each_quit() {
        assert_eq!(gone_since(None, 100, 200), 200);
        assert_eq!(gone_since(Some((100, 150)), 100, 200), 150);
        assert_eq!(gone_since(Some((50, 150)), 100, 200), 200, "earlier quit");
        assert_eq!(
            gone_since(Some((100, 300)), 100, 200),
            200,
            "clock set back"
        );
        assert_eq!(gone_since(Some((900, 150)), 900, 200), 150);
    }

    #[test]
    fn backoff_cannot_stall_after_a_clock_reset() {
        assert!(due(100, 3600, 300));
        assert!(!due(399, 100, 300));
        assert!(due(400, 100, 300));
        assert!(due(100, i64::MIN, 1800));
        assert!(due(100, i64::MAX, 1800));
    }
}
