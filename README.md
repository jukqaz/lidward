# Lidward

[한국어](README.ko.md)

A free, open-source menu bar app that keeps a closed MacBook awake, so you can reach it remotely or let a job finish. For Apple Silicon and macOS 26 or later. You bring your own remote access app.

![The Lidward panel turned on by hand, and by a trigger](docs/images/panel-en.jpg)

[Download the latest version](https://github.com/jukqaz/lidward/releases/latest) · [Build it yourself](CONTRIBUTING.md)

## Turning it on

Click the lighthouse in the menu bar. Nothing is on until you choose it.

- **Manual** turns it on now. The arrow next to it offers 15 minutes to 12 hours, or no limit. Power and triggers don't matter.
- **Off** turns it off now, along with any trigger that is met. That trigger counts again once it has ended and starts anew.
- **Triggers** turn it on and off by themselves once you enable them in the settings. Plugged in, External display, Video calls, Presenting and Working hours are ready to use, or combine power, a display, apps and a time of day in your own.

Manual always comes first: it stays on when a trigger ends, and when its time is up, the triggers decide. While Lidward is on, closing the lid doesn't put the Mac to sleep.

Lidward pauses, whatever you chose, when:

- the battery drops below 20% while draining. You can choose 10% to 50%, but not turn it off.
- it gets too hot with the lid closed. On battery it pauses one level sooner, because a closed Mac may be in a bag. The pause when too hot can't be turned off.
- it has been awake on battery with the lid closed for 4 hours. You can choose 1 to 12, or no limit. Open the lid or connect power to start over.

A pause never changes your choice: Lidward resumes when the cause is gone.

An external display or another app can also keep a Mac awake. If you chose **No limit**, turn it off before the Mac goes in a bag.

## Install

1. Copy `Lidward.app` to `/Applications` and open it. The app is not notarized by Apple yet. If macOS says it is damaged, stop and read [Apple's advice](https://support.apple.com/102445).
2. Click the lighthouse in the menu bar, choose **Install** and enter an administrator password once.

Lidward checks for a new version once a day and only tells you. In its settings you can let it install updates automatically, or stop checking. It downloads releases from this repository without an account and installs one only if its signature matches the key built into the app. Copies you build yourself have no key and don't update.

## Use

While Lidward is on, closing the lid dims the built-in screen to 0%, and opening it brings your brightness back. **While closed, the Mac is not locked:** an external display or a remote session still shows your desktop.

The last line of the panel shows the battery, temperature and lid. Click it for more, including power use. The gear opens the settings:

| Tab | What you can choose |
|---|---|
| General | New versions, open at login, time left in the menu bar, and notifications: when it pauses for safety, 5 minutes before it ends, when it turns on or off. **Restart with FileVault** asks for an administrator password, restarts now and skips the disk password, just once. |
| Triggers | Enable, edit and add triggers. Any one of them turns Lidward on; all conditions inside a trigger have to be met. Choose whether to turn off at once when a trigger ends or up to 30 minutes later. With 20 seconds, a short power cut doesn't put the Mac to sleep. Except for power, triggers need Lidward to be open. |
| Screen | When idle: stay on, dim to a minimum brightness, or turn off as set in macOS. **Lock when the lid opens** turns the screen off to lock a Mac that stayed on while closed. macOS must require the password **immediately**; the settings tell you if it doesn't. |
| Safety | The battery level and the time after which Lidward pauses, what to do when a closed Mac gets warm or hot (nothing, notify, pause) and how long that has to last. **Reconnect lost Wi-Fi** turns Wi-Fi off and on, and never turns on Wi-Fi you turned off. |
| Status | Battery and time left, temperature, lid, power use, other apps that keep the Mac awake, and recent activity. |

At first the screen stays on, new versions are announced and the safety limits are set. Everything else is off. Lidward never changes Low Power or High Power Mode.

Manual and the power trigger work without the app. If you quit while Lidward is on, it asks whether to leave it on.

The app follows your Mac's language: Korean, or English for everything else. To choose one just for Lidward, use System Settings › General › Language & Region › Applications.

## Command line

```sh
lidward status
lidward set --for 3h
lidward set --for forever --floor 30
lidward set --for off
lidward set --on-power on --linger 20s
lidward set --help
lidward others
lidward doctor
lidward logs --since 15m
```

## Uninstall

Connect power, open the lid and wait for the brightness to return. Quit the app, run `sudo lidward uninstall`, then move the app to the Trash. Logs stay in `/var/log/lidward`.

---

[Contributing](CONTRIBUTING.md) and the design documents are in Korean. Issues and pull requests in English are welcome. [Report a security problem privately](https://github.com/jukqaz/lidward/security/advisories/new).

[MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE)
