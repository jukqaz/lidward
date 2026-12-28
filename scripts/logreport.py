#!/usr/bin/env python3
"""Tells from the logs whether Lidward did what it was asked to.

Compares every request in `lidward logs` with what followed from it, and lists
each warning and error; --since leaves out the older ones. The numbers are those
of docs/FIELD-TESTS.ko.md. It only reads: nothing changes and nothing is sent.

    python3 scripts/logreport.py [--since 7d] [path/to/lidward | saved.log]
"""

import json
import re
import subprocess
import sys
from collections import Counter
from datetime import datetime
from itertools import takewhile
from pathlib import Path

FIRST = (0, 10, 0)  # The first service that logs what followed.
FACTS = ("phase", "reason", "power", "lid", "sd")
HOLDS = ("holding", "unknown-power")
GAP = 20 * 60  # A snapshot comes every 15 minutes.


def text(e):
    return e.get("message", "")


def parse_duration(length):
    """Seconds in 30m, 12h, 7d or 1h30m, as `lidward logs` reads them. A number alone is minutes."""
    if not re.fullmatch(r"(\d+[smhd])+|\d+", length):
        sys.exit(f"--since {length}: 30m, 12h, 7d처럼 적어 주세요.")
    return sum(int(n) * dict(s=1, m=60, h=3600, d=86400)[unit or "m"] for n, unit in re.findall(r"(\d+)(\D?)", length))


class Log:
    def __init__(self, lines, since=0):
        """Every event gets the state it left behind in `now`. Only what happened after `since` is judged."""
        self.events, self.since, now = [], since, {}
        for line in lines:
            try:
                e = json.loads(line)
                e["t"] = datetime.fromisoformat(e["timestamp"].replace("Z", "+00:00")).timestamp()
                e["event"]
            except (ValueError, KeyError, TypeError):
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
            now.update(dry=e.get("dry_run"), booted=e.get("awake_s", 1e9) < 300)
            if now["booted"]:
                now["screen"] = None
        if not app:
            now.update({k: e[k] for k in FACTS if k in e})
        if name == "changed":
            now.update((k, new) for k, new in re.findall(r"(\w+) \S+ -> ([^\s,]+)", text(e)))
        elif name == "snapshot":
            now["owned"] = "yes" if e.get("owned") else "no"
        elif name == "conditions":
            now["chosen"] = dict(re.findall(r"(\w+): (?:Some\()?([^,)\s]+)", e.get("chosen", "")))
        elif name == "display_hold":
            now["display"] = e.get("held")
        elif name in ("app_start", "app_quit"):
            now.update(app=name == "app_start", booted=False, dimmed=now.get("dimmed", False))
        elif name == "mac" and "displays" in text(e):
            now["screen"] = text(e).split()[-1]
        elif name == "brightness":
            level = re.match(r"dimmed to (\S+)", text(e))
            now["dimmed"] = level[1] if level else "released" not in text(e) and now.get("dimmed", False)

    def all(self, name, start=""):
        """Events of a kind, with the state before each."""
        before = {}
        for i, e in enumerate(self.events):
            if e["event"] == name and text(e).startswith(start):
                yield i, e, before
            before = e["now"]

    def expect(self, i, seconds, happened, unless=lambda e: False, note="", since=None):
        """Whether it happened in time. None if something else came first or the log ends."""
        since = self.events[i]["t"] if since is None else since
        for e in self.events[i:]:
            late = e["t"] - since
            if late > seconds:
                return since, False, f"{note} {seconds}초 안에 확인되지 않음".strip()
            if happened(e):
                return since, True, f"{note} {max(late, 0):.0f}초 뒤".strip()
            if e["event"] in ("start", "stop", "system_sleep") or unless(e):
                return None
        return None


# ---------- what should follow ----------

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
    """How long it was so. What nobody logged for longer than a snapshot takes doesn't count."""
    pairs = [(a["t"], b["t"] - b.get("slept_s", 0)) for a, b in zip(log.events, log.events[1:]) if state(a["now"])]
    minutes = sum(max(0, min(end, start + GAP) - max(start, log.since)) for start, end in pairs) / 60
    if minutes:
        yield log.events[-1]["t"], True, f"모두 {minutes / 60:.1f}시간" if minutes >= 60 else f"모두 {minutes:.0f}분"


def stayed_awake(log):
    for i, e, was in log.all("system_sleep"):
        if closed_on(was):
            yield e["t"], False, f"{at(e['t'] - e['slept_s'])}부터 켜 둔 채 {e['slept_s']}초 잠듦. 직접 재웠다면 정상"
    yield from lasted(log, closed_on)


def display_stayed_on(log):
    # Only the app hears of the display.
    def kept(now):
        return closed_on(now) and now.get("display") and now.get("app") and now.get("screen") != "off"

    for i, e, was in log.all("mac", "the displays turned off"):
        if kept(was):
            yield e["t"], False, "닫은 채 켜 둔 동안 화면이 꺼짐. 원격 연결이 막혔을 수 있음"
    yield from lasted(log, kept)


def slept(log):
    for i, e, now in log.all("sleep", "lid is closed"):
        if now.get("dry"):
            continue
        for later in log.events[i:]:
            fell = later["t"] - later.get("slept_s", 0) - e["t"]
            if later["event"] == "system_sleep" and fell <= 150:
                yield e["t"], True, f"{max(fell, 0):.0f}초 뒤 잠듦"
            elif later["t"] - e["t"] > 150 and "by" not in later:  # It may log the wake first.
                yield e["t"], False, "요청했지만 150초 안에 잠들지 않음"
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
        wait = int(now.get("chosen", {}).get("power_wait", 20))
        yield log.expect(i, wait + 15, lambda e: e["now"]["power"] == "AC" or e["now"]["phase"] not in HOLDS,
                         lambda e: e["event"] == "conditions", f"유예 {wait}초 ·")  # Another choice may change the wait.


def paused(name, value):
    def check(log):
        for i, e, was in log.all(name):
            if e["level"] == "WARN" and was.get("owned") == "yes":
                note = f"{e.get(value)}{'%' if value == 'pct' else '°C' if value == 'celsius' else ''} ·"
                yield log.expect(i, 15, lambda e: e["now"].get("owned") == "no", note=note)
    return check


def locked(log):
    for i, e, now in log.all("lid_opened"):
        if not now.get("dry"):
            yield log.expect(i, 6, lambda e: e["event"] == "locked", lambda e: e["now"].get("lid") == "closed")


def dimmed(log):
    for i, e, was in log.all("changed"):
        if was.get("lid") == "open" and e["now"]["lid"] == "closed" and was.get("app"):
            done = log.expect(i, 10, lambda e: e["now"].get("dimmed") == "0.0", lambda e: e["now"]["lid"] != "closed",
                              "어둡게")
            # A screen that something else darkened needs nothing.
            yield done if done and (done[1] or was.get("dimmed")) else None
        if was.get("lid") == "closed" and e["now"]["lid"] == "open" and was.get("app") and was.get("dimmed"):
            yield log.expect(i, 10, lambda e: not e["now"].get("dimmed"), lambda e: e["now"]["lid"] != "open", "복원")
    for i, e, _ in log.all("brightness"):
        if "unconfirmed" in text(e):
            yield log.expect(i, 60, lambda e: "recovered" in text(e), note=text(e))
    # What the app claims, against the brightness it read a few seconds later.
    for i, e, was in log.all("trace"):
        seen, dark = e["seen"], was.get("dimmed")
        level = seen.get("brightness")
        if 3 <= e["after_s"] <= 10 and isinstance(level, int) and seen.get("phase") in HOLDS and "lid" in seen:
            closed = seen["lid"] == "closed"
            yield e["t"], level == 0 if closed else level > 0 or bool(dark), (
                f"{'닫고' if closed else '열고'} {e['after_s']}초 뒤 실제 밝기 {level}%")


def idle_dimmed(log):
    for i, e, _ in log.all("brightness"):
        if "(idle" in text(e) or "input after idle" in text(e):
            yield e["t"], True, text(e)


def time_up(log):
    for i, e, was in log.all("time_up", "the chosen time"):
        if e.get("then") == "nothing" or not e.get("away") or (e["then"] == "screen" and was.get("screen") == "off"):
            yield e["t"], True, f"{e.get('then')}, 입력 없이 {e.get('idle_s')}초"
        else:
            yield log.expect(i, 30, lambda e: e["event"] == "mac" and re.search("off|to sleep", text(e)),
                             note=e["then"])


def wifi(log):
    for i, e, _ in log.all("wifi", "turning it off and on"):
        yield log.expect(i, 60, lambda e: text(e) == "the restart is over")


def notices(log):
    for i, e, _ in log.all("notice"):
        yield e["t"], e["level"] == "INFO", text(e)


def updated(log):
    for i, e, _ in log.all("update", "installing"):
        version = text(e).split()[-1]
        yield log.expect(i, 300, lambda e: e["event"] == "app_start" and e.get("version") == version, note=version)


def removed(log):
    for i, e, _ in log.all("abandoned"):
        yield log.expect(i, 120, lambda e: e["event"] == "removed")


def running(log):
    for name in ("panic", "watchdog", "guard", "guard_release", "unclean_exit"):
        for i, e, _ in log.all(name):
            if e.get("same_boot", True):
                yield e["t"], False, text(e)
    for i, e, was in log.all("app_start"):
        if was.get("app") and not was.get("booted"):
            yield e["t"], False, "앱이 종료 기록 없이 다시 시작됨"
    service = [e for e in log.events if "by" not in e]
    for a, b in zip(service, service[1:]):
        if b["t"] - a["t"] > GAP and a["event"] != "stop" and b["event"] not in ("system_sleep", "start"):
            yield b["t"], False, f"서비스 기록이 {(b['t'] - a['t']) / 60:.0f}분 동안 없음"
    for name in ("start", "app_start"):
        for i, e, _ in log.all(name):
            yield e["t"], True, f"{'앱' if name == 'app_start' else '서비스'} {e.get('version')}"


CHECKS = [
    ("A1", "켜면 절전이 막힘", turned_on),
    ("A3 A8", "끄면 절전이 풀림", turned_off),
    ("A1", "닫은 채 깨어 있음", stayed_awake),
    ("A1", "닫은 동안 화면 유지", display_stayed_on),
    ("A2", "덮개에 맞춘 밝기", dimmed),
    ("A3", "전원이 끊긴 뒤 유예", power_cut),
    ("A3 A9 A14", "닫힌 채 끝나면 절전", slept),
    ("A6", "입력이 없을 때 어둡게", idle_dimmed),
    ("A8", "고른 시간에 끝남", time_ended),
    ("A8", "끝난 뒤 동작", time_up),
    ("A10", "배터리 잔량에서 중지", paused("battery_low", "pct")),
    ("A11 A12", "열 때 잠금", locked),
    ("A13", "Wi-Fi 다시 연결", wifi),
    ("A15", "배터리 온도에서 중지", paused("thermal", "celsius")),
    ("-", "닫은 시간 한도에서 중지", paused("closed_limit", "pct")),
    ("A10", "알림", notices),
    ("B12", "앱 업데이트", updated),
    ("-", "앱을 버리면 서비스도 제거", removed),
    ("B12", "서비스와 앱 실행", running),
]


def judge(log):
    for number, title, check in CHECKS:
        yield number, title, [v for v in check(log) if v and v[0] >= log.since]


def problems(lines):
    """For the simulations: what looks wrong in a log."""
    return [f"{title}: {note}" for _, title, found in judge(Log(lines)) for _, ok, note in found if not ok]


def at(t):
    return datetime.fromtimestamp(t).strftime("%m-%d %H:%M:%S")


def main():
    args = sys.argv[1:]
    since = datetime.now().timestamp() - parse_duration(args.pop(args.index("--since") + 1)) if "--since" in args else 0
    source = next((a for a in args if a != "--since"), "lidward")
    if Path(source).suffix:
        with open(source, encoding="utf-8") as f:
            lines = f.readlines()
    else:
        command = [source, "logs", "-n", "1000000", "--json"]  # Also what was set before the period.
        lines = subprocess.run(command, capture_output=True, text=True).stdout.splitlines()
    log = Log(lines, since)
    events = [e for e in log.events if e["t"] >= since]
    if all("by" in e for e in events):
        sys.exit(f"{at(since) + '부터 ' if since else ''}{'.'.join(map(str, FIRST))} 이후 서비스의 기록이 없습니다. (전체 {len(lines)}줄)")
    print(f"판정 기간 {at(max(since, log.events[0]['t']))} ~ {at(events[-1]['t'])} · {len(events)}줄\n")
    failed = 0
    for number, title, found in judge(log):
        bad = [v for v in found if not v[1]]
        failed += len(bad)
        word = "문제  " if bad else "정상  " if found else "미확인"
        count = f"{len(found)}번 중 {len(bad)}번 문제" if bad else f"{len(found)}번 · 최근 {at(found[-1][0])} {found[-1][2]}" if found else ""
        print(f"{word}  {title} ({number})  {count}")
        for t, _, note in bad[-5:]:
            print(f"          {at(t)}  {note}")
    trouble = [e for e in events if e.get("level") in ("WARN", "ERROR")]
    kinds = Counter((e["level"], e["event"], re.sub(r"\d+", "N", e.get("error") or text(e))) for e in trouble)
    print(f"\n경고와 오류 {len(trouble)}줄")
    for (level, event, what), n in kinds.most_common():
        last = max(e["t"] for e in trouble if (e["level"], e["event"]) == (level, event))
        print(f"  {n:>3}번  {level:<5} {event}: {what[:140]}  (최근 {at(last)})")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
