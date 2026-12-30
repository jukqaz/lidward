#!/usr/bin/env python3
import json
import math
import re
import subprocess
import sys
from collections import defaultdict
from datetime import datetime
from itertools import takewhile
from pathlib import Path

FIRST = (0, 10, 0)
FACTS = ("phase", "reason", "power", "lid", "sd")
HOLDS = ("holding",)
GAP = 20 * 60
LIT = 2
SAME = 10


def text(e):
    return e.get("message", "")


def parse_duration(length):
    if not re.fullmatch(r"(\d+[smhd])+|\d+", length):
        sys.exit(f"--since {length}: write it like 30m, 12h or 7d.")
    return sum(int(n) * dict(s=1, m=60, h=3600, d=86400)[unit or "m"] for n, unit in re.findall(r"(\d+)(\D?)", length))


class Log:
    def __init__(self, lines, since=0):
        self.events, self.since, self.unread, now = [], since, 0, {}
        for line in lines:
            try:
                e = json.loads(line)
                e["t"] = datetime.fromisoformat(e["timestamp"].replace("Z", "+00:00")).timestamp()
            except (ValueError, KeyError, TypeError):
                self.unread += bool(line.strip())
                continue
            if "event" not in e:
                continue
            now = dict(now)
            self.follow(e, now)
            e["now"] = now
            if now.get("version", (0,)) >= FIRST:
                self.events.append(e)

    @staticmethod
    def follow(e, now):
        name, app = e["event"], e.get("by") == "app"
        if name in ("start", "snapshot"):
            now["version"] = tuple(map(int, e.get("version", "0").split(".")))
        if name == "start":
            now.update(dry=e.get("dry_run"), booted=e.get("awake_s", 1e9) < 300, display=False)
            if now["booted"]:
                now["screen"] = None
        if not app:
            now.update({k: e[k] for k in FACTS if k in e})
        if name == "stop":
            now["phase"] = None
        if name == "changed":
            now.update((k, new) for k, new in re.findall(r"(\w+) \S+ -> ([^\s,]+)", text(e)))
        elif name == "snapshot":
            now["owned"] = "yes" if e.get("owned") else "no"
            now["display"] = e.get("display_held", now.get("display"))
        elif name == "conditions":
            now["chosen"] = dict(re.findall(r"(\w+): (?:Some\()?([^,)\s]+)", e.get("chosen", "")))
        elif name == "display_hold":
            now["display"] = e.get("held")
        elif name in ("app_start", "app_quit"):
            now.update(app=name == "app_start", booted=False, dimmed=now.get("dimmed", False))
        elif name == "trace" and "displays" in e.get("seen", {}):
            now["panel"] = any("built-in" in d for d in e["seen"]["displays"])
        elif name == "mac" and "displays" in text(e):
            now["screen"] = text(e).split()[-1]
        elif name == "brightness":
            level = re.match(r"dimmed to (\S+)", text(e))
            now["dimmed"] = level[1] if level else "released" not in text(e) and now.get("dimmed", False)
            if level:
                now["meant"] = round(100 * float(re.search(r"restore ([\d.]+)", text(e))[1]))
            if "released" in text(e):
                now["returned"] = e["t"]

    def all(self, name, start=""):
        before = {}
        for i, e in enumerate(self.events):
            if e["event"] == name and text(e).startswith(start):
                yield i, e, before
            before = e["now"]

    def expect(self, i, seconds, happened, unless=lambda e: False, note="", since=None):
        since = self.events[i]["t"] if since is None else since
        for e in self.events[i:]:
            late = e["t"] - since
            if late > seconds:
                return since, False, f"{note} not seen within {seconds} s".strip()
            if e["event"] == "stop":
                return None
            if happened(e):
                return since, True, f"{note} after {max(late, 0):.0f} s".strip()
            if e["event"] in ("start", "system_sleep") or unless(e):
                return None
        return None


def turned_on(log):
    for i, e, _ in log.all("holding"):
        yield log.expect(i, 15, lambda e: e["now"].get("sd") == "1", lambda e: e["now"]["phase"] not in HOLDS)


def turned_off(log):
    for i, e, was in log.all("changed"):
        if was.get("phase") in HOLDS and e["now"]["phase"] not in HOLDS and was.get("owned") == "yes":
            yield log.expect(i, 15, lambda e: e["now"].get("owned") == "no", lambda e: e["now"]["phase"] in HOLDS)


def closed_on(now):
    return now.get("phase") == "holding" and now.get("lid") == "closed" and now.get("sd") == "1"


def lasted(log, state):
    seconds, fell = 0, math.inf
    for a, b in reversed(list(zip(log.events, log.events[1:]))):
        fell = b["t"] - b["slept_s"] if "slept_s" in b else fell
        if state(a["now"]):
            seconds += max(0, min(b["t"], fell, a["t"] + GAP) - max(a["t"], log.since))
    minutes = seconds / 60
    if minutes:
        yield log.events[-1]["t"], True, f"{minutes / 60:.1f} h in all" if minutes >= 60 else f"{minutes:.0f} min in all"


def stayed_awake(log):
    for i, e, was in log.all("system_sleep"):
        if closed_on(was):
            yield e["t"], False, f"slept {e['slept_s']} s from {at(e['t'] - e['slept_s'])} while on. Fine if you did it"
    yield from lasted(log, closed_on)


def display_stayed_on(log):
    def kept(now):
        return closed_on(now) and now.get("display") and now.get("app") and now.get("screen") != "off"

    for i, e, was in log.all("mac", "the displays turned off"):
        if kept(was):
            yield e["t"], False, "the display turned off while closed and on. Remote access may have failed"
    yield from lasted(log, kept)


def slept(log):
    for i, e, now in log.all("sleep", "lid is closed"):
        if now.get("dry"):
            continue
        for later in log.events[i:]:
            fell = later["t"] - later.get("slept_s", 0) - e["t"]
            if later["event"] in ("system_sleep", "Sleep") and fell <= 150:
                yield e["t"], True, f"asleep after {max(fell, 0):.0f} s"
            elif later["t"] - e["t"] > 150 and "by" not in later:
                yield e["t"], False, "asked, but not asleep within 150 s"
            elif later["now"].get("lid") == "closed" and later["now"].get("phase") not in HOLDS:
                continue
            break


def time_ended(log):
    for i, e, _ in log.all("conditions"):
        until = int(e["now"]["chosen"].get("until", "None").replace("None", "0"))
        before = list(takewhile(lambda e: e["t"] < until, log.events[i:]))
        again = any(e["event"] == "conditions" for e in before[1:])
        if before and before[-1]["now"].get("reason") == "timer" and not again:
            yield log.expect(i + len(before) - 1, 15, lambda e: e["now"].get("reason") != "timer", since=until)


def power_cut(log):
    for i, e, now in log.all("linger"):
        told = re.search("for (.+) more", text(e))
        wait = parse_duration(told[1].replace(" ", "")) if told else int(now.get("chosen", {}).get("power_wait", 20))
        yield log.expect(i, wait + 15, lambda e: e["now"]["power"] == "AC" or e["now"]["phase"] not in HOLDS,
                         lambda e: e["event"] == "conditions", f"{wait} s wait:")


def paused(name, value):
    def check(log):
        for i, e, was in log.all(name):
            if e["level"] == "WARN" and was.get("owned") == "yes":
                note = f"{e.get(value)}{'%' if value == 'pct' else '°C' if value == 'celsius' else ''}:"
                yield log.expect(i, 15, lambda e: e["now"].get("owned") == "no", note=note)
    return check


def locked(log):
    for i, e, now in log.all("lid_opened"):
        if not now.get("dry"):
            yield log.expect(i, 6, lambda e: e["event"] == "locked", lambda e: e["now"].get("lid") == "closed")


def panel_off(now):
    return now.get("lid") == "closed" and now.get("panel") is False


def dimmed(log):
    for i, e, was in log.all("changed"):
        if was.get("lid") == "open" and e["now"]["lid"] == "closed" and was.get("app"):
            done = log.expect(i, 10, lambda e: e["now"].get("dimmed") == "0.0", lambda e: e["now"]["lid"] != "closed"
                              or e["now"]["phase"] not in HOLDS or panel_off(e["now"]), "dimmed")
            yield done if done and (done[1] or was.get("dimmed")) else None
        if was.get("lid") == "closed" and e["now"]["lid"] == "open" and was.get("app") and was.get("dimmed"):
            yield log.expect(i, 10, lambda e: not e["now"].get("dimmed"), lambda e: e["now"]["lid"] != "open", "restored")
    for i, e, _ in log.all("brightness"):
        if "unconfirmed" in text(e):
            yield log.expect(i, 60, lambda e: "recovered" in text(e), lambda e: panel_off(e["now"]), text(e))
    for _, e, was in log.all("trace"):
        seen, after = e["seen"], e["after_s"]
        level, lid = seen.get("brightness"), seen.get("lid")
        if not 3 <= after <= 10 or not isinstance(level, int) or seen.get("phase") not in HOLDS:
            continue
        if lid == "closed":
            yield e["t"], level <= (0 if was.get("dimmed") else LIT), f"{level}% {after} s after closing"
        elif lid == "open" and e["t"] - was.get("returned", 0) <= 12:
            meant = was.get("meant", level) if after == 3 else level
            same = level > 0 and abs(level - meant) <= SAME
            yield e["t"], same, f"{level}% {after} s after opening" + ("" if same else f", {meant}% before. Fine if you changed it")


def idle_dimmed(log):
    for i, e, _ in log.all("brightness"):
        if "(idle" in text(e) or "input after idle" in text(e):
            yield e["t"], True, text(e)


def time_up(log):
    for i, e, was in log.all("time_up", "the chosen time"):
        if e.get("then") == "nothing" or not e.get("away") or (e["then"] == "screen" and was.get("screen") == "off"):
            yield e["t"], True, f"{e.get('then')}, {e.get('idle_s')} s without input"
        else:
            ends = "to sleep" if e["then"] == "sleep" else "off"
            yield log.expect(i, 30, lambda e: e["event"] == "mac" and ends in text(e), note=e["then"])


def wifi(log):
    for i, e, _ in log.all("wifi", "turning it off and on"):
        end = next((text(e) for e in log.events[i + 1:] if e["event"] == "wifi"), "")
        yield (e["t"], False, end) if "failed" in end else log.expect(i, 60, lambda e: text(e) == "the restart is over")


def notices(log):
    for i, e, _ in log.all("notice"):
        yield e["t"], e["level"] == "INFO", text(e)


def updated(log):
    for i, e, _ in log.all("update", "installing"):
        version = text(e).split()[-1]
        end = next((text(e) for e in log.events[i + 1:] if e["event"] in ("update", "app_start")), "")
        if end.startswith("stopped"):
            yield e["t"], False, f"{version} {end}"
        elif not end.startswith("postponed"):
            yield log.expect(i, 300, lambda e: e["event"] == "app_start" and e.get("version") == version, note=version)


def removed(log):
    for i, e, _ in log.all("abandoned"):
        yield log.expect(i, 120, lambda e: e["event"] == "removed")


def running(log):
    for name in ("panic", "watchdog", "guard", "guard_release", "unclean_exit"):
        for i, e, _ in log.all(name):
            if e.get("same_boot", True):
                yield e["t"], False, text(e)
    for i, e, _ in log.all("crash"):
        yield e["t"], False, f"{e.get('process')} {e.get('version')} crashed: {text(e)}".replace("  ", " ")
    for i, e, was in log.all("app_start"):
        if was.get("app") and not was.get("booted"):
            yield e["t"], False, "the app started again without having quit"
    service = [e for e in log.events if "by" not in e]
    for a, b in zip(service, service[1:]):
        if b["t"] - a["t"] > GAP and a["event"] != "stop" and b["event"] not in ("system_sleep", "start"):
            yield b["t"], False, f"no entries from the service for {(b['t'] - a['t']) / 60:.0f} min"
    for name in ("start", "app_start"):
        for i, e, _ in log.all(name):
            yield e["t"], True, f"{'app' if name == 'app_start' else 'service'} {e.get('version')}"


CHECKS = [
    ("A1", "Turning on blocks sleep", turned_on),
    ("A3 A8", "Turning off allows sleep", turned_off),
    ("A1", "Stays awake while closed", stayed_awake),
    ("A1", "Display stays on while closed", display_stayed_on),
    ("A2", "Brightness follows the lid", dimmed),
    ("A3", "Waits after unplugging", power_cut),
    ("A3 A9 A14", "Sleeps when it ends while closed", slept),
    ("A6", "Dims without input", idle_dimmed),
    ("A8", "Ends at the chosen time", time_ended),
    ("A8", "Acts when the time is up", time_up),
    ("A10", "Pauses at the battery level", paused("battery_low", "pct")),
    ("A11 A12", "Locks on opening", locked),
    ("A13", "Restarts Wi-Fi", wifi),
    ("A15", "Pauses at the battery temperature", paused("thermal", "celsius")),
    ("-", "Pauses at the closed time limit", paused("closed_limit", "pct")),
    ("A10", "Notifications", notices),
    ("B12", "App updates", updated),
    ("-", "Service goes with the app", removed),
    ("B12", "Service and app keep running", running),
]


def judge(log):
    for number, title, check in CHECKS:
        yield number, title, [v for v in check(log) if v and v[0] >= log.since]


def problems(lines):
    return [f"{title}: {note}" for _, title, found in judge(Log(lines)) for _, ok, note in found if not ok]


def at(t):
    return datetime.fromtimestamp(t).strftime("%m-%d %H:%M:%S")


def main():
    args = sys.argv[1:]
    since = datetime.now().timestamp() - parse_duration(args.pop(args.index("--since") + 1)) if "--since" in args else 0
    source = next((a for a in args if a != "--since"), "lidward")
    if Path(source).suffix:
        with open(source, encoding="utf-8") as f:
            lines, partly = f.readlines(), False
    else:
        command = [source, "logs", "-n", "1000000", "--json"]
        read = subprocess.run(command, capture_output=True, text=True)
        lines, partly = read.stdout.splitlines(), read.returncode != 0
    log = Log(lines, since)
    events = [e for e in log.events if e["t"] >= since]
    partly = partly or any(e["event"] == "export" and e.get("level") == "WARN" for e in events)
    if all("by" in e for e in events):
        sys.exit(f"No entries from a service since {'.'.join(map(str, FIRST))}{' after ' + at(since) if since else ''} ({len(lines)} lines read).")
    print(f"{at(max(since, log.events[0]['t']))} to {at(events[-1]['t'])}, {len(events)} lines\n")
    failed = 0
    for number, title, found in judge(log):
        bad = [v for v in found if not v[1]]
        failed += len(bad)
        word = "PROBLEM" if bad else "OK" if found else "NOT SEEN"
        count = f"{len(bad)} of {len(found)}" if bad else f"{len(found)}, last {at(found[-1][0])} {found[-1][2]}" if found else ""
        print(f"{word:<9} {title} ({number})  {count}".rstrip())
        for t, _, note in bad[-5:]:
            print(f"          {at(t)}  {note}")
    trouble = [e for e in events if e.get("level") in ("WARN", "ERROR")]
    kinds = defaultdict(list)
    for e in trouble:
        kinds[e["level"], e["event"], re.sub(r"\d+", "N", e.get("error") or text(e))].append(e["t"])
    print(f"\n{len(trouble)} warnings and errors")
    for (level, event, what), times in sorted(kinds.items(), key=lambda kind: -len(kind[1])):
        print(f"  {len(times):>4}x {level:<5} {event}: {what[:140]}  (last {at(max(times))})")
    if partly or log.unread:
        print(f"\nPart of the log could not be read ({log.unread} lines) and is not judged above.")
    sys.exit(1 if failed or partly or log.unread else 0)


if __name__ == "__main__":
    main()
