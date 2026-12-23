# Lidward

[한국어](README.ko.md)

A free, open-source menu bar app that keeps a closed MacBook awake, so you can reach it remotely or let a job finish. For Apple Silicon and macOS 26 or later. You bring your own remote access app.

![The Lidward panel while keeping the Mac awake, and while off](docs/images/panel-en.jpg)

[Download the latest version](https://github.com/jukqaz/lidward/releases/latest) · [Build it yourself](CONTRIBUTING.md)

## When it stays on

Click the lighthouse in the menu bar and pick one. It stays that way until you change it.

| Keep awake | What it does |
|---|---|
| **Off** | Your Mac sleeps as usual. |
| **Auto** (at first) | On while power is connected. |
| **Always On** | Stays on when unplugged too. |

**Keep on for** 30 minutes, 1, 2 or 4 hours works on any power source and then goes back to your choice. While Lidward is on, closing the lid doesn't put the Mac to sleep, and the screen doesn't turn off.

If the power goes away on **Auto** with the lid closed, Lidward waits 20 seconds. Nothing happens if it comes back in time; otherwise the Mac goes to sleep. If the power keeps cutting out, the time without it adds up to those 20 seconds.

Lidward pauses, whatever you chose, when:

- the battery drops below 20% while draining. You can choose 10% to 50%, but not turn it off.
- it stays hot for a minute with the lid closed. On battery the limit is one level lower, because a closed Mac may be in a bag.
- it has been awake on battery with the lid closed for 4 hours. You can choose 1 to 12. Open the lid or connect power to start over.

A pause never changes your choice: Lidward resumes when the cause is gone.

An external display or another app can also keep a Mac awake. If you chose **Always On**, turn it off before the Mac goes in a bag.

## Install

1. Copy `Lidward.app` to `/Applications` and open it. The app is not notarized by Apple yet. If macOS says it is damaged, stop and read [Apple's advice](https://support.apple.com/102445).
2. Click the lighthouse in the menu bar, choose **Install** and enter an administrator password once.

**Automatic updates** checks once a day. Lidward downloads releases from this repository without an account and installs one only if its signature matches the key built into the app. Copies you build yourself have no key, so updates stay off.

## Use

Closing the lid dims the built-in screen to 0%, and opening it brings your brightness back.

When you open a Mac that stayed on while closed, Lidward turns the screen off to lock it. Press any key and macOS asks for your password. This needs macOS to require the password **immediately** (System Settings › Lock Screen); Lidward tells you in its settings if it doesn't. The same happens if you work closed with an external display and open the lid. **While closed, the Mac is not locked:** an external display or a remote session still shows your desktop.

The last line of the panel shows the battery, temperature and lid. Click it for more, including power use. The gear opens the settings:

| Tab | What's there |
|---|---|
| General | Updates, open at login, notify when paused, time left in the menu bar, quit. **Restart with FileVault** asks for an administrator password, restarts now and skips the disk password, just once. |
| Keep Awake | **Dim when idle** lowers the screen to the **minimum brightness** while the lid is open and nobody uses the Mac, and brings it back when you do. Off at first. Also the battery level at which Lidward pauses, and how long it stays on when closed on battery. **Lock when the lid opens** is on at first. **Reconnect Wi-Fi** turns Wi-Fi off and on when a closed Mac has had no network for 3 minutes, at most every 10 minutes, and never turns on Wi-Fi you turned off. It is off at first and needs the app running. |
| Status | Battery and time left, temperature, lid, power use, other apps that keep the Mac awake, and recent activity. |

The power service runs without the app. If you quit while Lidward is on, it asks whether to leave it on.

The app follows your Mac's language: Korean, or English for everything else. To choose one just for Lidward, use System Settings › General › Language & Region › Applications.

## Command line

```sh
lidward status
lidward set --mode on --floor 30
lidward set --timer 3h
lidward set --lock-on-open off
lidward others
lidward doctor
lidward logs --since 15m
```

## Uninstall

Connect power, open the lid and wait for the brightness to return. Quit the app, run `sudo lidward uninstall`, then move the app to the Trash. Logs stay in `/var/log/lidward`.

---

[Contributing](CONTRIBUTING.md) and the design documents are in Korean. Issues and pull requests in English are welcome. [Report a security problem privately](https://github.com/jukqaz/lidward/security/advisories/new).

[MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE)
