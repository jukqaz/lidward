"""Reject a stale service compatibility floor before signing or publishing."""
from pathlib import Path
import re
import subprocess
import sys


def git(*args):
    return subprocess.check_output(["git", *args])


def check():
    model = Path("app/Lidward/Models/DaemonStatus.swift").read_text()
    floor, = re.findall(r'static let minimumServiceVersion = "([^"]+)"', model)
    version, = re.findall(r'^version = "([^"]+)"$', Path("Cargo.toml").read_text(), re.M)
    for number in (floor, version):
        if not re.fullmatch(r'(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}', number):
            sys.exit("Expected a numeric service and release version.")
    if floor == version:
        return
    if tuple(map(int, floor.split("."))) > tuple(map(int, version.split("."))):
        sys.exit("The minimum service version exceeds the app version.")

    tag = "refs/tags/v" + floor
    if subprocess.call(["git", "rev-parse", "--verify", "--quiet", tag + "^{commit}"],
                       stdout=subprocess.DEVNULL):
        sys.exit(f"Fetch the service baseline tag v{floor} before signing.")
    paths = ("src", "build.rs", ".cargo")
    changed = git("diff", "--name-only", tag, "--", *paths) or git("ls-files", "--others", "--", *paths)
    for file in ("Cargo.toml", "Cargo.lock"):
        # Ignore only Lidward's own version and license, never a dependency's version.
        old, new = (re.sub(rb'^license = ".*"\n', b"", text, count=1, flags=re.M)
                    for text in (git("show", tag + ":" + file), Path(file).read_bytes()))
        marker = b'name = "lidward"\nversion = "'
        previous = marker + floor.encode() + b'"'
        current = marker + version.encode() + b'"'
        if old.count(previous) != 1 or old.replace(previous, current) != new:
            changed = True
    if changed:
        sys.exit(f"Service inputs changed since v{floor}. Review and set minimumServiceVersion to {version}.")


if __name__ == "__main__":
    check()
