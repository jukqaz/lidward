#!/bin/sh
# Separate from run.sh, which only compiles it: it needs Launch Services.
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d "${TMPDIR:-/tmp}/lidward-handoff.XXXXXXXX")
# Compile the fixture extension next to the controller to exercise private
# failure handling without exposing hooks in the shipping app.
cat Lidward/Stores/UpdateController.swift tests/updates/handoff.swift > "$out/Handoff.swift"
swiftc -wmo -swift-version 5 -parse-as-library Lidward/Services/AppUpdate.swift \
  Lidward/Services/FileSwap.swift Lidward/Services/LidwardCLI.swift Lidward/Support/Language.swift \
  Lidward/Support/AppLog.swift Lidward/Models/Options.swift "$out/Handoff.swift" -o "$out/HandoffTest"
if [ "${1-}" = compile ]; then
  rm "$out/Handoff.swift" "$out/HandoffTest"
  rmdir "$out"
  exit 0
fi

python3 -B - "$out" <<'PY'
import pathlib, plistlib, shutil, subprocess, sys, time, uuid

root = pathlib.Path(sys.argv[1]).resolve()
settings = pathlib.Path.home() / "Library/Preferences"
for mode in ["missing", "normal", "earlyCrash", "wrong", "noStart", "restore"]:
    base = root / mode
    identity = "io.github.jukqaz.lidward.handoff-test-" + str(uuid.uuid4())
    for folder, version in [("installed", "0.4.0"), ("candidate", "0.5.0")]:
        app = base / folder / "Test.app"
        contents = app / "Contents"
        executable = contents / "MacOS" / "HandoffTest"
        executable.parent.mkdir(parents=True)
        shutil.copy(root / "HandoffTest", executable)
        info = dict(CFBundleIdentifier=identity, CFBundleExecutable=executable.name,
                    CFBundlePackageType="APPL", CFBundleVersion=version,
                    CFBundleShortVersionString=version, CFBundleName="Lidward Handoff Test",
                    LSUIElement=True, Fixture=str(base), TestMode=mode)
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        subprocess.run(["codesign", "--force", "--sign", "-", app], check=True, stderr=subprocess.DEVNULL)
    installed = base / "installed/Test.app/Contents"
    subprocess.run([installed / "MacOS/HandoffTest"], timeout=35, check=True)
    events = base / "events"
    for _ in range(60):
        if mode != "normal" or "active" in events.read_text():
            break
        time.sleep(0.1)
    version = plistlib.loads((installed / "Info.plist").read_bytes())["CFBundleShortVersionString"]
    log = events.read_text().splitlines()
    if mode == "normal":
        assert version == "0.5.0" and log == ["waiting", "retiring", "active"], (mode, version, log)
    elif mode == "missing":
        assert version == "0.4.0" and log == ["previous active file"], (mode, version, log)
    elif mode == "restore":
        saved = plistlib.loads((base / "saved.app/Contents/Info.plist").read_bytes())
        assert version == "0.5.0" and saved["CFBundleShortVersionString"] == "0.4.0"
        assert log == ["previous active restore", "skipped 0.5.0"], (mode, version, log)
    else:
        assert version == "0.4.0" and log == ["previous active launch", "skipped 0.5.0"], (mode, version, log)
    subprocess.run(["defaults", "delete", identity], stderr=subprocess.DEVNULL)
    (settings / f"{identity}.plist").unlink(missing_ok=True)
    print("PASS  handoff", mode)
PY
