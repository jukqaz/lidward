# Contributing

Read the [ground rules](AGENTS.md) and the [design](docs/DESIGN.md) first.

## Checks

You need an Apple Silicon Mac with Rust and the Xcode Command Line Tools. From the root of the repository:

```sh
sh scripts/check.sh
```

This runs every check at once and keeps only the output of those that fail. The simulations use a clock five times faster, and CI repeats them once a week at real speed. While you work, run only what you need:

```sh
cargo test --locked
cargo build --locked && SPEED=5 python3 -B scripts/field-sim.py target/debug/lidward power_wait
sh app/tests/run.sh --panel <folder> pictures
```

- For documents, check paths, links and commands, and run `git diff --check`.
- `cargo test --locked -- --ignored` briefly makes a real request to keep the display on. `sh app/tests/handoff.sh` replaces and restores a test app, and needs a logged-in Mac. Neither tests the installed version.

`--panel` puts simulated states into the real panel and settings window, checks them, and saves pictures in both languages. It doesn't touch the installed app or service. Opening the app you built does control the real service and screen, so follow the [field tests](docs/FIELD-TESTS.md).

## CI and recovery

Check documentation locally as described above. For code, run the relevant checks before opening a PR. [CI](.github/workflows/ci.yml) and [CodeQL](.github/workflows/codeql.yml) run on PRs, on matching pushes to `main` and weekly. The PR scan covers Actions, Python and Rust. The main and weekly scans also cover Swift.

Before retrying, compare the run's commit with the PR head and check for a queued or running job. Fix test failures in the branch. If GitHub cannot start a job, keep local results separate, wait for capacity and rerun only the missing or failed checks on the current commit. Keep the [merge and release requirements](#pull-requests-and-releases) in place.

## Code and texts

- English comes first: `tr("English", "한국어")`. The [Korean guide](README.ko.md) is the only document in Korean. Keep it equal to the [README](README.md).
- No comments in the code. What the code can't say goes into the [design](docs/DESIGN.md), and why it changed into the commit. Only the reasons why `unsafe` is safe and texts that a command prints stay.
- If you change a field of the status, check the [app's parser](app/Lidward/Models/DaemonStatus.swift) and the [snapshots](src/snapshots/) together.
- Leave `app/tools/update-sign.swift` out of bulk formatting: a change can cost it access to the keychain.
- The app icon and the accent colour in `Resources` are generated from [AppIcon.png](app/tools/AppIcon.png), [AppIcon.svg](app/tools/AppIcon.svg) for the small sizes, and [make-icon.swift](app/tools/make-icon.swift). Only this needs Xcode. From `app/`:

```sh
swiftc -parse-as-library tools/make-icon.swift -o /tmp/make-icon
/tmp/make-icon tools/AppIcon.png tools/AppIcon.svg Lidward/Resources
```

## When something goes wrong

`python3 scripts/logreport.py --since 1d` finds the requests that failed and when. For another Mac, add the path of the `.log` file exported in Settings › Status. Then look at that time in the [status and the log](README.md#command-line): versions of the app, the CLI and the running service, power and lid, what was asked for, what happened, and whether it recovered. Check that `daemon.updated_at` moves on.

- The app and the service are replaced separately. If a new app doesn't start, the old one is put back. If that fails too, don't repeat the update: install a verified older app at the Mac itself.
- If replacing the service fails, the installer restores the old file and both launchd jobs. If you can't tell where it stopped, keep the files. To go back to an older service, check that it can read the settings, build it from approved source with `cargo build --release --locked`, and run `sudo ./target/release/lidward install`. Then confirm the version, the status updates and remote input again.

## When to release

- A fix for staying awake, safety, security or updates goes out at once. Everything else is collected into at most one release a week.
- A changed service asks everyone for the administrator password again, so such changes wait for each other and go out together.
- **1.0** comes when the [field tests](docs/FIELD-TESTS.md) pass on two different MacBooks, one of them with an external display, and four weeks go by without a fix to the service or the updater.

The films of the README are on the branch `media-1`, so that `main` stays small. For new films, push a new branch without history, `media-2`, change the links in both READMEs, and delete the old branch after the merge.

## Pull requests and releases

Work on a short `fix/…`, `feat/…` or `ci/…` branch. Squash into `main` once [CI](.github/workflows/ci.yml) and the automatic code review are done and the findings are dealt with. `main` takes only pull requests with passed checks. After a merge, CI skips changes to documents, the license or the publish workflow only. To release such a commit, run `ci.yml` on `main` by hand.

Commit with GitHub's private address (`…@users.noreply.github.com`). A merge on the web or with `gh` may use the account's main address, so check the author before merging.

1. **Key.** Once, on the signing Mac only and before the first build, run `sh app/tools/update-sign.sh init`. Installed apps accept only files signed with the first key, so its public key stays fixed in `verify-update.swift`, and nothing signed with another key is published. Keep an encrypted copy away from this Mac: `sh app/tools/key-backup.sh save FILE` asks for the keychain and a passphrase, and checks the copy. On a new signing Mac, run `sh app/tools/key-backup.sh restore FILE`, then `init`. Never store or send the key in another way. If the key and its copy are lost, no installed app can update again: everyone has to download a version with a new key by hand.
2. **Version.** Raise `X.Y.Z` in both `Cargo.toml` and `Cargo.lock`. If the service or a dependency changed, review `minimumServiceVersion` and the app tests. From a clean, merged `main`, run `sh app/build.sh && sh app/tools/update-sign.sh package && sh app/tools/release.sh verify`. If CI fails afterwards and the code changes, raise the version again.
3. **Publish**, once approved, with `sh app/tools/release.sh publish /path/to/notes.md`. It waits for CI on `main` and starts the [publish workflow](.github/workflows/publish.yml), which builds the commit again with the same Xcode and Rust, stops if anything but the signatures [differs](app/tools/same-build.py), and attests the ZIP. Then it checks the commit of the tag and the public files. If the runner doesn't have your Xcode yet, build with one it has. GitHub creates the tag `vX.Y.Z`, so don't push it. If only the connection or the last check fails, run `sh app/tools/release.sh check`. A published version is only ever fixed by a new one.
4. **Confirm** the [update and recovery](docs/DESIGN.md#updates-and-recovery) with [B6 and B10 to B12](docs/FIELD-TESTS.md#on-a-separate-mac). A verified file isn't yet a running version.
