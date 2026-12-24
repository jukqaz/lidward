# Lidward

[한국어](README.ko.md)

A free, open-source menu bar app that keeps a closed MacBook awake, so you can reach it remotely or let a job finish. For Apple Silicon and macOS 26 or later. You bring your own remote access app.

![The Lidward panel turned off, and turned on for 2 hours](docs/images/panel-en.jpg)

[Download the latest version](https://github.com/jukqaz/lidward/releases/latest) · [Build it yourself](CONTRIBUTING.md)

## Turning it on

Click the small MacBook in the menu bar and turn on the switch. Until then Lidward does nothing. While it is on, the MacBook is solid and its eyes are open, or it shows a plug while it depends on power. Off, only its outline is left and the eyes are closed. In the settings you can show the time left next to it.

- **Stay on**: choose 30 minutes, 1, 2 or 5 hours, or **No Limit**. It turns on right away, and the switch uses the same time from then on. This works on battery, too. **If Plugged In** keeps it on only while power is connected.
- **Turn on while plugged in**: choose **If Plugged In**, or this in the settings, to turn it on whenever you connect power. It turns off 20 seconds after you unplug. In the settings you can have it turn off at once, or wait up to 10 minutes. With this on, the switch also stays on for as long as power is connected, not for the time you chose last.

What you switch yourself always comes first. A time you chose goes on when you unplug. Turned off while plugged in, it stays off until you connect power again. While Lidward is on, closing the lid doesn't put the Mac to sleep, unless you choose that in the settings.

Lidward pauses, whatever you chose, when:

- the battery drops below 20% while draining. You can choose 10% to 50%, but not turn it off.
- the battery stays at 50 °C or more for a minute with the lid closed. You can choose 40 to 55 °C. It resumes more than 3 °C below that. On battery the limit is 5 °C lower, because a closed Mac may be in a bag. Lidward also pauses when macOS itself reports a heat level of 3 out of 4, or 2 on battery, at any temperature. That can't be turned off.
- it has been awake on battery with the lid closed for 4 hours. You can choose 1 to 12, or no limit. Open the lid or connect power to start over.

A pause never changes your choice: Lidward resumes when the cause is gone.

An external display or another app can also keep a Mac awake. If you chose **No Limit**, turn it off before the Mac goes in a bag.

## Install

1. Copy `Lidward.app` to `/Applications` and open it. The app is not notarized by Apple, so macOS blocks it the first time: choose **Open Anyway** in **System Settings › Privacy & Security**. If macOS says the app is damaged, don't open it and read [Apple's advice](https://support.apple.com/102445).
2. Click the small MacBook in the menu bar, choose **Install** and enter an administrator password once. If a new version needs a new service, **Update** appears in the same place.

Lidward checks for a new version once a day and only tells you. In its settings you can let it install updates automatically, or stop checking. It downloads releases from this repository without an account and installs one only if its signature matches the key built into the app. Copies you build yourself have no key and don't update.

## Use

While Lidward is on, closing the lid dims the built-in screen to 0%, and opening it brings your brightness back. **While closed, the Mac is not locked:** an external display or a remote session still shows your desktop.

The last line of the panel shows the battery and its time left, its temperature and the lid. The gear opens the settings:

| Tab | What you can choose |
|---|---|
| General | Updates, open at login, the time left in the menu bar, and notifications (when it pauses by itself, 1, 5 or 10 minutes before the time is up, and at a battery temperature with the lid closed). |
| Keep Awake | Turn on while plugged in, and how long to wait after unplugging. When the time is up: only turn off Keep Awake, turn off the screen, or sleep. When the lid closes: stay awake, stay awake and lock on opening, or sleep. If Wi-Fi drops while closed: turn it off and on after 1 to 10 minutes, but never turn on Wi-Fi you turned off. Without input: keep the screen on, dim it to a minimum brightness, or turn it off as set in macOS. **Lock on opening** turns the screen off to lock the Mac, so macOS must require the password **immediately**; the settings tell you if it doesn't. |
| Auto Pause | The battery level, the time closed on battery, and the battery temperature. It shows the temperature now and the highest this battery ever recorded. |
| Status | Other apps that keep the Mac awake, how long it was on in the last 7 days with the lid closed and on battery, how often it paused by itself, and recent activity. |

At first the screen stays on, it tells you about updates and the limits for pausing are set. Everything else is off. Lidward never changes Low Power or High Power Mode.

Without the app, your Mac still stays awake as you chose. Screen brightness, notifications, reconnecting Wi-Fi and what follows a time need the app to be open. If you quit while Lidward is on, it asks whether to leave it on.

The app follows your Mac's language: Korean, or English for everything else. To choose one just for Lidward, use System Settings › General › Language & Region › Applications.

## Command line

```sh
lidward status
lidward set --for 3h
lidward set --for forever --floor 30
lidward set --heat-stop 45
lidward set --for off
lidward set --on-power on --awake-closed on
lidward set --help
lidward others
lidward logs --since 15m
```

`lidward logs` shows what the service and the app did, in order. The logs stay on this Mac.

## Uninstall

Open the lid, quit the app and move it to the Trash. If it was in an Applications folder, the service restores the sleep setting and removes itself 10 minutes later, once the lid is open. Moving the app on the same disk or renaming it keeps the service. To remove it at once, or if the app was elsewhere, run `sudo lidward uninstall`. Logs stay in `/var/log/lidward` and `~/Library/Logs/Lidward`.

---

[Contributing](CONTRIBUTING.md) and the design documents are in Korean. Issues and pull requests in English are welcome. [Report a security problem privately](https://github.com/jukqaz/lidward/security/advisories/new).

[MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE)
