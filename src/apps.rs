//! Other apps and tools that keep the Mac awake.

use crate::cli::EXIT_ERROR;
use crate::macos;

/// Assertions younger than this are usually a background task finishing.
const ASSERTION_MIN_AGE_S: u64 = 10;

/// One power assertion from `pmset -g assertions`.
#[derive(Debug, PartialEq)]
struct Assertion {
    pid: u32,
    owner: String,
    kind: String,
    age_s: u64,
    /// runningboardd and coreaudiod hold assertions for an app: "Created for PID".
    for_pid: Option<u32>,
}

fn keeps_awake(kind: &str) -> bool {
    matches!(
        kind,
        "PreventUserIdleDisplaySleep"
            | "NoDisplaySleepAssertion"
            | "PreventUserIdleSystemSleep"
            | "NoIdleSleepAssertion"
            | "PreventSystemSleep"
    )
}

/// `HH:MM:SS` (hours may exceed 99) to seconds.
fn hms_seconds(s: &str) -> Option<u64> {
    let mut parts = s.split(':').map(|p| p.parse::<u64>().ok());
    let (Some(Some(h)), Some(Some(m)), Some(Some(sec)), None) =
        (parts.next(), parts.next(), parts.next(), parts.next())
    else {
        return None;
    };
    Some(h * 3600 + m * 60 + sec)
}

/// The assertions under "Listed by owning process:".
fn parse_assertions(out: &str) -> Vec<Assertion> {
    let mut list: Vec<Assertion> = Vec::new();
    let mut inside = false;
    for line in out.lines() {
        if line.starts_with("Listed by owning process") {
            inside = true;
            continue;
        }
        if !inside {
            continue;
        }
        if !line.starts_with([' ', '\t']) {
            break; // "Kernel Assertions: ..."
        }
        let t = line.trim();
        if let Some(rest) = t.strip_prefix("Created for PID:") {
            if let Some(a) = list.last_mut() {
                a.for_pid = rest.trim().trim_end_matches('.').parse().ok();
            }
            continue;
        }
        let Some(rest) = t.strip_prefix("pid ") else {
            continue;
        };
        let Some((pid, rest)) = rest.split_once('(') else {
            continue;
        };
        let Some((owner, rest)) = rest.split_once("): ") else {
            continue;
        };
        let mut words = rest.split_whitespace();
        let (Some(_id), Some(age), Some(kind)) = (words.next(), words.next(), words.next()) else {
            continue;
        };
        let (Ok(pid), Some(age_s)) = (pid.trim().parse(), hms_seconds(age)) else {
            continue;
        };
        list.push(Assertion {
            pid,
            owner: owner.to_string(),
            kind: kind.to_string(),
            age_s,
            for_pid: None,
        });
    }
    list
}

/// Other apps and tools that keep the Mac or the display awake. `path` finds
/// the one behind a pid.
fn other_holds(list: &[Assertion], path: impl Fn(u32) -> Option<String>) -> Vec<String> {
    list.iter()
        .filter(|a| keeps_awake(&a.kind) && a.age_s >= ASSERTION_MIN_AGE_S && a.owner != "powerd")
        .map(|a| path(a.for_pid.unwrap_or(a.pid)).unwrap_or_else(|| a.owner.clone()))
        .filter(|app| !macos::app_label(app).to_lowercase().contains("lidward"))
        .collect()
}

/// The app shows these, so macOS's own services stay out.
pub fn print(json: bool) -> i32 {
    let text = match macos::run("/usr/bin/pmset", &["-g", "assertions"], macos::CMD_TIMEOUT) {
        Ok(text) => text,
        Err(e) => {
            eprintln!("lidward: couldn't check power assertions: {e}");
            return EXIT_ERROR;
        }
    };
    let mut paths: Vec<String> = other_holds(&parse_assertions(&text), macos::process_app)
        .into_iter()
        .filter(|path| path.starts_with('/') && !macos::system_service(path))
        .collect();
    paths.sort_by_key(|path| macos::app_label(path).to_lowercase());
    paths.dedup();
    if json {
        println!("{}", serde_json::json!(paths));
    } else {
        for path in &paths {
            println!("{}", macos::app_label(path));
        }
    }
    0
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    const ASSERTIONS: &str = "2026-12-17 00:03:15 +0900 \nAssertion status system-wide:\n   PreventUserIdleDisplaySleep    1\n   PreventUserIdleSystemSleep     1\nListed by owning process:\n   pid 24135(lidward): [0x0000e5390005938b] 05:35:27 PreventUserIdleDisplaySleep named: \"lidward: keep the display awake\"  \n   pid 628(runningboardd): [0x000133d80001993a] 00:00:03 PreventUserIdleSystemSleep named: \"osservice<local.app(501)>628-37859:StorageDB\"  \n\tCreated for PID: 37859. \n   pid 628(runningboardd): [0x000133d80001993b] 00:12:00 PreventUserIdleSystemSleep named: \"job\"  \n\tCreated for PID: 37859. \n   pid 565(powerd): [0x0000942e00018a7b] 11:21:14 PreventUserIdleSystemSleep named: \"Powerd - Prevent sleep while display is on\"  \n   pid 900(zoom.us): [0x01] 120:00:05 NoDisplaySleepAssertion named: \"zoom\"  \n   pid 901(backupd): [0x02] 00:30:00 BackgroundTask named: \"backup\"  \nKernel Assertions: 0x104=USB,MAGICWAKE\n   id=585  level=255 0x4=USB creat=2026. 12. 16. 02:20 description=usb owner=Key\n";

    #[test]
    fn assertions_are_parsed_with_the_app_they_serve() {
        let list = parse_assertions(ASSERTIONS);
        assert_eq!(list.len(), 6, "{list:?}");
        assert_eq!(list[0].owner, "lidward");
        assert_eq!(list[0].age_s, 5 * 3600 + 35 * 60 + 27);
        assert_eq!(list[1].for_pid, Some(37859));
        assert_eq!(list[4].age_s, 120 * 3600 + 5);
        assert!(
            list.iter().all(|a| a.owner != "Key"),
            "kernel lines stay out"
        );
    }

    #[test]
    fn other_holds_skip_lidward_powerd_and_brief_tasks() {
        let list = parse_assertions(ASSERTIONS);
        let path = |pid: u32| match pid {
            37859 => Some("/Applications/oMLX.app".to_string()),
            24135 => Some("/usr/local/libexec/lidward".to_string()),
            _ => None,
        };
        let holds = other_holds(&list, path);
        assert_eq!(holds, ["/Applications/oMLX.app", "zoom.us"]);
    }

    #[test]
    fn an_app_is_named_by_its_outer_bundle_and_macos_services_are_not_apps() {
        for (path, app, name, system) in [
            (
                "/Applications/oMLX.app/Contents/MacOS/omlx-app",
                "/Applications/oMLX.app",
                "oMLX",
                false,
            ),
            (
                "/Applications/A.app/Contents/Library/LoginItems/H.app/Contents/MacOS/h",
                "/Applications/A.app",
                "A",
                false,
            ),
            (
                "/usr/bin/caffeinate",
                "/usr/bin/caffeinate",
                "caffeinate",
                false,
            ),
            (
                "/System/Applications/Music.app/Contents/MacOS/Music",
                "/System/Applications/Music.app",
                "Music",
                false,
            ),
            (
                "/usr/sbin/coreaudiod",
                "/usr/sbin/coreaudiod",
                "coreaudiod",
                true,
            ),
            (
                "/System/Library/CoreServices/powerd.bundle/powerd",
                "/System/Library/CoreServices/powerd.bundle/powerd",
                "powerd",
                true,
            ),
        ] {
            assert_eq!(macos::app_path(path), app);
            assert_eq!(macos::app_label(app), name);
            assert_eq!(macos::system_service(app), system, "{path}");
        }
    }

    proptest! {
        #[test]
        fn assertion_parser_never_panics(
            lines in proptest::collection::vec(
                "[ \t]{0,2}(pid [0-9 -]{0,8}\\([^)]{0,10}\\): [^\n]{0,40}|Created for PID: ?[0-9.-]{0,8}|[^\n]{0,30})",
                0..10,
            ),
            noise in "\\PC{0,60}",
        ) {
            let _ = parse_assertions(&format!("Listed by owning process:\n{}", lines.join("\n")));
            let _ = parse_assertions(&noise);
        }

        #[test]
        fn clock_texts_never_panic(text in "[0-9:]{0,12}|\\PC{0,12}") {
            let _ = hms_seconds(&text);
        }

    }
}
