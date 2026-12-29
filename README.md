<div align="center">
<img src="docs/images/icon.png" width="112" alt="">
<h1>Lidward</h1>

Keeps a closed MacBook awake, so you can reach it remotely or let a job finish.

[Download](https://github.com/jukqaz/lidward/releases/latest) · [한국어](README.ko.md)
</div>

![The Lidward panel turned off, and turned on for 2 hours](docs/images/panel-en.jpg)

A free, open-source menu bar app for Apple Silicon and macOS 26 or later. You bring your own remote access app.

## Install

1. Copy `Lidward.app` to `/Applications` and open it. The app is not notarized by Apple, so macOS blocks it the first time: choose **Open Anyway** in **System Settings › Privacy & Security**. If macOS says the app is damaged, don't open it and read [Apple's advice](https://support.apple.com/102445).
2. Click the small MacBook in the menu bar, choose **Install** and enter an administrator password once. If a new version needs a new service, **Update** appears in the same place.

Once a day Lidward checks this repository for a new version and marks the gear in the panel with a dot. In the settings you can let it install updates automatically, or stop checking. It needs no account and installs a release only if its signature matches the key built into the app. An update removes the previous version and keeps your settings.

## Turn it on

Click the small MacBook and turn on the switch, or pick a time. Until then Lidward does nothing.

- **30m, 1h, 2h, 5h or No Limit** turns it on right away, on battery too. The switch uses the same time from then on.
- **If Plugged In** turns it on whenever you connect power, and off 20 seconds after you unplug. The settings let you turn it off at once, or wait up to 10 minutes. While power is connected, the switch then follows it too, not the time you chose last.

What you switch yourself comes first. A time you chose goes on when you unplug. Turned off while plugged in, it stays off until you connect power again.

The MacBook in the menu bar has its eyes open while Lidward is on, and closed when it is off. It shows a plug while it depends on power, two bars during a pause, and “!” when something needs a look. If the menu bar is too full to show it, open Lidward again: the panel appears.

While Lidward is on, closing the lid dims the built-in screen to 0%, and opening it brings your brightness back. **While closed, the Mac is not locked:** an external display or a remote session still shows your desktop.

## When it pauses

Whatever you chose, Lidward pauses when:

- **Battery:** it drops below 20% while draining. You can choose 10% to 50%.
- **Heat:** with the lid closed, the battery stays at 50 °C or more, or the heat level that macOS reports at 3 or more out of 4, for a minute. You can choose 40 to 55 °C. On battery the Mac may be in a bag, so the limits are 5 °C and one level lower.
- **Time:** it has been awake on battery with the lid closed for 4 hours. You can choose 1 to 12 hours, or no limit.

Your choice stays, and Lidward resumes when the cause is gone. The limits for the battery and heat can't be turned off.

The time limit also applies while you use an external display. In the settings you can ask for a notification 1, 5 or 10 minutes before.

A Mac on power with an external display stays awake with the lid closed even when Lidward is off, and so does one that another app keeps awake. If you chose **No Limit**, turn it off before the Mac goes in a bag.

## Settings

The gear in the panel opens them.

| Tab | What you can choose |
|---|---|
| General | Updates, open at login, the time left in the menu bar, and notifications: when it pauses, before the time is up, and at a battery temperature with the lid closed. |
| Keep Awake | **Turn on while plugged in**, and what happens after unplugging, when the time is up (turn off the screen, or sleep), when the lid closes (stay awake, lock on opening, or sleep), if Wi-Fi drops while closed (turn it off and on), and without input (dim or turn off the screen). |
| Auto Pause | The limits above, next to the temperature and the heat level now. |
| Status | Other apps that keep the Mac awake, the last 7 days, and recent activity, which you can export. |

**Lock on opening** turns the screen off to lock the Mac, so macOS must require the password **immediately**. The settings tell you if it doesn't.

Without the app, your Mac still stays awake as you chose. Screen brightness, notifications, Wi-Fi and what follows a time need the app to be open.

Lidward follows your Mac's language: Korean, or English for everything else.

## Command line

```sh
lidward --help
lidward status
lidward set --for 3h
lidward set --for off
lidward set --help
lidward logs --since 15m
```

`lidward logs` shows what the service and the app did, in order. The logs stay on this Mac.

**Settings › Status › Export** saves the last 7 days as one file, together with the times macOS really slept and woke. It has the Mac's model and macOS version, but no names of users, networks or other apps.

## If the service is switched off

Switching `lidward` off under **Background App Activity** in System Settings › General › Login Items also turns off Keep Awake. Press **System Settings** in the panel and switch both `lidward` items on: Lidward goes on as you chose.

## Uninstall

Open the lid, quit the app and move it to the Trash. If it was in an Applications folder, the service restores the sleep setting and removes itself 10 minutes later, once the lid is open. To remove it at once, or if the app was elsewhere or `lidward` is switched off in System Settings, run `sudo lidward uninstall`. Logs stay in `/var/log/lidward` and `~/Library/Logs/Lidward`.

## Contributing

Issues and pull requests in English or Korean are welcome. The documents for [building](CONTRIBUTING.md) and the [design](docs/DESIGN.md) are in Korean. Please [report security problems privately](https://github.com/jukqaz/lidward/security/advisories/new).

[MIT](LICENSE)
