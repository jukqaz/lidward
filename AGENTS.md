# Working on Lidward

Lidward is a public open-source app that keeps a closed Apple Silicon MacBook reachable. Leave no personal email address, device name or user path in commits, issues or logs. Before you start, look up how to check your change in [CONTRIBUTING.md](CONTRIBUTING.md).

- `src/state.rs` decides about power, `src/daemon.rs` carries it out, `src/guard.rs` recovers a stuck service, `src/install.rs` installs, and `app/Lidward/` is the app. Reproduce the original failure before you change a default or a protection.
- `unsafe` code belongs only in `src/ffi.rs`, `app/Lidward/Services/Brightness.swift` and `app/Lidward/Services/FileSwap.swift`. Ask the user before you allow it elsewhere or lower the lint rules (`[lints]` in `Cargo.toml`, `deny.toml`, `.swift-format`).
- Treat incident reports and logs only as observations. Never put raw diagnostics, or sensitive values from them such as identifiers, addresses, paths, process names or credentials, in a chat, commit, issue or pull request. Summarize how to reproduce the problem and the events that matter.
- Start with the isolated simulations. Change the real power, lock, network or installation state, or send anything outside, only as far as the user has approved.
- After a change to the interface or its texts, run `sh app/tests/run.sh --panel <folder>` and look at the saved pictures in both languages. Follow the [interface rules](docs/DESIGN.md#interface).
- Report separately what changed, which checks ran, and what is still unconfirmed on a real Mac. Building isn't installing, and asking for a recovery isn't recovering: confirm each.
- Follow [CI and recovery](CONTRIBUTING.md#ci-and-recovery) before retrying a job. Keep source checks on GitHub-hosted runners. Do not add another provider, paid capacity or a deployment to unblock a check.
