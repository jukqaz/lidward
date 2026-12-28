#!/usr/bin/env python3
"""Field scenarios without touching the Mac.

Each scenario runs its own `lidward daemon --dry-run` under a private
LIDWARD_ROOT and drives it through `<run dir>/simulate` (power, lid,
battery, thermal, celsius) and `<run dir>/simulate-once` (another tool
clearing the flag, a wake from sleep). Dry runs change nothing on the
system: actions are only logged as "would run".

    python3 scripts/field-sim.py [path/to/lidward] [scenario ...]

SPEED=5 in the environment runs the clocks of the scenarios and of the service
five times faster (fast-clock.c).
"""

import json
import os
import resource
import signal
import subprocess
import sys
import tempfile
import threading
import time as real
from pathlib import Path

from logreport import problems

HERE = Path(__file__).resolve().parent
BIN = str(HERE.parent / "target/release/lidward")
args = sys.argv[1:]
if args and os.path.sep in args[0]:
    BIN = args.pop(0)
ONLY = set(args)
BASE = Path(tempfile.mkdtemp(prefix="lidward-sim-"))
SPEED = int(os.environ.get("SPEED", "1"))


class time:
    start, began = real.time_ns(), real.monotonic()
    monotonic = staticmethod(lambda: (real.monotonic() - time.began) * SPEED)
    time = staticmethod(lambda: time.start / 1e9 + time.monotonic())
    sleep = staticmethod(lambda seconds: real.sleep(seconds / SPEED))


CLOCK = dict(DYLD_INSERT_LIBRARIES=str(BASE / "clock"), SIM_SPEED=str(SPEED), SIM_START=str(time.start))
subprocess.run(["cc", "-dynamiclib", HERE / "fast-clock.c", "-o", BASE / "clock"], check=True)


class Sim:
    def __init__(self, name):
        self.root = BASE / name
        self.run = self.root / "var/run/lidward"
        self.log = self.root / "var/log/lidward/lidward.jsonl"
        self.control = self.root / "Library/Application Support/lidward/control/conditions.json"
        self.env = dict(os.environ, LIDWARD_ROOT=str(self.root), **CLOCK)
        self.checks = []
        self.t0 = time.monotonic()
        self.proc = None

    def start(self, simulate, fresh=False):
        self.run.mkdir(parents=True, exist_ok=True)
        if not fresh and not self.control.exists():
            self.conditions(on_power=True)
        self.set(simulate)
        with (self.root / "daemon.out").open("w") as out:
            self.proc = subprocess.Popen([BIN, "daemon", "--dry-run"], env=self.env, stdout=out, stderr=out)
        self.wait("daemon started", lambda: (self.status() or {}).get("pid") == self.proc.pid, 10)

    def stop(self):
        if self.proc:
            if self.proc.poll() is not None:
                self.fail("daemon exited during scenario", f"exit {self.proc.returncode}")
                return
            self.proc.terminate()
            try:
                self.proc.wait(5)
            except subprocess.TimeoutExpired:
                self.fail("daemon did not stop within 5 seconds")
                self.proc.kill()
                self.proc.wait()
            if self.proc.returncode != 0:
                self.fail("unclean shutdown", f"exit {self.proc.returncode}")

    def set(self, simulate):
        tmp = self.run / "simulate.tmp"
        tmp.write_text(simulate)
        tmp.replace(self.run / "simulate")

    def once(self, tokens):
        tmp = self.run / "simulate-once.tmp"
        tmp.write_text(tokens)
        tmp.replace(self.run / "simulate-once")

    def prior_owner(self, **fields):
        path = self.root / "Library/Application Support/lidward/owner.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(dict(owned=True, releasing=False, boot_id="prior-boot") | fields))

    def conditions(self, **fields):
        self.control.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.control.with_suffix(".tmp")
        tmp.write_text(json.dumps(fields))
        tmp.replace(self.control)

    def app(self):
        app = self.root / "Applications/Lidward.app"
        app.mkdir(parents=True)
        self.control.with_name("app").write_text(f"{app}\n{app.stat().st_ino}")
        return app

    def choose(self, *args):
        r = self.cli("set", *args)
        (self.ok if r.returncode == 0 else self.fail)("set " + " ".join(args), r.stderr.strip())

    def chosen(self):
        return (self.status() or {}).get("conditions", {})

    def cli(self, *a):
        return subprocess.run([BIN, *a], env=self.env, capture_output=True, text=True, timeout=20)

    def status(self):
        try:
            return json.loads((self.run / "status.json").read_text())
        except (OSError, ValueError):
            return None

    def saved(self):
        return json.loads((self.root / "Library/Application Support/lidward/runstate.json").read_text())

    def events(self):
        try:
            lines = self.log.read_text().splitlines()
        except OSError:
            return []
        out = []
        for line in lines:
            try:
                out.append(json.loads(line))
            except ValueError:
                pass
        return out

    def has(self, event, text="", since=0, **fields):
        return self.count(event, text, since, **fields) > 0

    def count(self, event, text="", since=0, **fields):
        n = 0
        for i, e in enumerate(self.events()):
            if i < since or e.get("event") != event or text not in e.get("message", ""):
                continue
            if all(str(e.get(k)) == str(v) for k, v in fields.items()):
                n += 1
        return n

    def mark(self):
        return len(self.events())

    def phase(self):
        s = self.status() or {}
        return s.get("phase")

    def wait(self, what, pred, timeout):
        start = time.monotonic()
        while time.monotonic() - start < timeout:
            if pred():
                self.ok(what, f"{time.monotonic() - start:.1f}s")
                return
            time.sleep(0.25)
        self.fail(what, f"not within {timeout}s (phase={self.phase()})")

    def never(self, what, pred, duration):
        start = time.monotonic()
        while time.monotonic() - start < duration:
            if pred():
                self.fail(what, f"happened after {time.monotonic() - start:.1f}s")
                return
            time.sleep(0.5)
        self.ok(what, f"held for {duration}s")

    def ok(self, what, detail=""):
        self.checks.append((True, what, detail))

    def fail(self, what, detail=""):
        self.checks.append((False, what, detail))


def holding(s, reason):
    st = s.status() or {}
    return st.get("phase") == "holding" and st.get("reason") == reason and st.get("sleep_disabled") is True


def released(s):
    st = s.status() or {}
    return st.get("phase") in ("released", "battery-low", "thermal", "closed-limit") and st.get("sleep_disabled") is False


WOULD_SLEEP = dict(action="pmset_sleepnow")


def fresh_install(s):
    """Nothing stays awake, on power or battery, until the user asks for it."""
    s.start("power=ac lid=open", fresh=True)
    s.wait("off", lambda: released(s) and not s.chosen()["on_power"], 5)
    lock = (s.run / "daemon.lock").stat().st_mode & 0o777
    (s.ok if lock == 0o600 else s.fail)("no other account can take the lock", oct(lock))
    s.never("nothing on power", lambda: s.has("action") or s.has("display_hold"), 3)
    s.set("power=battery lid=open")
    s.never("nothing on battery", lambda: s.has("action") or s.has("display_hold"), 3)
    s.set("power=battery lid=closed")
    s.never("nor when the lid closes", lambda: s.has("action"), 3)
    s.set("power=ac lid=open")
    s.control.parent.mkdir(parents=True)
    s.choose("--on-power", "on")
    s.wait("then it follows the power", lambda: holding(s, "ac") and s.status()["display_held"], 4)
    s.choose("--display", "off")
    s.wait("the display may sleep", lambda: holding(s, "ac") and not s.status()["display_held"], 4)
    s.choose("--on-power", "off")
    s.wait("off again", lambda: released(s), 4)


def open_only(s):
    """With "sleep when closed", a hold ends as the lid closes and comes back as it opens."""
    s.conditions(unlimited=True, awake_closed=False)
    s.start("power=ac lid=open")
    s.wait("awake while open", lambda: holding(s, "on") and s.status()["display_held"], 5)
    m = s.mark()
    s.set("power=ac lid=closed")
    s.wait("sleeps as it closes", lambda: released(s) and s.has("action", since=m, **WOULD_SLEEP), 4)
    s.once("slept")
    s.never("a scheduled wake changes nothing", lambda: not released(s), 4)
    s.set("power=ac lid=open")
    s.wait("open again", lambda: holding(s, "on"), 4)
    s.choose("--awake-closed", "on")
    m = s.mark()
    s.set("power=ac lid=closed")
    s.wait("closed", lambda: s.status()["lid_closed"], 4)
    s.never("stays awake if chosen", lambda: not holding(s, "on") or s.has("action", since=m), 4)


def manual_and_off(s):
    """A chosen hold outranks the power and outlasts it. Off ends everything until power is connected anew."""
    s.conditions(on_power=True)
    s.start("power=ac lid=closed")
    s.wait("on by power", lambda: holding(s, "ac"), 5)
    s.choose("--for", "forever")
    s.wait("chosen", lambda: holding(s, "on"), 3)
    s.set("power=battery lid=closed")
    s.never("the power is gone, the choice stays", lambda: not holding(s, "on") or s.has("action", **WOULD_SLEEP), 4)
    s.set("power=ac lid=closed")
    s.wait("plugged in", lambda: s.status()["power"] == "AC" and holding(s, "on"), 4)
    s.choose("--for", "off")
    s.wait("off at once, on power and without a wait", lambda: released(s) and s.has("action", **WOULD_SLEEP)
           and s.status()["power_muted"], 3)
    s.never("stays off", lambda: not released(s), 4)
    s.stop()
    s.start("power=ac lid=closed")
    s.never("also after a restart", lambda: s.phase() not in (None, "released"), 4)
    s.set("power=battery lid=closed")
    s.wait("unplugged", lambda: not s.status()["power_muted"], 4)
    s.set("power=ac lid=closed")
    s.wait("the next connection counts", lambda: holding(s, "ac"), 4)
    s.choose("--for", "off")
    s.wait("off again", lambda: released(s), 4)
    s.choose("--on-power", "on")
    s.wait("choosing the power counts too", lambda: holding(s, "ac"), 4)


def heat_choice(s):
    """The chosen temperature stops a closed Mac after a minute, and it goes on 3 degrees below.
    It is measured every 10 seconds."""
    s.conditions(on_power=True, heat_stop=45)
    s.start("power=ac lid=closed celsius=44")
    s.wait("holding", lambda: holding(s, "ac"), 5)
    time.sleep(12)
    s.set("power=ac lid=closed celsius=45")
    s.never("not at once", lambda: s.phase() == "thermal", 55)
    s.wait("then stops", lambda: s.phase() == "thermal" and released(s) and s.has("action", **WOULD_SLEEP), 20)
    s.set("power=ac lid=closed celsius=42")
    s.never("still too warm", lambda: s.phase() != "thermal", 18)
    s.set("power=ac lid=closed celsius=41")
    s.wait("cool enough", lambda: holding(s, "ac"), 19)
    s.set("power=ac lid=closed celsius=46")
    s.wait("hot again", lambda: s.phase() == "thermal", 76)
    s.choose("--heat-stop", "55")
    s.wait("a higher temperature holds again", lambda: holding(s, "ac"), 9)


def heat_below(s):
    """A degree less than the chosen temperature is fine."""
    s.conditions(on_power=True, heat_stop=45)
    s.start("power=ac lid=closed celsius=44")
    s.wait("holding", lambda: holding(s, "ac"), 5)
    s.never("a degree less is fine", lambda: s.phase() == "thermal", 63)


def power_wait(s):
    """The wait after a power cut is as long as chosen, or none."""
    s.conditions(on_power=True, power_wait=0)
    s.start("power=ac lid=closed")
    s.wait("awake on AC", lambda: holding(s, "ac"), 5)
    m = s.mark()
    s.set("power=battery lid=closed")
    s.wait("sleeps at once", lambda: released(s) and s.has("action", since=m, **WOULD_SLEEP), 4)
    s.choose("--power-wait", "45")
    s.set("power=ac lid=closed")
    s.wait("back on AC", lambda: holding(s, "ac"), 5)
    s.set("power=battery lid=closed")
    s.never("then it waits", lambda: not holding(s, "ac"), 40)
    s.wait("and ends", lambda: released(s), 9)


def lid_close_unplug(s):
    """A closed Mac waits 20 s for the power to come back, then sleeps. Plugging back in promotes wake."""
    s.conditions(on_power=True)
    s.start("power=ac lid=open")
    s.wait("awake on AC", lambda: holding(s, "ac") and s.status()["display_held"], 5)
    s.set("power=ac lid=closed")
    s.wait("closed on AC", lambda: holding(s, "ac") and s.status()["lid_closed"], 5)
    m = s.mark()
    s.set("power=battery lid=closed")
    s.wait("announced", lambda: s.has("linger", since=m) and s.status()["grace_remaining_s"], 4)
    s.never("stays awake meanwhile", lambda: not holding(s, "ac") or s.has("action", since=m), 16)
    s.wait("then clears and sleeps", lambda: released(s) and not s.status()["display_held"]
           and s.has("action", since=m, **WOULD_SLEEP) and s.status()["grace_remaining_s"] is None, 7)
    m = s.mark()
    s.set("power=ac lid=closed")
    s.wait("reconnect and promote wake", lambda: holding(s, "ac") and
           s.has("action", since=m, action="caffeinate_promote"), 5)


def power_cut(s):
    """Short power cuts change nothing on a closed Mac. A low battery doesn't wait."""
    s.conditions(on_power=True)
    s.start("power=ac lid=closed")
    s.wait("awake on AC", lambda: holding(s, "ac"), 5)
    m = s.mark()
    for seconds in (1, 5, 11):
        s.set("power=battery lid=closed")
        time.sleep(seconds)
        s.set("power=ac lid=closed")
        time.sleep(2)
        kept = holding(s, "ac") and not s.has("action", since=m)
        (s.ok if kept else s.fail)(f"{seconds} s without power", str(s.phase()))
    s.set("power=battery lid=closed battery=19")
    s.wait("a low battery sleeps at once", lambda: s.phase() == "battery-low" and released(s)
           and s.has("action", since=m, **WOULD_SLEEP), 4)


def lock_on_open(s):
    """Opening a Mac that stayed awake locks it once, also with unreadable settings, unless turned off."""
    lock = dict(action="pmset_displaysleepnow")
    s.conditions(on_power=True, lock_on_open=True)
    s.start("power=ac lid=open")
    s.wait("chosen", lambda: holding(s, "ac") and s.chosen()["lock_on_open"], 5)
    s.never("not without closing first", lambda: s.has("action", **lock), 2)

    def reopen(power):
        s.set(f"power={power} lid=closed")
        s.wait("closed", lambda: s.status()["lid_closed"] is True, 4)
        mark = s.mark()
        s.set(f"power={power} lid=open")
        return mark

    for power in ("ac", "unknown"):
        m = reopen(power)
        s.wait(f"locks, power {power}", lambda: s.has("action", since=m, **lock), 4)
        s.never("only once", lambda: s.count("action", since=m, **lock) > 1, 3)
    def crash():
        s.proc.kill()
        s.proc.wait(5)

    for end in (s.stop, crash):
        s.set("power=ac lid=closed")
        s.wait("closed", lambda: s.status()["lid_closed"] is True, 4)
        end()
        m = s.mark()
        s.start("power=ac lid=open")
        s.wait("opened while the service restarted", lambda: s.has("action", since=m, **lock), 4)
        s.never("only once", lambda: s.count("action", since=m, **lock) > 1, 2)
    s.conditions(lock_on_open="maybe")
    s.set("power=ac lid=closed")
    s.wait("unreadable settings", lambda: s.status().get("settings_error") and s.status()["lid_closed"], 8)
    m = reopen("ac")
    s.wait("still locks", lambda: s.has("action", since=m, **lock), 4)
    s.choose("--lock-on-open", "off")
    s.wait("turned off", lambda: s.chosen()["lock_on_open"] is False, 4)
    m = reopen("ac")
    s.never("stays unlocked", lambda: s.has("action", since=m, **lock), 4)


def flickering_power(s):
    """A supply that keeps coming and going uses up the 20 s, also while its reading is missing."""
    s.conditions(on_power=True)
    s.start("power=ac lid=closed")
    s.wait("awake on AC", lambda: holding(s, "ac"), 5)
    m = s.mark()
    for _ in range(2):
        s.set("power=battery lid=closed")
        s.never("waits", lambda: s.has("action", since=m), 6)
        s.set("power=ac lid=closed")
        time.sleep(4)
    s.set("power=battery lid=closed")
    s.wait("out again", lambda: s.status()["power"] == "battery", 4)
    s.set("power=unknown lid=closed")
    s.wait("lets go without a reading", lambda: s.status()["sleep_disabled"] is False, 12)
    s.never("sleep needs a confirmed battery", lambda: s.has("action", since=m, **WOULD_SLEEP), 2)
    s.set("power=battery lid=closed")
    s.wait("then sleeps", lambda: s.has("action", since=m, **WOULD_SLEEP), 4)


def unplug_then_close(s):
    """Battery use with the lid open is left to macOS. A later close still sleeps."""
    s.start("power=ac lid=open")
    s.wait("AC hold", lambda: holding(s, "ac"), 5)
    s.set("power=battery lid=open")
    s.wait("battery releases the Mac and display", lambda: released(s) and not s.status()["display_held"], 25)
    s.never("no forced sleep while open", lambda: s.has("action", **WOULD_SLEEP), 2)
    s.set("power=battery lid=closed")
    s.wait("close without another power event", lambda: s.has("action", **WOULD_SLEEP), 4)


def battery_floor(s):
    """Weak AC can keep discharging. Protect below 20%, recover only at 25% or on stable power."""
    s.start("power=ac lid=closed battery=21 amperage=-150")
    s.wait("initial AC hold", lambda: holding(s, "ac"), 5)
    s.set("power=ac lid=closed battery=19 amperage=-150")
    s.never("ignore brief drain", lambda: s.phase() == "battery-low", 24)
    s.wait("draining for 30 s below floor", lambda: s.phase() == "battery-low"
           and s.has("action", **WOULD_SLEEP), 12)
    s.set("power=ac lid=closed battery=24 amperage=-150")
    s.never("24% still protected", lambda: s.phase() != "battery-low", 4)
    s.set("power=ac lid=closed battery=25 amperage=-150")
    s.wait("25% recovery", lambda: holding(s, "ac"), 5)


def weak_reconnect(s):
    """Do not grant a new hold or a wake to a weak charger during a low-battery stop."""
    s.start("power=battery lid=closed battery=10")
    s.wait("low on battery", lambda: s.phase() == "battery-low", 4)
    mark = s.mark()
    for i in range(3):
        s.set("power=ac lid=closed battery=10 amperage=-800")
        s.wait(f"weak adapter {i + 1}", lambda: s.status()["power"] == "AC", 4)
        s.never("still protected", lambda: s.phase() != "battery-low" or s.status()["display_held"]
                or s.has("action", since=mark), 5)
        s.set("power=battery lid=closed battery=10")
        s.wait("back on battery", lambda: s.status()["power"] == "battery", 4)
        time.sleep(4)
    s.set("power=ac lid=closed battery=10")
    s.wait("AC without a current reading", lambda: s.status()["power"] == "AC", 4)
    s.never("no recovery on missing evidence", lambda: s.phase() != "battery-low" or s.has("action", since=mark), 4)
    s.set("power=ac lid=closed battery=10 amperage=200")
    s.wait("recover and promote once after stable charging", lambda: holding(s, "ac")
           and s.count("action", since=mark, action="caffeinate_promote") == 1, 9)


def restart_thermal(s):
    """A restart must not recreate a hold or request sleep again in a hot bag."""
    hot = "power=ac lid=closed thermal=4"
    s.start(hot)
    s.wait("hold before pressure is sustained", lambda: holding(s, "ac"), 5)
    s.wait("protected", lambda: s.phase() == "thermal" and released(s), 67)
    s.stop()
    mark = s.mark()
    s.start(hot)
    s.never("no new actions while hot", lambda: s.phase() != "thermal" or s.status()["display_held"]
            or s.has("action", since=mark), 3)


def restart_hot_battery(s):
    """A temperature that can't be read right after a restart doesn't end the stop."""
    s.start("power=ac lid=closed thermal=4 celsius=40")
    s.wait("protected", lambda: s.phase() == "thermal" and released(s), 77)
    s.set("power=ac lid=closed thermal=4 celsius=52")
    s.wait("notes the higher temperature", lambda: s.saved()["protection"]["celsius"] == 52, 15)
    s.proc.kill()
    s.proc.wait(5)
    mark = s.mark()
    s.start("power=ac lid=closed thermal=0")
    s.never("still protected", lambda: s.phase() != "thermal" or s.has("action", since=mark), 15)
    s.set("power=ac lid=closed thermal=0 celsius=40")
    s.wait("on again once it cooled down", lambda: holding(s, "ac"), 20)


def full_disk(s):
    """Nothing can be written, not even the error, and an older log still waits for its compression."""
    def full():
        signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
        resource.setrlimit(resource.RLIMIT_FSIZE, (0, 0))

    s.start("power=ac lid=closed")
    s.wait("awake on AC", lambda: holding(s, "ac"), 5)
    s.stop()
    (s.log.parent / "lidward-20260101T000000Z-0000.jsonl").write_text("{}\n" * 9)
    with (s.root / "daemon.out").open("a") as out:
        s.proc = subprocess.Popen([BIN, "daemon", "--dry-run"], env=s.env, stdout=out, stderr=out, preexec_fn=full)
    s.never("the service goes on", lambda: s.proc.poll() is not None, 10)


def restart_drain(s):
    """Resume an incomplete low-charge measurement and retain the stop through a crash."""
    weak = "power=ac lid=closed battery=10 amperage=-800"
    s.start(weak)
    s.wait("hold before sustained drain", lambda: holding(s, "ac"), 5)
    time.sleep(20)
    s.stop()
    s.start(weak)
    s.wait("drain before another full 30 seconds", lambda: s.phase() == "battery-low" and released(s), 18)
    s.proc.kill()
    s.proc.wait(timeout=5)
    mark = s.mark()
    s.start("power=ac lid=closed battery=10")
    s.never("missing current cannot resume a hold", lambda: s.phase() != "battery-low" or s.status()["display_held"]
            or s.has("action", since=mark), 6)
    s.set("power=ac lid=closed battery=10 amperage=200")
    s.wait("recovery after stable charging", lambda: holding(s, "ac"), 9)


def thermal_unknown_power(s):
    """Heat ends both holds with no power reading. Sleep still requires confirmation."""
    s.start("power=ac lid=closed thermal=3")
    s.wait("initial hold", lambda: holding(s, "ac"), 5)
    s.set("power=unknown lid=closed thermal=3")
    s.wait("unknown, preserve normal hold", lambda: s.phase() == "unknown-power"
           and s.status()["sleep_disabled"] and s.status()["display_held"], 4)
    mark = s.mark()
    s.wait("thermal release during outage", lambda: s.phase() == "thermal" and released(s)
           and not s.status()["display_held"] and not s.status()["owned"], 66)
    s.never("no sleep on unknown power", lambda: s.has("action", since=mark, **WOULD_SLEEP), 2)
    s.set("power=ac lid=closed thermal=3")
    s.wait("first sleep once confirmed", lambda: s.count("action", since=mark, **WOULD_SLEEP) == 1, 4)
    s.set("power=ac lid=open thermal=3")
    s.wait("one open reading", lambda: s.status()["lid_closed"] is False, 4)
    s.set("power=ac lid=closed thermal=3")
    s.wait("reclosed", lambda: s.status()["lid_closed"] is True, 4)
    s.never("no transient hold on lid bounce", lambda: s.has("action", since=mark, detail="SetSleepDisabled(true)")
            or s.has("display_hold", since=mark, held=True) or s.count("action", since=mark, **WOULD_SLEEP) > 1, 2)
    s.set("power=ac lid=open thermal=3")
    s.wait("stable open lid clears protection", lambda: holding(s, "ac"), 9)


def thermal_ac(s):
    """Sustained pressure stops a closed AC hold."""
    s.start("power=ac lid=closed thermal=0")
    s.wait("initial AC hold", lambda: holding(s, "ac"), 5)
    s.set("power=ac lid=closed thermal=3")
    s.never("no false stop before one minute", lambda: s.phase() == "thermal", 55)
    s.wait("stop and ask for sleep", lambda: s.phase() == "thermal" and released(s)
           and s.has("action", **WOULD_SLEEP), 12)
    s.set("power=ac lid=closed thermal=0")
    s.wait("confirmed cooldown", lambda: holding(s, "ac"), 8)


def thermal_battery(s):
    """Battery remains released after recovery. No repeated sleep on a scheduled wake."""
    s.start("power=battery lid=closed thermal=4")
    s.wait("pressure confirmed", lambda: s.phase() == "thermal", 70)
    s.set("power=battery lid=closed thermal=0")
    s.wait("cooled on battery", lambda: s.phase() == "released", 8)
    s.never("no hold on battery", lambda: s.has("action"), 2)


def bag_check(s):
    """Released in a bag but still awake: ask to sleep again, 3 times in all."""
    s.conditions(on_power=True, power_wait=5)
    s.start("power=ac lid=closed")
    s.wait("holding (ac)", lambda: holding(s, "ac"), 10)
    m = s.mark()
    s.set("power=battery lid=closed")
    s.wait("released, sleep requested", lambda: s.has("sleep", "asked macOS to sleep", m), 30)
    s.once("power=unknown")
    s.wait("temporary power gap", lambda: s.status()["power"] == "unknown", 4)
    s.wait("power confirmed again", lambda: s.status()["power"] == "battery", 4)
    s.wait("retry 2 after a minute", lambda: s.has("sleep", "(2/3)", m), 75)
    s.wait("retry 3 after two minutes", lambda: s.has("sleep", "(3/3)", m), 75)
    s.never("no 4th request", lambda: s.count("sleep", since=m) > 3, 70)


def bag_after_sleep(s):
    """It did sleep; a later Power Nap wake with the lid closed is left alone."""
    s.start("power=ac lid=closed")
    s.wait("holding (ac)", lambda: holding(s, "ac"), 10)
    m = s.mark()
    s.set("power=battery lid=closed")
    s.wait("released, sleep requested", lambda: s.has("sleep", "asked macOS to sleep", m), 30)
    time.sleep(3)
    s.once("slept")
    s.never("dark wake after a real sleep: no more sleep requests",
            lambda: s.has("sleep", "asked to sleep again", m), 130)


def conflict(s):
    """Another tool clears the flag: put it back, and keep doing so in a tug-of-war."""
    s.start("power=ac lid=closed")
    s.wait("holding (ac)", lambda: holding(s, "ac"), 10)
    time.sleep(4)
    m = s.mark()
    s.once("sd=0")
    s.wait("cleared by another tool: restored", lambda: s.has("conflict", since=m), 5)
    m = s.mark()
    for _ in range(20):
        s.once("sd=0")
        time.sleep(1)
    restores = s.count("action", since=m, detail="SetSleepDisabled(true)")
    (s.ok if 5 <= restores <= 8 else s.fail)("tug-of-war for 20 s: keeps restoring, once per 3 s at most",
                                              f"{restores} restores")
    s.wait("…and ends holding", lambda: holding(s, "ac"), 5)


def release_retry(s):
    """A stuck flag must not spend sleep requests or lose ownership."""
    s.start("power=ac lid=closed")
    s.wait("holding", lambda: holding(s, "ac"), 10)
    m = s.mark()
    s.set("power=battery lid=closed battery=15 sd=1")
    s.wait("retry clear", lambda: s.count("action", since=m, detail="SetSleepDisabled(false)") >= 2, 12)
    s.wait("one retry warning, no false recovery", lambda: s.count("flag_retry", since=m) == 1
           and not s.has("recovered", since=m), 2)
    if s.has("action", since=m, **WOULD_SLEEP) or not s.status()["owned"] or s.has("released", since=m):
        s.fail("premature release", str(s.phase()))
    s.set("power=battery lid=closed battery=15 sd=0")
    s.wait("confirmed clear, then sleep", lambda: not s.status()["owned"] and s.has("action", since=m, **WOULD_SLEEP), 5)
    s.wait("recovery logged after the clear", lambda: s.count("recovered", since=m) == 1, 2)
    m = s.mark()
    s.set("power=battery lid=closed battery=15 sd=1")
    s.never("don't fight a later external hold", lambda: s.has("action", since=m), 5)


def foreign_flag(s):
    """A flag already set by somebody else stays theirs after unplugging."""
    s.start("power=ac lid=open sd=1")
    s.wait("effective without ownership", lambda: holding(s, "ac") and not s.status()["owned"], 5)
    s.set("power=battery lid=closed sd=1")
    s.wait("on battery, the hold ends", lambda: s.phase() == "released", 26)
    s.set("power=battery lid=closed sd=0")
    s.wait("external release observed", lambda: released(s), 5)
    s.never("no pmset or sleep throughout", lambda: s.has("action"), 2)


def close_during_release(s):
    """The Mac closes while the kernel is still acknowledging a release."""
    s.start("power=ac lid=open")
    s.wait("holding", lambda: holding(s, "ac"), 5)
    m = s.mark()
    s.set("power=battery lid=open sd=1")
    s.wait("clear requested", lambda: s.has("action", since=m, detail="SetSleepDisabled(false)"), 25)
    s.set("power=battery lid=closed sd=1")
    s.wait("closed and pending", lambda: s.status()["lid_closed"] and s.status()["owned"], 5)
    s.never("no premature sleep", lambda: s.has("action", since=m, **WOULD_SLEEP), 1)
    s.set("power=battery lid=closed sd=0")
    s.wait("one sleep after confirmation",
           lambda: released(s) and s.count("action", since=m, **WOULD_SLEEP) == 1, 5)


def restart_during_release(s):
    """An old release after restart only clears our flag. It never replays sleep."""
    s.prior_owner(releasing=True)
    s.start("power=battery lid=closed sd=1")
    s.wait("finish the pending release", lambda: s.has("action", detail="SetSleepDisabled(false)"), 5)
    s.set("power=battery lid=closed sd=0")
    s.wait("release confirmed", lambda: released(s) and not s.status()["owned"], 5)
    s.never("no sleep from a stale record", lambda: s.has("action", **WOULD_SLEEP), 3)


def prior_boot_owner(s):
    """A record from before a restart must not take a new hold."""
    s.prior_owner()
    s.start("power=battery lid=closed sd=0")
    s.wait("already released", lambda: released(s) and not s.status()["owned"], 4)
    s.never("no conflict or write", lambda: s.has("conflict") or s.has("action"), 2)


def missing_owner(s):
    """Unreadable ownership is retried, not replaced by an unowned default."""
    path = s.root / "Library/Application Support/lidward/owner.json"
    path.parent.mkdir(parents=True)
    path.write_text("{")
    s.start("power=battery lid=closed battery=10 sd=1")
    s.wait("ownership error is visible", lambda: "ownership" in (s.status()["last_error"] or ""), 4)
    s.never("no unauthorised change", lambda: s.has("action"), 2)
    s.prior_owner()
    s.wait("read recovery enables cleanup", lambda: s.has("action", detail="SetSleepDisabled(false)"), 4)
    s.set("power=battery lid=closed battery=10 sd=0")
    s.wait("release confirmed", lambda: not s.status()["owned"], 4)
    s.never("no stale sleep", lambda: s.has("action", **WOULD_SLEEP), 2)


def stale_owner(s):
    """A zero observed during an owner read error protects the next external one."""
    path = s.root / "Library/Application Support/lidward/owner.json"
    path.parent.mkdir(parents=True)
    path.write_text("{")
    s.start("power=battery lid=closed battery=10 sd=0")
    s.wait("ownership unavailable", lambda: "ownership" in (s.status()["last_error"] or ""), 4)
    s.set("power=battery lid=closed battery=10 sd=1")
    s.wait("new external one", lambda: s.status()["sleep_disabled"] is True, 4)
    s.prior_owner(releasing=True)
    s.wait("older record readable again", lambda: s.has("recovered", action="owner_read"), 4)
    s.never("old ownership stays invalid", lambda: s.status()["owned"] or s.has("action"), 3)


def stale_clear_record(s):
    """The last daemon confirmed release but could not remove its old marker."""
    s.prior_owner(releasing=True)
    s.run.mkdir(parents=True)
    (s.run / "status.json").write_text(json.dumps(dict(
        owned=False, sleep_disabled=False, pid=42, dry_run=False, updated_at=1)))
    s.start("power=battery lid=closed battery=10 sd=1")
    s.wait("new daemon reporting", lambda: s.status()["pid"] == s.proc.pid, 5)
    s.never("later external hold survives restart", lambda: s.status()["owned"] or s.has("action"), 3)


def rejected_commands(s):
    """Malformed options and a duplicate daemon cannot change power."""
    s.start("power=ac lid=closed")
    s.wait("holding", lambda: holding(s, "ac"), 5)
    pid = s.status()["pid"]
    for args, code in [(("daemon", "--dry-run"), 1), (("set", "--for", "25h"), 2),
                       (("logs", "--since", "9223372036854775807s"), 2)]:
        r = s.cli(*args)
        (s.ok if r.returncode == code else s.fail)("rejected " + " ".join(args), f"exit {r.returncode}")
    s.never("same automatic session", lambda: s.status()["pid"] != pid or not holding(s, "ac"), 2)


def always_on(s):
    """The lasting choice holds through unplugging and reconnecting. Only a new choice ends it."""
    s.conditions(on_power=True, unlimited=True)
    s.start("power=ac lid=closed")
    s.wait("holds on AC", lambda: holding(s, "on") and s.chosen()["unlimited"], 5)
    m = s.mark()
    s.set("power=battery lid=closed")
    s.wait("unplugged", lambda: s.status()["power"] == "battery", 4)
    s.never("no release on battery", lambda: s.has("action", since=m) or not s.status()["display_held"]
            or not holding(s, "on"), 8)
    s.set("power=ac lid=closed")
    s.wait("reconnected", lambda: s.status()["power"] == "AC", 4)
    s.never("the choice stays", lambda: not holding(s, "on") or not s.chosen()["unlimited"], 4)
    s.set("power=battery lid=closed")
    s.wait("unplugged again", lambda: s.status()["power"] == "battery" and holding(s, "on"), 4)
    s.choose("--for", "off")
    s.wait("off on battery: release and sleep", lambda: released(s) and s.has("action", since=m, **WOULD_SLEEP), 5)
    s.choose("--on-power", "off")
    s.set("power=ac lid=open")
    s.wait("plugged in", lambda: s.status()["power"] == "AC", 4)
    s.never("power does not turn it on again", lambda: not released(s), 4)


def timer_on_battery(s):
    """A timer holds on battery until its time, then the Mac sleeps."""
    s.conditions(on_power=True, until=int(time.time()) + 15)
    s.start("power=battery lid=closed")
    s.wait("timer holds", lambda: holding(s, "timer") and s.chosen()["until"], 5)
    s.wait("time is up: release and sleep", lambda: released(s) and s.has("action", **WOULD_SLEEP), 20)
    if s.chosen()["until"] is not None:
        s.fail("ended timer still shown", "")


def timer_on_power(s):
    """A timer also holds on power, then gives way to the power."""
    s.conditions(on_power=False, until=int(time.time()) + 12)
    s.start("power=ac lid=open")
    s.wait("timer alone", lambda: holding(s, "timer") and not s.chosen()["on_power"], 5)
    s.wait("then off again", lambda: released(s) and s.chosen()["until"] is None, 16)
    s.conditions(on_power=True, until=int(time.time()) + 10)
    s.wait("timer with power", lambda: holding(s, "timer"), 4)
    m = s.mark()
    s.wait("the power takes over", lambda: holding(s, "ac"), 14)
    if s.has("action", since=m):
        s.fail("released in between", "")


def change_conditions(s):
    """Changes from the app apply within seconds. A broken file falls back to external power only."""
    path = s.control
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text('{"on_power":false,"until":null,"battery_floor":30,"closed_hours":4}')
    s.start("power=ac lid=open")
    s.wait("nothing to do", lambda: released(s) and s.chosen()["battery_floor"] == 30
           and not s.status().get("settings_error"), 5)
    s.choose("--floor", "50", "--closed-hours", "8")
    s.wait("both limits", lambda: (s.chosen()["battery_floor"], s.chosen()["closed_hours"]) == (50, 8), 4)
    s.choose("--for", "1h")
    s.wait("the timer keeps the rest", lambda: holding(s, "timer") and not s.chosen()["on_power"]
           and s.chosen()["battery_floor"] == 50, 4)
    s.set("power=battery lid=open battery=49")
    s.wait("chosen floor", lambda: s.phase() == "battery-low" and released(s), 4)
    s.set("power=battery lid=open battery=80")
    s.wait("recovered", lambda: holding(s, "timer"), 9)
    s.choose("--on-power", "on")
    s.never("the power leaves the timer alone", lambda: not holding(s, "timer"), 3)
    s.choose("--for", "off")
    s.wait("ending it keeps the switch for power", lambda: released(s) and s.chosen()["on_power"]
           and s.chosen()["until"] is None, 14)
    path.write_text('{"unlimited": true, "on_power": true, "battery_floor": 1}')
    s.wait("broken file: no hold on battery", lambda: released(s) and s.status().get("settings_error")
           and (s.chosen()["battery_floor"], s.chosen()["lock_on_open"]) == (20, True), 4)
    s.set("power=ac lid=open")
    s.wait("broken file: external power only", lambda: holding(s, "ac") and s.status().get("settings_error"), 14)
    path.unlink()
    s.wait("no file: nothing was chosen", lambda: released(s) and not s.status().get("settings_error"), 14)
    elsewhere = s.root / "elsewhere.json"
    elsewhere.write_text('{"unlimited": true}')
    path.symlink_to(elsewhere)
    s.wait("a link is never followed", lambda: s.status().get("settings_error") and holding(s, "ac"), 14)
    if s.has("action", **WOULD_SLEEP):
        s.fail("slept with the lid open", "")


def closed_limit(s):
    """After the chosen hours awake in a bag the Mac may sleep, even across a service restart."""
    state = s.root / "Library/Application Support/lidward/runstate.json"
    s.conditions(unlimited=True, closed_hours=2)
    s.start("power=battery lid=closed")
    s.wait("holds on battery", lambda: holding(s, "on"), 5)
    time.sleep(3)
    s.stop()
    saved = json.loads(state.read_text())
    if not saved["protection"]["closed_ms"]:
        s.fail("closed time not recorded", str(saved["protection"]))
    saved["protection"]["closed_ms"] = 2 * 3600_000 - 6000
    state.write_text(json.dumps(saved))
    m = s.mark()
    s.start("power=battery lid=closed")
    s.wait("resumes the count", lambda: s.phase() == "closed-limit" and released(s), 15)
    s.wait("and asks for sleep", lambda: s.has("action", since=m, **WOULD_SLEEP), 4)
    s.never("stays released", lambda: s.phase() != "closed-limit", 6)
    s.set("power=battery lid=open")
    s.never("one open reading is not enough", lambda: s.phase() != "closed-limit", 3)
    s.wait("opening the lid starts over", lambda: holding(s, "on"), 7)


def heat_after_a_cut(s):
    """A long wait for the power must not hide that the battery gets hot."""
    s.conditions(on_power=True, power_wait=300)
    s.start("power=ac lid=closed celsius=35")
    s.wait("awake on AC", lambda: holding(s, "ac"), 5)
    s.set("power=battery lid=closed celsius=35")
    s.wait("waits for the power", lambda: (s.status() or {}).get("grace_remaining_s"), 5)
    s.set("power=battery lid=closed celsius=46")
    s.wait("stops and sleeps", lambda: s.phase() == "thermal" and released(s) and s.has("action", **WOULD_SLEEP), 80)


def lower_floor(s):
    """The margin above the floor is there against flicker, not against the user."""
    s.conditions(unlimited=True, battery_floor=50)
    s.start("power=battery lid=closed battery=47")
    s.wait("too low", lambda: s.phase() == "battery-low", 5)
    s.choose("--floor", "45")
    s.wait("on again at 47%", lambda: holding(s, "on"), 9)
    s.set("power=battery lid=closed battery=44")
    s.wait("stops below the new floor", lambda: s.phase() == "battery-low", 5)
    s.set("power=ac lid=closed battery=40")
    s.wait("no current reading", lambda: s.status()["power"] == "AC", 4)
    s.choose("--floor", "42")
    s.never("40% is below that, too", lambda: s.phase() != "battery-low", 9)


def app_in_the_trash(s):
    """Without the app the service turns off and goes, but never under a closed lid."""
    s.conditions(on_power=True, lock_on_open=True)
    app = s.control.with_name("app")
    app.write_text("/Applications/No Such Lidward.app\n0")
    s.start("power=ac lid=closed")
    s.wait("holding", lambda: holding(s, "ac"), 5)
    s.never("not while closed", lambda: not holding(s, "ac"), 20)
    s.set("power=ac lid=open")
    s.wait("still locks as it opens", lambda: s.has("action", action="pmset_displaysleepnow"), 4)
    s.never("not at once", lambda: not holding(s, "ac"), 50)
    s.wait("off, then removed", lambda: released(s) and s.has("removed", "would remove"), 15)
    s.never("for good", lambda: not released(s) or s.count("abandoned") > 1, 5)
    app.write_text("/Applications\n0")
    s.wait("any other place says nothing", lambda: holding(s, "ac"), 15)


def app_moved(s):
    """An app that was moved or renamed is still there. Once it is in the Trash or deleted, the service goes."""
    s.conditions(on_power=True)
    app = s.app()
    s.start("power=ac lid=closed")
    s.wait("holding", lambda: holding(s, "ac"), 5)
    app = app.rename(app.with_name("Awake.app"))
    s.set("power=ac lid=open")
    s.never("renamed", lambda: not holding(s, "ac"), 75)
    (s.root / "Tools").mkdir()
    app = app.rename(s.root / "Tools/Lidward.app")
    s.never("moved", lambda: not holding(s, "ac"), 12)
    (s.root / ".Trash").mkdir()
    app = app.rename(s.root / ".Trash/Lidward.app")
    s.wait("in the Trash", lambda: released(s) and s.has("removed", "would remove"), 15)
    app = app.rename(s.root / "Lidward.app")
    s.wait("taken out again", lambda: holding(s, "ac"), 15)
    m = s.mark()
    app.rmdir()
    s.wait("deleted", lambda: released(s) and s.has("removed", "would remove", since=m), 80)


def app_put_back(s):
    """The service looks once more before it goes, not only every 10 seconds."""
    s.conditions(on_power=True)
    app = s.app()
    app.rmdir()
    s.start("power=ac lid=closed")
    time.sleep(6)
    s.set("power=ac lid=open")
    time.sleep(57)
    app.mkdir()
    s.never("stays", lambda: not holding(s, "ac") or s.has("abandoned"), 14)


def app_on_a_dead_server(s):
    """A look at the app that never returns keeps nothing from stopping."""
    s.conditions(unlimited=True)
    s.control.with_name("app").write_text("/gone-server/Applications/Lidward.app\n0")
    s.start("power=battery lid=closed battery=80")
    s.wait("holds on battery", lambda: holding(s, "on"), 5)
    s.wait("looks at the app", lambda: "looking" in (s.root / "daemon.out").read_text(), 20)
    s.never("still answers", lambda: time.time() - s.status()["updated_at"] > 20, 40)
    s.set("power=battery lid=closed battery=4")
    s.wait("stops on a low battery", lambda: s.phase() == "battery-low" and released(s), 8)


def heat_in_a_bag(s):
    """On battery with the lid closed, macOS's warning counts one level sooner."""
    s.conditions(unlimited=True)
    s.start("power=battery lid=closed thermal=2")
    s.wait("holds on battery", lambda: holding(s, "on"), 5)
    s.never("not before a minute", lambda: s.phase() == "thermal", 50)
    s.wait("stop and sleep", lambda: s.phase() == "thermal" and released(s) and s.has("action", **WOULD_SLEEP), 17)


SCENARIOS = [fresh_install, manual_and_off, open_only, heat_choice, heat_below, heat_in_a_bag, heat_after_a_cut, lower_floor, app_in_the_trash, app_moved, app_put_back, app_on_a_dead_server, power_wait, always_on,
             timer_on_battery, timer_on_power, change_conditions, closed_limit, lid_close_unplug, power_cut, flickering_power, lock_on_open, unplug_then_close,
             battery_floor, thermal_ac, thermal_battery,
             weak_reconnect, thermal_unknown_power, restart_thermal, restart_hot_battery, full_disk, restart_drain,
             bag_check, bag_after_sleep, conflict, release_retry, foreign_flag, close_during_release,
             restart_during_release, prior_boot_owner, missing_owner, stale_owner, stale_clear_record,
             rejected_commands]


def run(fn, results):
    s = Sim(fn.__name__)
    try:
        fn(s)
    except Exception as e:
        s.fail("crashed", repr(e))
    finally:
        s.stop()
    wrong = [p for p in problems(s.log.read_text().splitlines()) if "did not stop cleanly" not in p]
    (s.fail if wrong else s.ok)("the log shows no problem", "; ".join(wrong))
    results[fn.__name__] = (fn.__doc__.strip().splitlines()[0], s.checks, time.monotonic() - s.t0)


def main():
    todo = [f for f in SCENARIOS if not ONLY or f.__name__ in ONLY]
    unknown = ONLY.difference(f.__name__ for f in todo)
    if unknown:
        sys.exit("unknown scenarios: " + ", ".join(sorted(unknown)))
    print(f"lidward: {subprocess.run([BIN, '--version'], capture_output=True, text=True).stdout.strip()}")
    print(f"roots:   {BASE}/<scenario>\n")
    results = {}
    threads = [threading.Thread(target=run, args=(f, results)) for f in todo]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    failed = 0
    for f in todo:
        doc, checks, took = results[f.__name__]
        bad = [c for c in checks if not c[0]]
        failed += len(bad)
        print(f"{'PASS' if not bad else 'FAIL'}  {f.__name__} ({took:.0f}s) — {doc}")
        for ok, what, detail in checks:
            print(f"      {'ok  ' if ok else 'FAIL'} {what}  [{detail}]")
    print(f"\n{len(todo)} scenarios, {sum(len(r[1]) for r in results.values())} checks, {failed} failed")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
