# Lidward

[한국어](README.ko.md)

A free, open-source menu bar app that keeps a closed MacBook awake, so you can reach it remotely or let a job finish. For Apple Silicon and macOS 26 or later. You bring your own remote access app.

![The Lidward panel turned off, and turned on for 2 hours](docs/images/panel-en.jpg)

[Download the latest version](https://github.com/jukqaz/lidward/releases/latest) · [Build it yourself](CONTRIBUTING.md)

## Turning it on

Click the lighthouse in the menu bar and turn on the switch. Until then Lidward does nothing.

- **Stay on**: choose 15 minutes to 12 hours, or no limit. It turns on right away, and the switch uses the same time from then on. This works on battery, too.
- **Turn on while plugged in**: choose this in the settings to turn it on whenever you connect power. It turns off 20 seconds after you unplug. You can have it turn off at once, or wait up to 10 minutes.

What you switch yourself always comes first. A time you chose goes on when you unplug. Turned off while plugged in, it stays off until you connect power again. While Lidward is on, closing the lid doesn't put the Mac to sleep, unless you choose that in the settings.

Lidward pauses, whatever you chose, when:

- the battery drops below 20% while draining. You can choose 10% to 50%, but not turn it off.
- the battery stays at 50 °C or more for a minute with the lid closed. You can choose 40 to 55 °C and 30 seconds to 3 minutes. It resumes more than 3 °C below that. On battery the limit is 5 °C lower, because a closed Mac may be in a bag; you can turn that off. If macOS itself reports overheating, Lidward pauses at any temperature, and that can't be turned off.
- it has been awake on battery with the lid closed for 4 hours. You can choose 1 to 12, or no limit. Open the lid or connect power to start over.

A pause never changes your choice: Lidward resumes when the cause is gone.

An external display or another app can also keep a Mac awake. If you chose **No limit**, turn it off before the Mac goes in a bag.

## Install

1. Copy `Lidward.app` to `/Applications` and open it. The app is not notarized by Apple, so macOS blocks it the first time: choose **Open Anyway** in **System Settings › Privacy & Security**. If macOS says the app is damaged, don't open it and read [Apple's advice](https://support.apple.com/102445).
2. Click the lighthouse in the menu bar, choose **Install** and enter an administrator password once.

Lidward checks for a new version once a day and only tells you. In its settings you can let it install updates automatically, or stop checking. It downloads releases from this repository without an account and installs one only if its signature matches the key built into the app. Copies you build yourself have no key and don't update.

## Use

While Lidward is on, closing the lid dims the built-in screen to 0%, and opening it brings your brightness back. **While closed, the Mac is not locked:** an external display or a remote session still shows your desktop.

The last line of the panel shows the battery and its time left, its temperature and the lid. The gear opens the settings:

| Tab | What you can choose |
|---|---|
| General | Updates, open at login, how long in the menu bar (the time left to the second, ∞ for no limit, a plug while plugged in), and notifications (when it pauses by itself, 1, 5 or 10 minutes before the time is up, after 4 to 24 hours without a limit, and at a battery temperature with the lid closed). **Restart with FileVault** asks for an administrator password, restarts now and skips the disk password, just once. |
| Keep Awake | Turn on while plugged in, and how long to wait after unplugging. When the time is up: only turn off Keep Awake, turn off the screen, or sleep. When the lid closes: stay awake, stay awake and lock on opening, or sleep. If Wi-Fi drops while closed: turn it off and on after 1 to 10 minutes, but never turn on Wi-Fi you turned off. Without input: keep the screen on, dim it to a minimum brightness, or turn it off as set in macOS. **Lock on opening** turns the screen off to lock the Mac, so macOS must require the password **immediately**; the settings tell you if it doesn't. |
| Auto Pause | The battery level, the time closed on battery, and the battery temperature and how long it has to last. It shows the temperature now and the highest this battery ever recorded. |
| Status | The power the Mac uses, other apps that keep the Mac awake, and recent activity. It also tells you if macOS is set to log you out automatically. |

At first the screen stays on, it tells you about updates and the limits for pausing are set. Everything else is off. Lidward never changes Low Power or High Power Mode.

Without the app, your Mac still stays awake as you chose. Screen brightness, notifications, reconnecting Wi-Fi and what follows a time need the app to be open. If you quit while Lidward is on, it asks whether to leave it on.

The app follows your Mac's language: Korean, or English for everything else. To choose one just for Lidward, use System Settings › General › Language & Region › Applications.

## Command line

```sh
lidward status
lidward set --for 3h
lidward set --for forever --floor 30
lidward set --heat-stop 45 --heat-secs 30
lidward set --for off
lidward set --on-power on --awake-closed on
lidward set --help
lidward others
lidward doctor
lidward logs --since 15m
```

`lidward logs` shows what the service and the app did, in order. The logs stay on this Mac.

## Uninstall

Connect power, open the lid and wait for the brightness to return. Quit the app, run `sudo lidward uninstall`, then move the app to the Trash. Logs stay in `/var/log/lidward` and `~/Library/Logs/Lidward`.

---

[Contributing](CONTRIBUTING.md) and the design documents are in Korean. Issues and pull requests in English are welcome. [Report a security problem privately](https://github.com/jukqaz/lidward/security/advisories/new).

[MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE)
