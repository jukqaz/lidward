"""Each failure must show in the report, and the same log without it must not."""

import json
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone
from pathlib import Path

import logreport
from logreport import CHECKS, Log, at, judge, parse_duration

ON = dict(phase="holding", reason="ac", power="AC", lid="closed", sd="1", pct=80)
OPEN = dict(ON, lid="open")
OFF = dict(ON, phase="released", reason="-", sd="0")
APP = dict(by="app")
T0 = 1_700_000_000
UNTIL = T0 + 100


def line(t, event, message="", level="INFO", **fields):
    stamp = datetime.fromtimestamp(T0 + t, timezone.utc).isoformat(timespec="milliseconds")
    return json.dumps(dict(timestamp=stamp, level=level, event=event, message=message, **fields))


def snapshot(t, state, owned=True):
    return line(t, "snapshot", version="0.10.0", owned=owned, **state)


def seen(after, lid, brightness, phase="holding"):
    return line(9, "trace", after_s=after, seen=dict(lid=lid, brightness=brightness, phase=phase), **APP)


START = [line(0, "start", version="0.10.0", awake_s=9999), line(0, "app_start", version="0.10.0", **APP),
         snapshot(0, ON), line(0, "display_hold", held=True)]
LATER = [snapshot(400, ON)]
LET_GO = line(11, "changed", "sd 1 -> 0, owned yes -> no", **OFF)
STUCK = snapshot(400, dict(OFF, sd="1"))
DIM = line(6, "brightness", "dimmed to 0.0 (lid closed; restore 0.5)", **APP)
BACK = line(5, "brightness", "released panel (input or lid opened)", **APP)
LIT = line(21, "brightness", "released panel (input or lid opened)", **APP)
OPENED = [line(1, "changed", "lid closed -> open", **OPEN)]
CLOSED = [*OPENED, line(5, "changed", "lid open -> closed", **ON)]
TIMED = f"Conditions {{ until: Some({UNTIL}), unlimited: false }}"
TIMER = [line(1, "conditions", chosen=TIMED),
         line(2, "changed", "reason ac -> timer", **dict(ON, reason="timer"))]

CASES = {
    "켜면 절전이 막힘": ([line(1, "holding", **dict(ON, sd="0"))], [line(2, "changed", "sd 0 -> 1", **ON)],
                  [snapshot(400, dict(ON, sd="0"))]),
    "끄면 절전이 풀림": ([line(10, "changed", "phase holding -> released", **dict(OFF, sd="1"))], [LET_GO], [STUCK]),
    "닫은 채 깨어 있음": ([], LATER, [line(400, "system_sleep", slept_s=300)]),
    "닫은 동안 화면 유지": ([], LATER, [line(9, "mac", "the displays turned off", **APP)]),
    "덮개에 맞춘 밝기": ([*CLOSED, DIM, line(20, "changed", "lid closed -> open", **OPEN)], [LIT], LATER),
    "전원이 끊긴 뒤 유예": ([line(5, "changed", "power AC -> battery", **dict(ON, power="battery")),
                     line(5, "linger", **dict(ON, power="battery"))],
                    [line(25, "changed", "phase holding -> released", **dict(OFF, power="battery"))],
                    [snapshot(400, dict(ON, power="battery"))]),
    "닫힌 채 끝나면 절전": ([line(12, "sleep", "lid is closed: asked macOS to sleep", **OFF)],
                    [line(4000, "system_sleep", slept_s=3970)], [snapshot(400, OFF)]),
    "입력이 없을 때 어둡게": ([], [line(9, "brightness", "dimmed to 0.2 (idle; restore 0.5)", **APP)], None),
    "고른 시간에 끝남": (TIMER, [line(101, "changed", "phase holding -> released, reason timer -> -", **OFF)],
                  [snapshot(400, dict(ON, reason="timer"))]),
    "끝난 뒤 동작": ([line(9, "time_up", "the chosen time is over", then="screen", away=True, idle_s=90, **APP)],
                [line(10, "mac", "the displays turned off", **APP)], LATER),
    "배터리 잔량에서 중지": ([line(10, "battery_low", level="WARN", **dict(OFF, sd="1", pct=19))], [LET_GO], [STUCK]),
    "열 때 잠금": ([line(9, "lid_opened", **OPEN)], [line(10, "locked")], LATER),
    "Wi-Fi 다시 연결": ([line(9, "wifi", "turning it off and on", **APP)],
                    [line(13, "wifi", "the restart is over", **APP)], LATER),
    "배터리 온도에서 중지": ([line(10, "thermal", level="WARN", celsius=50, **dict(OFF, sd="1"))], [LET_GO], [STUCK]),
    "닫은 시간 한도에서 중지": ([line(10, "closed_limit", level="WARN", **dict(OFF, sd="1"))], [LET_GO], [STUCK]),
    "알림": ([], [line(9, "notice", "paused", **APP)], [line(9, "notice", "paused: not allowed", "WARN", **APP)]),
    "앱 업데이트": ([line(9, "update", "installing 0.10.1", **APP)],
               [line(30, "app_quit", **APP), line(31, "app_start", version="0.10.1", **APP)], LATER),
    "앱을 버리면 서비스도 제거": ([line(9, "abandoned", **OPEN)], [line(11, "removed", **OPEN)], LATER),
    "서비스와 앱 실행": ([], [line(9, "app_quit", **APP), line(20, "app_start", version="0.10.0", **APP)],
                  [line(20, "app_start", version="0.10.0", **APP)]),
}


def verdicts(name, lines, since=0):
    found = {title: [ok for _, ok, _ in found] for _, title, found in judge(Log(START + lines, T0 + since))}
    return found[name]


assert list(CASES) == [title for _, title, _ in CHECKS], "a check without a case"
for name, (first, works, fails) in CASES.items():
    assert all(verdicts(name, first + works)), f"false alarm: {name}"
    assert verdicts(name, first + works), f"not seen: {name}"
    assert fails is None or False in verdicts(name, first + fails), f"missed: {name}"

IDLE = [*OPENED, line(3, "brightness", "dimmed to 0.2 (idle; restore 0.5)", **APP), CLOSED[-1]]
DARK, BRIGHT = (line(t, "mac", f"the displays turned {way}", **APP) for t, way in ((3, "off"), (5, "on")))
SLEEP, WOKE = CASES["닫힌 채 끝나면 절전"][0], line(3999, "mac", "the Mac woke up", **APP)
RESTARTED = [line(20, "start", version="0.10.0", awake_s=25), line(30, "app_start", version="0.10.0", **APP)]
CUT = CASES["전원이 끊긴 뒤 유예"][0]
STOPPED = line(8, "stop", owned=False, power="AC", phase="holding", restarts=False)
TOLD = [CUT[0], line(5, "linger", "the power is gone: staying awake for 5m 0s more", **dict(ON, power="battery"))]
INSTALL = CASES["앱 업데이트"][0]
RETRY = [line(200, "update", "installing 0.10.1", **APP), line(230, "app_start", version="0.10.1", **APP)]
WIFI = CASES["Wi-Fi 다시 연결"][0]


def ended(then):
    return line(9, "time_up", "the chosen time is over", then=then, away=True, idle_s=90, **APP)


def wait(t, seconds):
    return line(t, "conditions", chosen=f"Conditions {{ until: None, power_wait: {seconds} }}")


for name, lines, expected, *since in [
    ("덮개에 맞춘 밝기", [*IDLE, DIM], [True]),
    ("덮개에 맞춘 밝기", IDLE + LATER, [False]),
    ("덮개에 맞춘 밝기", [seen(5, "closed", 0), seen(5, "closed", 1), seen(5, "closed", 2), seen(5, "closed", 12)],
     [True, True, True, False]),
    ("덮개에 맞춘 밝기", [DIM, seen(5, "closed", 0), seen(5, "closed", 1)], [True, False]),
    ("덮개에 맞춘 밝기", [BACK, seen(5, "open", 60), seen(5, "open", 0)], [True, False]),
    ("덮개에 맞춘 밝기", [seen(5, "open", 0)], []),
    ("덮개에 맞춘 밝기", [DIM, BACK, seen(3, "open", 6), seen(3, "open", 45), seen(5, "open", 6)], [False, True, True]),
    ("덮개에 맞춘 밝기", [seen(1, "open", 0), seen(5, "closed", "unknown"), seen(5, "open", 60, phase="released")], []),
    ("닫힌 채 끝나면 절전", [*SLEEP, WOKE, line(4000, "system_sleep", slept_s=3970)], [True]),
    ("닫힌 채 끝나면 절전", [*SLEEP, line(17, "Sleep", "Entering Sleep state", by="macos"), line(21, "holding", **ON)], [True]),
    ("닫힌 채 끝나면 절전", [*SLEEP, WOKE, snapshot(4000, OFF)], [False]),
    ("서비스와 앱 실행", RESTARTED, [True] * 4),
    ("서비스와 앱 실행", [*RESTARTED, line(40, "app_start", version="0.10.0", **APP)], [False] + [True] * 5),
    ("끝난 뒤 동작", [DARK, ended("screen"), *LATER], [True]),
    ("끝난 뒤 동작", [DARK, BRIGHT, ended("screen"), *LATER], [False]),
    ("끝난 뒤 동작", [DARK, ended("sleep"), *LATER], [False]),
    ("끝난 뒤 동작", [DARK, line(5, "start", version="0.10.0", awake_s=25), ended("screen"), *LATER], [False]),
    ("전원이 끊긴 뒤 유예", [*CUT, wait(10, 300), snapshot(200, dict(ON, power="battery"))], []),
    ("고른 시간에 끝남", [*TIMER, line(50, "stop"), line(200, "start", version="0.10.0"),
                  line(200, "conditions", chosen=TIMED)], []),
    ("전원이 끊긴 뒤 유예", [wait(1, 300), *CUT, line(305, "changed", "phase holding -> released", **OFF)], [True], 4),
    ("닫은 동안 화면 유지", [snapshot(2, ON), DARK, *LATER], [False, True], 1),
    ("닫은 동안 화면 유지", [DARK, *LATER], [], 300),
    ("닫은 채 깨어 있음", [line(400, "system_sleep", slept_s=300)], [False], 200),
    ("덮개에 맞춘 밝기", [*IDLE[:-1], line(5, "changed", "phase holding -> released", **OFF), *LATER], []),
    ("전원이 끊긴 뒤 유예", [*TOLD, snapshot(200, dict(ON, power="battery"))], []),
    ("전원이 끊긴 뒤 유예", [*TOLD, snapshot(400, dict(ON, power="battery"))], [False]),
    ("앱 업데이트", [*INSTALL, line(20, "update", "postponed: Connect power", "WARN", **APP), *LATER], []),
    ("앱 업데이트", [*INSTALL, line(20, "update", "stopped: file", "ERROR", **APP), *LATER], [False]),
    ("앱 업데이트", [*INSTALL, line(20, "update", "stopped: file", "ERROR", **APP), *RETRY], [False, True]),
    ("끝난 뒤 동작", [ended("sleep"), line(19, "mac", "the displays turned off", **APP), *LATER], [False]),
    ("끝난 뒤 동작", [ended("sleep"), line(19, "mac", "the Mac goes to sleep", **APP)], [True]),
    ("Wi-Fi 다시 연결", [*WIFI, line(9, "wifi", "turning it off failed: refused", "ERROR", **APP),
                    line(12, "wifi", "the restart is over", **APP)], [False]),
    ("닫은 동안 화면 유지", [line(1, "display_hold", held=False), snapshot(2, dict(ON, display_held=True)), DARK, *LATER],
     [False, True]),
    ("닫은 동안 화면 유지", [snapshot(2, dict(ON, display_held=False)), DARK, *LATER], [True]),
    ("닫은 동안 화면 유지", [STOPPED, DARK, line(400, "app_quit", **APP)], [True]),
    ("전원이 끊긴 뒤 유예", [*CUT, STOPPED, *RESTARTED], []),
]:
    seen = verdicts(name, lines, *since)
    assert seen == expected, f"{name}: {seen} instead of {expected}"

assert not Log([line(0, "start", version="0.9.0"), line(1, "holding", **OFF)]).events, "0.9 can't be judged"
assert [parse_duration(s) for s in ("90", "30m", "12h", "7d", "1h30m")] == [5400, 1800, 43200, 604800, 5400]


awake = [line(100, "changed", **ON), line(799, "mac", "the Mac woke up", **APP), line(800, "system_sleep", slept_s=600),
         snapshot(860, ON)]
note = [note for _, title, found in judge(Log(START + awake)) for _, ok, note in found
        if title == "닫은 채 깨어 있음" and ok]
assert note == ["모두 4분"], f"counts the sleep as awake: {note}"


def report(lines, since, live=False, code=0):
    since = since if isinstance(since, str) else f"{time.time() - T0 - since:.0f}s"
    with tempfile.TemporaryDirectory() as folder:
        saved, lidward = Path(folder, "saved.log"), Path(folder, "lidward")
        saved.write_text("\n".join(lines))
        lidward.write_text(f'#!/bin/sh\ncase "$*" in *--since*) exit 1;; esac\ncat "{saved}"\nexit {code}\n')
        lidward.chmod(0o755)
        command = [sys.executable, "-B", logreport.__file__, "--since", since, lidward if live else saved]
        return subprocess.run(command, capture_output=True, text=True)


HOUR = START + [line(10, "io", "too early", "ERROR"), snapshot(900, ON), snapshot(1800, ON),
                line(1810, "service", "the service is silent", "WARN", **APP)]
seen = report(HOUR, 600)
assert seen.stdout.partition("~")[2] == report(HOUR, 600, live=True).stdout.partition("~")[2], (
    "what came before the period is needed too")
assert seen.returncode == 0 and "the service is silent" in seen.stdout, "a warning is shown, but isn't a problem"
assert "too early" not in seen.stdout and "모두 20분" in seen.stdout, f"counts what came before: {seen.stdout}"
assert f"판정 기간 {at(T0 + 600)[:-2]}" in seen.stdout, "the period is missing"
for start in 1805, 2000:
    assert "기록이 없습니다" in report(HOUR, start).stderr, "a window without the service has to say so"
broken = report(HOUR, 600, live=True, code=1)
assert broken.returncode == 1 and "읽지 못한 기록" in broken.stdout, "a log read only in part has to say so"
broken = report([*HOUR, "no answer within 30 s"], 600)
assert broken.returncode == 1 and "읽지 못한 기록" in broken.stdout, "a line it can't read has to say so"
broken = report([*HOUR, line(1801, "export", "part of the log is missing", "WARN", **APP)], 600)
assert broken.returncode == 1 and "읽지 못한 기록" in broken.stdout, "an exported log that lacks a part has to say so"
twice = [line(1801, "update", "stopped: file", "ERROR", **APP), line(1809, "update", "stopped: launch", "ERROR", **APP)]
seen = report([*HOUR[:-1], *twice, HOUR[-1]], 600).stdout
assert all(at(T0 + t) in next(row for row in seen.splitlines() if what in row)
           for t, what in ((1801, "stopped: file"), (1809, "stopped: launch"))), seen
assert "--since 7x" in report(HOUR, "7x").stderr, "a period it can't read has to say so"
print(f"{len(CASES)} checks tell a failure from a success")
