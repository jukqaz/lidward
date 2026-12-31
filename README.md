<div align="center">
<img src="docs/images/icon.png" width="112" alt="">
<h1>Lidward</h1>

Keeps a closed MacBook awake, so you can reach it from anywhere or let a long job finish.

[Download](https://github.com/jukqaz/lidward/releases/latest) · [한국어](README.ko.md)

<a href="https://cdn.jsdelivr.net/gh/jukqaz/lidward@media-1/lidward-en.mp4"><img src="https://raw.githubusercontent.com/jukqaz/lidward/media-1/film-en.webp" width="100%" alt="A 28 second film: an export stops at 63% when the lid closes, and finishes with the lid closed once Lidward is on"></a>

[Watch it with sound](https://cdn.jsdelivr.net/gh/jukqaz/lidward@media-1/lidward-en.mp4)
</div>

<table>
<tr>
<td width="33%"><img src="docs/images/feature-awake.jpg" alt=""></td>
<td width="33%"><img src="docs/images/feature-pause.jpg" alt=""></td>
<td width="33%"><img src="docs/images/feature-lock.jpg" alt=""></td>
</tr>
<tr>
<td valign="top"><b>Awake while closed</b><br>For 30 minutes, with no limit, or while plugged in. On battery too. The screen goes to 0% when you close it and back to your brightness when you open it.</td>
<td valign="top"><b>Pauses before it hurts</b><br>At 50°C, at 20% battery, or after 4 hours closed on battery. You choose the limits, and it resumes when the cause is gone.</td>
<td valign="top"><b>Locks when opened</b><br>Leave it running and closed. Whoever opens it meets the password first.</td>
</tr>
</table>

<img src="docs/images/panel-en.jpg" width="100%" alt="The Lidward panel turned off, and turned on for 2 hours">

A free, open-source menu bar app for Apple Silicon and macOS 26 or later. No account, no ads, and [no logs sent unless you agree](#what-is-sent). You bring your own remote access app.

## Install

1. [Download](https://github.com/jukqaz/lidward/releases/latest) `Lidward-macOS-arm64.zip`, open it, and move `Lidward.app` to the Applications folder. Elsewhere it can't update or remove itself.
2. Open it. It isn't notarized by Apple, so macOS blocks it the first time: choose **Done**, then **Open Anyway** in **System Settings › Privacy & Security**. macOS asks once more: choose **Open Anyway** again and enter your password. If macOS says the app is damaged, don't open it and read [Apple's advice](https://support.apple.com/102445).

   <img src="docs/images/open-en.jpg" width="100%" alt="macOS says that Lidward was not opened. Choose Done, then Open Anyway in Privacy & Security">
3. Click the small MacBook in the menu bar, choose **Install** and enter an administrator password once.

Lidward looks for a new version here once a day and shows **Update available** in the panel. It can also install updates by itself, or not check at all. Only releases signed with the key built into the app are installed, and your settings stay. If the service changed too, **Update** in the panel asks for the password again.

GitHub builds every release after 0.18.0 a second time, and publishes it only if both builds are the same. To check your ZIP, run `gh attestation verify Lidward-macOS-arm64.zip -R jukqaz/lidward`.

## Turn it on

Click the small MacBook and turn on the switch, or pick a time. Until then Lidward does nothing.

- **30m, 1h, 2h, 5h or No Limit** turns it on right away, on battery too. The switch uses the same time from then on.
- **If Plugged In** turns it on whenever you connect power, and off 20 seconds after you unplug. You can choose 0 seconds to 10 minutes. While power is connected, the switch follows it too.

What you switch yourself comes first: a time you chose goes on when you unplug, and turned off while plugged in, it stays off until you connect power again.

The MacBook in the menu bar has open eyes while Lidward is on and closed eyes when it is off. It shows a plug while it depends on power, two bars during a pause, and “!” when something needs a look. If the menu bar has no room for it, open Lidward again to see the panel.

**While closed, the Mac is not locked:** an external display or a remote session still shows your desktop.

## When it pauses

- **Battery:** below 20% while draining. You can choose 10 to 50%.
- **Heat:** with the lid closed, a battery temperature of 50°C or more, or macOS heat level 3 of 4, for a minute. You can choose 40 to 55°C. On battery the Mac may be in a bag, so it pauses 5°C and one level sooner.
- **Time:** 4 hours on battery with the lid closed, with an external display too. You can choose 1 to 12 hours, or no limit.

Your choice stays, and Lidward resumes when the cause is gone. The battery and heat limits can't be turned off.

A closed Mac also stays awake without Lidward when it is on power with an external display. If you chose **No Limit**, turn it off before the Mac goes in a bag.

## Settings

The gear at the top right of the panel opens them.

<img src="docs/images/settings-en.jpg" width="100%" alt="The Keep Awake and Auto Pause tabs of the settings">

| Tab | What you can choose |
|---|---|
| General | Updates, open at login, the time left in the menu bar, sounds, and notifications: when it pauses, before the time is up, and at a battery temperature with the lid closed. |
| Keep Awake | **Turn on while plugged in**, and what happens after unplugging, when the time is up (turn off the screen, or sleep), when the lid closes (stay awake, lock on opening, or sleep), if Wi-Fi drops while closed (turn it off and on), and without input (dim or turn off the screen). |
| Auto Pause | The limits above, next to the values now. |
| Status | Other apps that keep the Mac awake, the last 7 days, and recent activity, which you can export. |

**Lock on opening** needs macOS to require the password **immediately**. The settings tell you if it doesn't.

**Quit Lidward** in General asks what to do if something is on. **Turn Off and Quit** also stops the service, which starts again without a password when you open the app or use `lidward set`. With **Quit and Keep On** your Mac stays awake as you chose, but screen brightness, sounds, notifications, Wi-Fi and what follows a time need the app.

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

`lidward logs` shows what the service and the app did. The logs stay on this Mac unless you agree to send them.

**Settings › Status › Export** saves the last 7 days as one file, with the times macOS really slept and woke. It has the Mac's model and macOS version, and where Lidward crashed if it did, but no names of users, networks or other apps.

## What is sent

**Crash reports** go to the developer the next time Lidward runs: the version of Lidward and macOS, the cause and the place in the code. They have no name, number or path that would tell whose Mac it was.

**The log** is sent only if you turn on **Settings › Status › Send the log to the developer**, which first shows you exactly what would go. Once a day it sends what Lidward did, its settings, battery, heat and errors, with a random number made for this. Names of users, networks and other apps, file paths and email addresses are left out. Turning it off deletes what was sent.

Your IP address isn't stored. Everything is deleted after a year at the latest. An app you build yourself sends nothing.

## If the service is switched off

Switching `lidward` off under **Background App Activity** in System Settings › General › Login Items also turns off Keep Awake. Press **System Settings** in the panel and switch both `lidward` items on: it goes on as you chose.

## Uninstall

Open the lid, quit the app and move it to the Trash. If it was in an Applications folder, the service restores the sleep setting and removes itself 10 minutes later. To remove it at once, or if the app was elsewhere or `lidward` is switched off in System Settings, run `sudo lidward uninstall`. Logs stay in `/var/log/lidward` and `~/Library/Logs/Lidward`.

## Contributing

Issues and pull requests are welcome in English or Korean. [Build and test](CONTRIBUTING.md) · [Design](docs/DESIGN.md) · [Report a security problem](SECURITY.md)

[MIT](LICENSE)
