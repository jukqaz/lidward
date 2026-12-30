# Field tests

If a remote connection is your only way back, don't test unplugging, sleep, Wi-Fi drops or killing the service. The user decides when the connection may be cut. At the Mac, use a ventilated desk and save your work first. Leave the lock and FileVault settings as they are, and restore the brightness and the choices after each test.

## Evidence

Use the Mac as usual, then run the [report](../scripts/logreport.py). It checks whether every request had its result, and gives each number below OK, PROBLEM with the times, or NOT SEEN, which means it didn't happen in that period. It judges logs from 0.10.0 on. `--since` only narrows the period: earlier choices and states are still read. For another Mac, add the path of the file exported in Settings › Status.

```sh
python3 scripts/logreport.py --since 7d
```

Look yourself at what no log can tell, such as the remote picture or the password prompt. For a problem, compare the [status and the log](../README.md#command-line) of that time with macOS:

```sh
lidward --version
lidward status --json
pmset -g assertions
pmset -g log | grep -E ' (Sleep|Wake|DarkWake) ' | tail -30
```

`sleep_disabled=false` only allows sleep and a `sleep` event only asks for it. **Real sleep is what macOS logs as Sleep.** Compare `display_requested` and `display_held` with the display request of the service's PID. Write down the version, time, conditions, what you saw, what you restored, and passed, failed or unconfirmed.

## Daily use

Start without an external display. A3 to A5, A17 and A18 only at the Mac.

| ID | Test |
|---|---|
| A1 | On power, close the lid. The remote picture keeps updating through 1 minute of typing and moving the pointer, and 1 minute without. |
| A2 | The request for 0% follows the first report of the closed lid, and `trace` shows the real brightness. Opening brings back the level from before. External displays keep theirs. |
| A3 | With "Turn on while plugged in", unplug while closed. Keep Awake ends after 20 seconds and the Mac really sleeps. Plugged in again within 10 seconds, the remote connection stays. |
| A4 | Plug in again. Tell apart Wake and DarkWake, the first remote picture and the first input. If you opened the lid, note it as recovered by hand. |
| A5 | Unplug while open: only Keep Awake ends, after 20 seconds. Then close the lid: it sleeps. |
| A6 | "Without input": dim after 1 minute, and wait with the lid open. It stops at the minimum, input brings the level back, and so does closing and opening it while dimmed. With the screen left to macOS, it turns off without sleep, and closing asks for 0%. |
| A7 | Try the switch, all six times and the four tabs. Texts are readable on light and dark wallpapers. The time left in the menu bar counts every second like the panel. The icon has open eyes, a plug while it depends on power, and closed eyes when off. |
| A8 | On by power, choose 30 minutes and unplug. It stays on until then and ends. What follows (screen off, sleep) needs over 1 minute without input. No Limit survives unplugging. Turned off while plugged in, it stays off until power is connected again. |
| A9 | Repeat A8 with the lid closed: the Mac really sleeps at the end. |
| A10 | Set the battery limit above the current level. It pauses with one notification. Set back, it goes on and the choices are the same. |
| A11 | Close for 10 seconds and open. The screen is off, a key asks for the password, and the brightness is back after unlocking. Note how long the desktop was visible. With the option off it isn't locked. |
| A12 | Use the closed Mac with an external display, then open it. It locks if Keep Awake was on, and doesn't if it was off. `lidward logs` shows no failed lock. |
| A13 | "If Wi-Fi drops while closed": 1 minute. Close the lid and switch the router off. Wi-Fi goes off and on after 1 minute, and joins once the router is back. Wi-Fi you turned off yourself stays off. |
| A14 | "When the lid closes": sleep. Close it while on. It really sleeps, and is on again when opened. |
| A15 | Under load with the lid closed and the battery above 40 °C, set the limit to 40 °C. It pauses after 1 minute and sleeps, and is on again when opened. Don't heat it on purpose. |
| A16 | Repeat A1, A3, A4 and A17 with an external display. Compare `displays`, `clamshell_sleeps`, `watts` and real sleep in the exported log. |
| A17 | Closed, unplug, plug in within 20 seconds, and open within 1 second. The brightness is the one from before closing, not the 6% macOS sets. Try opening after 5 seconds too. |
| A18 | At the Mac, lid open and on, switch every `lidward` off in System Settings › General › Login Items. `SleepDisabled` in `pmset -g` becomes 0 and the panel shows Service Off. Switched on again, it goes on as chosen. |
| A19 | Quit with **Turn Off and Quit**, unplug and plug in. It stays off, and `lidward status` says that the service stopped with the app. Open the app: it is on again within a few seconds, without a password. With the lid closed, Return keeps it on. |

## On a separate Mac

Run the [simulations](../scripts/field-sim.py) first. Never provoke heat or test inside a bag.

| ID | Test |
|---|---|
| B1 | Open at login on and off. After logging in again only one copy runs. |
| B6 | [Files and service recover](../CONTRIBUTING.md#when-something-goes-wrong) after a failed first installation, a normal replacement and a new service that doesn't start. |
| B10 | With automatic updates off, check by hand and break the download. Only a new app that didn't start and was rolled back may be installed again by hand. |
| B11 | On power and with its own hold confirmed, the app and the service can be replaced with the lid closed. Battery, draining, conflicting reports or an unconfirmed brightness postpone it. Unplugging during approval keeps the old service. |
| B12 | Compare brightness, login item and remote input before and after an update. One app and one service run, with the new version, sleep and display held, and the same settings. `/Library/Application Support/lidward` holds only `conditions.json`, `app`, `owner.json` and `runstate.json`. |
| B14 | Compare a brightness set remotely with the one measured after opening the lid. |
