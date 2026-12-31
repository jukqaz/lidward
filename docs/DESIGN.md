# Design

What the code can't tell you: the behaviour that has to stay, and the reasons behind it.

## Parts

- The [app](../app/Lidward/Stores/AppModel.swift) shows the state and handles the brightness of the built-in screen, notifications, sounds and Wi-Fi. Without it the service still does what was chosen.
- The [service](../src/daemon.rs) `io.github.jukqaz.lidward` runs as root from before login, unless the app was quit with "Turn Off". About once a second it reads power, lid and battery, [filters out flicker](../src/sense.rs) and applies the [power policy](../src/state.rs) through [macOS](../src/macos.rs). It never touches the network or the power mode.
- The [guard](../src/guard.rs) `io.github.jukqaz.lidward.guard` checks every minute that the service answers, and restarts it. If the service is gone on battery, or left a release half done, the guard releases instead. Both use one lock that only root can open, so no other account can take it first. If the guard can't save the time of a restart, it doesn't restart: on a full disk even a healthy service can't report, and a restart every minute would count heat and time from zero. A stuck service ends itself after 30 seconds.
- The [CLI](../src/cli.rs) `/usr/local/bin/lidward` points to `/usr/local/libexec/lidward`. Only `install` and `uninstall` need an administrator's password.

The [choices](../src/conditions.rs) are in `/Library/Application Support/lidward/control/conditions.json`. Only the admin group can write there, so the app and `lidward set` need no password. The service only reads the file, and refuses links and anything over 4 KiB. Without the file nothing turns on. After a failed read the last choices count for up to 3 seconds. A broken file means: on while plugged in, lock on opening. No file can turn off the heat stop, or lower the battery limit below 10%.

The app writes its path and file number to `control/app`. The number survives a move or a new name on the same volume, so the service can find the app again. If an app that was in an Applications folder has been in the Trash or nowhere for 10 minutes, none is running, and the lid has been open for over a minute, the [service](../src/sense.rs) looks once more, turns off and removes itself: without the app nothing would turn it off or dim the closed screen. A closed Mac may be in remote use, so it waits. It looks from another thread, because a network volume that doesn't answer must not hold up the protections. An administrator could use this file to remove the service, but gains nothing: they can turn it off without a password anyway.

## On and off

The user's choice always comes first. Protections pause it and never change it. They are reported whatever was chosen, so the app shows a pause only when one really stops what was chosen.

| Case | Behaviour |
|---|---|
| Turned on | Stays on until the chosen time, or until turned off, on any power. If the time ends on external power and "turn on while plugged in" is chosen, it goes on. A clock set back can't make it longer than 24 hours. |
| Turned off | Ends what was turned on. "Turn on while plugged in" doesn't count until power is connected anew. The service remembers this as `power_muted`, also after a restart of the Mac. Turning on, or choosing the option again, makes it count at once. |
| Display | Also kept on, unless left to macOS. |
| External power | The source is read at most every 30 seconds, but at once when the charger value changes, and again in the next round when the two disagree. A UPS counts as external power. |
| On battery | Stays on if turned on by hand. Otherwise it lets go, and with the lid closed it checks power, the lid, its choice and that sleep is allowed again, then asks for sleep: up to 3 times, a minute apart, whatever the recent input. Never again after a real sleep, and never if it wasn't on before. |
| Unplugged | Stays on for the chosen wait (20 seconds, 0 to 10 minutes). Power back within it changes nothing. Cuts add up until power has stayed for a minute, and the time until the return is confirmed counts too, so a loose plug can't keep the Mac on forever. Turning off and protections don't wait. |
| Time is up | The app turns off the screen or sleeps, once, and only after a minute without input and if nothing else keeps the Mac on. Not if the user turned it off just before the end, or another app blocks sleep. With the lid closed the service puts the Mac to sleep, except on external power with an external display, where macOS keeps it on too. |
| Lid closes | Stays on, or pauses while closed so that the Mac sleeps, and goes on when it opens. |
| Lid opens | If locking is chosen, the screen of a Mac that stayed awake while closed is turned off to lock it, also when the service restarted meanwhile. The closed lid is checked every 0.2 seconds. If it isn't locked within 2 seconds, it tries once more and logs the failure. macOS locks a Mac that really slept, and one that only an external display kept on. |
| Unreadable | No new hold or sleep. A release that has begun and the heat protection go on. What others hold is left alone. |
| Low battery | Lets go when the level drops below the limit (20%, 10 to 50%) or can't be read while draining. On external power it has to drain for 30 seconds: normally −150 mA or less and not charging. Below the limit any negative current counts, and without a current or a charging flag a falling level does. macOS reports external power even when it can't read the source, so no charger, no charging and a negative current mean battery. |
| Battery is back | At least 5 points above the limit, or 5 seconds of charging or 0 mA and more on external power. A negative current outweighs the charging flag. |
| Heat | With the lid closed, pauses after 60 seconds at the chosen battery temperature (50 °C, 40 to 55 °C) or at macOS heat level 3. On battery the Mac may be in a bag, so 5 °C and one level sooner. Ends after 5 seconds with the lid open, or more than 3 °C below and under the level. A temperature that can't be read stays valid for 5 minutes, then only the level counts. |
| Closed on battery | Lets go after 4 hours in all (1 to 12, or no limit), with an external display too. Sleep doesn't count. 5 seconds with the lid open or on external power start it from zero. A restart doesn't. |

While a protection is being confirmed, a missing reading (up to 5 seconds) or an opposite one (up to 2 seconds) only halts the count. A longer gap or a real sleep clears it. A protection in force outlasts a restart of the service, but not of the Mac. The last temperature isn't saved, so until the next reading only the heat level counts. The count is saved every 5 seconds, and a restarted service takes over only one that is at most 10 seconds old, without the gap.

## Records

- In `/var/run/lidward/status.json`, `owned` is what Lidward is responsible for, `pending_sleep_disabled` is asked for but not confirmed, and `sleep_disabled` is what the kernel says. An unfinished release is tried again after a restart.
- `display_requested` is compared with `display_held` on waking and every 10 seconds. A lost request is made again. If it can't be read, the old ID is kept.
- `readings` are for display only, except the battery temperature. The app decides on its own when to warn about it.
- The service logs to `/var/log/lidward/lidward.jsonl` ([up to 40 compressed files, 16 MiB, 180 days](../src/logging.rs)), the [app](../app/Lidward/Support/AppLog.swift) to `~/Library/Logs/Lidward/app.jsonl` (two files of 1 MiB). `lidward logs` merges them. Passwords, network names and user folders are never logged.
- The [app](../app/Lidward/Stores/LogSharer.swift), never the service, sends what the user agreed to, once a day from those same files, so nothing waits for the network. [Report](../app/Lidward/Models/Report.swift) copies only known events and fields into a new line, and the server does the same again with its own list: a new field has to be added to both. Crashes go without a number, as they need no agreement. A line's mark is a hash of what is sent, so a line sent twice counts once. The address comes from `LogURL` beside the update key at build time. Without it nothing is sent and the switch isn't shown.
- Requests (`holding`, `sleep`, `lid_opened`, `choice`) and results (`changed`, `system_sleep`, `locked`, `mac`, `displays`, `network`) are logged apart, so that they can be compared. After a change of lid, power, displays or a wake, the app logs what it really sees [ten times in 2 minutes](../app/Lidward/Models/Trace.swift) as `trace`. A new behaviour needs a result that the [report script](../scripts/logreport.py) can check.
- The [exported file](../app/Lidward/Services/LogExport.swift) adds only the Sleep, Wake and DarkWake lines of `pmset -g log`: other lines name apps, and charger details have serial numbers. If a part can't be read, the app says so, and so does the file.
- The [last 7 days](../app/Lidward/Models/LogEvent.swift) are added up from the service's log, without sleep and without gaps over 20 minutes. "Turned on" is when macOS confirmed it, not when it was asked for.

## What macOS does

- A request against idle sleep doesn't stop the sleep of a closing lid, so Lidward uses `pmset -a disablesleep 1`. All apps share this value and nobody can tell who set it, so Lidward clears only what it set.
- Turning the screen off while closed can lock the Mac and cut remote access, so the brightness goes to 0% instead. The Mac isn't locked then: an external display connected later shows the desktop.
- There is no public call to lock the screen. Instead of the private `SACLockScreenImmediate` or key strokes, `pmset displaysleepnow` turns the screen off. That locks only if macOS requires the password immediately: the app checks this with `sysadminctl -screenLock status`, and the service checks the lock itself with `IOConsoleLocked` from `ioreg`.
- [Wi-Fi](../app/Lidward/Services/WiFi.swift) uses the public CoreWLAN and Network frameworks, sends no probes, reads no name, password or location, and leaves joining to macOS. It acts only when macOS is sure there is no connection. The time is saved before Wi-Fi goes off and cleared once it is on again, so an app that quits in between turns it on at the next start. After an hour the user may have turned it off, so it is left alone. Drops are logged even with the option off, to tell when the Mac could be reached.
- Brightness needs the private `DisplayServices`: the public call doesn't find the screen of a closed Apple Silicon Mac. Where it is missing, everything else works. A screen at 2% or less from the start is left alone.
- macOS gives heat as a level from 0 to 4, not as a temperature, and the chip's temperature is private. So the limit is the battery's temperature, in 0.01 °C. From macOS 27 it is in `BatteryData` of `AppleSmartBatteryPack`, no longer in `AppleSmartBattery`, with the highest ever in `LifetimeData`, in 1 °C.
- A closed Mac can stay awake after unplugging, hence `pmset sleepnow`. When power returns, or a hold starts again after sleep, `caffeinate -u -t 30` reports user activity: a Mac that woke only partly doesn't reconnect to the network.
- From macOS 26, a window sized by its content doesn't shrink, or crashes the app. The [panel](../app/Lidward/Views/PanelWindow.swift) sets its own size. A click on the menu bar icon also arrives as a click outside, and is ignored there, or the icon would open the panel again at once.
- The built-in screen can leave the list of displays when the lid closes. Its last ID is kept, and used only while CoreGraphics still calls it built-in.
- With an external display, macOS switches the built-in screen off when the lid closes, so its brightness can't be read. That is no failure: nothing is retried or reported until the screen is back.
- The CLI in the app is called `lidward-cli`, because `lidward` equals `Lidward` on most volumes.
- The service replaces the status file, so the app watches the folder. Log times are read with `Date.ISO8601FormatStyle`, as `ISO8601DateFormatter` is 50 times slower.

## Brightness

[BrightnessSession](../app/Lidward/Services/BrightnessSession.swift) checks every second and on every change.

- Without input it dims to the chosen minimum, and leaves a darker screen alone. Input, or closing and opening the lid, brings back the level from before.
- While closed it is always 0%, and changes meanwhile are not remembered: macOS raises it to 6% when a charger is connected, which can't be told from a remote user's choice. Opening brings back the level from before closing, even if macOS lit the screen first or restored the dimmed level.
- A level changed while the app wasn't running is the user's.
- If the value is missing right after a write, it is read once more. If that fails too, the level and time from before the write are kept, and a value found halfway without any input is written again, not taken for a choice.
- If the service can't read the lid, the last state counts. If its reports stop on a dark screen while it is being replaced, the app waits up to 10 seconds, otherwise 1.

## Inside the service

- macOS applies `SleepDisabled` a moment after it is written, so success of the command proves nothing: the kernel value is read back, and until then no other app is blamed. A command that timed out may still take effect. Only one that never started, or was refused and left the value as it was, counts as not done. The number of writes is limited, so two apps can't take turns forever.
- `owner.json` is written before the value, so that the next service or the guard can release it after a crash. If that fails, nothing new is turned on, but a release goes ahead. The status file only ever proves that Lidward is *not* responsible.
- Switching the service off in System Settings only ends it, and `SleepDisabled` would stay at 1 even after a restart of the Mac. So the service releases what it set when it ends, unless it is about to start again: a closed Mac that slept in between would lose its remote connection. Install, uninstall and the guard hold `restart.lock` meanwhile, a lock and not a file, so that a crash leaves no trace. `kern.willshutdown` tells a shutdown. The app sees the switch with `SMAppService.statusForLegacyPlist` and opens that page. Installing again wouldn't help, as it would be off after the next restart.
- "Turn Off and Quit" writes `control/quit`. The service lets go and ends, with the lid closed only after the Mac slept or was asked three times, and launchd (`KeepAlive` › `PathState`) starts it once the file is gone. The app removes it when it opens, `lidward set` with any choice. So stopping and starting need no password, and a crash still restarts the service. launchd may miss a change to a file, so the guard starts a service that should run, and the app waits 70 seconds before it offers to reinstall. `RunAtLoad` stays, as launchd looks at the file late after a restart of the Mac, 17 seconds in a virtual one. A stopped service then starts once and ends at once. While the file is there, the guard only looks for the app. Once it has been gone for 10 minutes since quitting, the guard removes the service, whatever the lid, as nothing is held. `power_muted` ends with the service, so with "turn on while plugged in" opening the app turns it on.
- That release is tried twice at most, since launchd kills after 20 seconds. The time of the end is saved: a service that starts over 60 seconds later doesn't take over the closed lid or the wait after unplugging, or it would lock the Mac for no reason. No time means a crash, and it takes over.
- Right after unplugging, macOS may still report external power. `install` and `status --json` check the charging state too, like the service.
- macOS refuses `pmset sleepnow` while `SleepDisabled` is 1, so sleep is asked for only after reading 0. Unreadable isn't 0.
- A display request keeps its ID even after powerd has lost it. It is made again only if this process's list doesn't have it, and an ID that couldn't be released isn't forgotten.
- Deadlines and ages are measured with a clock that runs during sleep, counts with one that doesn't. The wall clock is only for the time the user chose. The guard doesn't trust records from the future.
- After a wake launchd may run the guard before the service's first round, so the guard waits two rounds. A stuck service keeps its lock and has to be restarted: every 5 minutes at most on external power, at once on battery.
- Small files are written aside and renamed, so nobody reads half of one. Only regular files are opened: a pipe would block, and a link leads elsewhere. Recording a release needs no new space, so it works on a full disk.
- Every external command has a time limit, for its output too, as a child process can keep that open.
- Old logs are named `lidward-<UTC time>-<number>.jsonl.zst`, so they sort by time. They are compressed in another thread. If the Mac stops before the original is deleted, only the compressed one is read. The guard appends a line in one write, so it can't mix with the service's.
- The service and the guard use `complain!`, as `eprintln!` ends the process when the disk is full.
- The lints in `Cargo.toml` also refuse conversions that silently cut a number or change its sign, `unsafe` without a reason, and leftover debug code.

## Interface

Everything read ends up in [AppModel](../app/Lidward/Stores/AppModel.swift), which gives the views one [MenuSnapshot](../app/Lidward/Models/Snapshot.swift). They send back only a `MenuCommand`. `Models` holds the rules and texts and touches neither files nor screens, so it is tested as it is. Only settings that were changed are saved, so the others follow the defaults of a new version. A choice shows at once, and goes back if the service doesn't confirm it within 5 seconds.

**Panel**

- Nothing turns on by itself at first. The panel has what is used every day: the switch, the times and the gear at the top right. Everything else is in the settings.
- The switch shows what the user wants, the text and the MacBook what the Mac does. During a pause the switch stays on. The MacBook is awake too when another app or an external display keeps the Mac on.
- The title says what is true now, the line below when it changes. Neither repeats what the chosen time already says. The battery appears only when the Mac runs on it.
- The switch uses the last time chosen, or "If Plugged In" if that option is on and power is connected. "If Plugged In" also turns the option on, and can't be newly chosen on battery. A time chosen in an older version keeps its place until another is chosen.
- An older service that is on or paused can be turned off before it is updated.
- It stays open under the password window, and always looks active, because the focus doesn't come back from there. macOS greys its own switch all the same, so the panel draws one itself.
- It keeps one height, so the times don't move under the pointer. A closed MacBook moves up to the middle of its space. Titles and notes fit on one line in both languages.
- Opening the app again shows the panel, in case the menu bar has no room for the icon.

**Settings**

- Changes apply at once. One item is one menu, and its details appear below only when it is on. What the lid does is chosen from three pictures.
- A limit sits on a scale next to the value now, and is sent when the drag ends.
- A dialog appears only for a choice that puts a closed Mac to sleep at once, and for quitting while something is on, paused or waits for power. Turning off is the default, but not with the lid closed, where it would end a remote session.

**Look**

- Always dark. Amber is for on and the next step, red for what needs a look. The rest is white in several strengths, and system colours in the settings. The accent colour is a light grey, so that amber keeps its meaning.
- Liquid Glass is only the background of the panel, darkened so that text keeps 4.5:1 on any wallpaper. With Reduce Transparency it is solid. With Increase Contrast the quiet texts become white and the controls get an outline.
- The [menu bar](../app/Lidward/Support/MenuBarIcon.swift) has one icon of one size: open eyes for on, closed for off, a plug while it depends on power, two bars for a pause, "!" for what needs a look. The time left beside it is optional, and isn't drawn while all screens are off.
- The [MacBook](../app/Lidward/Views/MacView.swift) moves by short HEIC clips in `Resources/Mac`, and stands still with Reduce Motion. It repeats only in the open panel before the installation.
- [Sounds](../app/Lidward/Models/Cue.swift) for on, off, paused and closing the lid while on are off by default. Off and paused play as soon as the service decides, because a closed Mac sleeps right after macOS lets go.
- Whatever a picture or a colour says is also there as text for VoiceOver.
- While waiting, the button gives way to progress and the text says what is going on. Only a download has a percentage. A log being read shows blank rows of the same size, an empty one says when it fills, and an unreadable one when it is read again.

**Words**

- The feature is Keep Awake (절전 방지). It is on, off or paused (켜짐, 꺼짐, 중지됨). The lid opens and closes (열다, 닫다). Power is plugged in or unplugged (연결, 끊김).
- Limits are numbers with units, not words like "hot". "Overheating" (과열) is only for macOS's own warning.
- A pause has the same name in notifications, the log and VoiceOver, and the same cause everywhere.

## Updates and recovery

The [app](../app/Lidward/Stores/UpdateController.swift) downloads public releases over HTTPS, without an account or a token, and installs a ZIP only if its signature matches the key built in.

- Before and after the download it compares the service's report with the real power, lid and sleep state. A closed Mac needs its own hold on sleep and display. It waits while a choice is being saved.
- Only one app runs. A new one quits if another has finished launching or was launched earlier. If each quit on merely seeing another, several opened at once would all quit. Only the new app of an update skips this, and it waits for the old one to quit.
- The old app leaves the confirmed brightness to the new one and is deleted, not put in the Trash. Quitting normally restores the brightness.
- If the installed app fails the check (a custom icon, a colour tag, moved while running, replaced meanwhile), the version isn't blocked and is tried again in an hour.
- If the new app doesn't start, the old one comes back, and only then may the same version be installed again by hand, from a new download. If that fails too, the temporary folder is kept, and updates and administrator tasks stop. See [recovery](../CONTRIBUTING.md#when-something-goes-wrong).

The [installer](../src/install.rs) checks everything again after the password.

- The service runs as root. If its file, `/usr/local` or `/usr/local/libexec` isn't owned by root, or others can write to it, the installer writes nothing and shows the command that repairs it. With System Integrity Protection on, even root can't change `/usr/local` itself: turn it off in Recovery, repair, and turn it on again.
- With the lid closed it needs a heat level below 3 and 20% battery. With the lid open on external power, a service that can't read its settings can be replaced too.
- The display request is taken over until the new service runs or the old one is back.
- An update leaves only the settings (`conditions.json`), the app's place (`app`), what is needed to go on (`owner.json`, `runstate.json`) and the logs. It swaps the files first and cleans up after, because the app would light the closed screen if the service's file were missing for a moment. Administrators can write to this folder, so links and subfolders aren't followed.
