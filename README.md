# Lidward

[한국어](README.ko.md)

A free, open-source menu bar app that keeps a closed MacBook awake, so you can reach it remotely or let a job finish. For Apple Silicon and macOS 26 or later. You bring your own remote access app.

![Lidward with a charger connected, and finishing a task on battery](docs/images/panel-en.png)

> **A new version is on its way.** There is no public release yet. You can [build it yourself](CONTRIBUTING.md).

## When it stays on

The panel shows what a closed Mac does on each supply. Click a row to change it. While Lidward keeps the Mac on, the screen doesn't lock.

| When the lid closes | You can choose | At first |
|---|---|---|
| **Charger** | Stay on, or sleep | Stay on |
| **Battery** | Sleep, stay on until the task ends, or stay on for 30 minutes to 4 hours | Sleep |

A battery choice counts once. When the time is up, or the task ends on battery, the row goes back to **Sleep**, so you don't have to remember to turn it off before the Mac goes in a bag. You can choose it before you unplug.

**Until the task ends** waits for:

- Claude Code or Codex at work. Lidward looks at when their session logs last changed and whether they are running a command. It never reads the logs, and it notices the end about 6 minutes after the last activity. A single command counts for up to an hour. This needs the app to be open and the agent to use its usual folder in your home folder.
- any command-line tool that asks macOS to stay awake, such as `caffeinate -i make`. It ends a minute after the tool stops asking.

Apps such as music players, video calls and remote desktops ask macOS to stay awake all the time, so they don't count. For other agents and longer commands, choose a time.

Lidward lets the Mac sleep anyway when:

- the battery drops below 20% while draining. You can choose 10% to 50%, but not turn it off.
- it stays hot for a minute with the lid closed. On battery the limit is one level lower, because a closed Mac may be in a bag.
- it has been awake on battery with the lid closed for 4 hours. Open the lid or connect power to start over.

An external display or another app can also keep a Mac awake. Check before you put it in a bag.

## Install

1. Copy `Lidward.app` to `/Applications` and open it. The app is not notarized by Apple yet. If macOS says it is damaged, stop and read [Apple's advice](https://support.apple.com/102445).
2. Click the menu bar icon, choose **Install Power Service…** and enter an administrator password once.

**Automatic Updates** checks once a day. Lidward downloads releases from this repository without an account and installs one only if its signature matches the key built into the app. Copies you build yourself have no key, so updates stay off.

## Use

Closing the lid dims the built-in screen to 0%, and opening it restores the brightness. **A dark screen is not a locked screen.**

The clock icon shows recent activity. The gear has the rest:

| Item | What it does |
|---|---|
| Dim When Idle | Dims the built-in screen while the lid is open and nobody uses the Mac. |
| Battery Cutoff | The battery level at which the Mac may sleep. |
| Restart with FileVault… | Restarts now and unlocks the disk by itself, just this once. |
| Open at Login, Automatic Updates | Turn each on or off. |
| Quit Lidward | Asks whether to keep the Mac on or allow sleep. The power service runs without the app. |

The app follows your Mac's language: Korean, or English for everything else. To choose one just for Lidward, use System Settings › General › Language & Region › Applications.

## Command line

```sh
lidward status
lidward set --task on --timer 3h --floor 30
lidward doctor
lidward logs --since 15m
```

## Uninstall

Connect power, open the lid and wait for the brightness to return. Quit the app, run `sudo lidward uninstall`, then move the app to the Trash. Logs stay in `/var/log/lidward`.

---

[Contributing](CONTRIBUTING.md) and the design documents are in Korean. Issues and pull requests in English are welcome. [Report a security problem privately](https://github.com/jukqaz/lidward/security/advisories/new).

[MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE)
