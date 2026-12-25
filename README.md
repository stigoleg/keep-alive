# keepalive

[![GitHub release (latest by date)](https://img.shields.io/github/v/release/stigoleg/keep-alive)](https://github.com/stigoleg/keep-alive/releases/latest)
[![Go Report Card](https://goreportcard.com/badge/github.com/stigoleg/keep-alive)](https://goreportcard.com/report/github.com/stigoleg/keep-alive)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

![keepalive keeping the computer awake for two hours and simulating activity](docs/demo.gif)

keepalive keeps your computer awake for a while, until a time, during work
hours, while an app or a command runs, or until the battery runs low. It
holds the operating system's own sleep inhibitors, so nothing changes in
your power settings and the hold ends when keepalive does, even if it
crashes. With `-a` it also simulates activity, so Microsoft Teams and Slack
keep showing you as Active. It runs on macOS, Windows and Linux, as an
interactive terminal UI, a headless command or a login service, and on macOS
also as a [menu bar app](#menu-bar-app-macos).

## Contents

- [Install](#install)
- [Quick start](#quick-start)
- [Menu bar app (macOS)](#menu-bar-app-macos)
- [Activity simulation](#activity-simulation)
- [Platform setup](#platform-setup)
- [Work hours](#work-hours)
- [Keep awake while a process runs](#keep-awake-while-a-process-runs)
- [Background service](#background-service)
- [Controlling a running keepalive](#controlling-a-running-keepalive)
- [Configuration](#configuration)
- [Output and scripting](#output-and-scripting)
- [Troubleshooting](#troubleshooting)
- [Logs](#logs)
- [Migrating from 1.x](#migrating-from-1x)
- [Building from source](#building-from-source)

## Install

### Homebrew (macOS)

```sh
brew install --cask stigoleg/tap/keepalive
```

Upgrading from 1.x, which was a formula: run `brew uninstall keepalive`
first.

The [menu bar app](#menu-bar-app-macos) is a separate download, with or
without the command line tool (macOS 14 or later):

```sh
brew install --cask stigoleg/tap/keepalive-app
```

### Install script (Linux)

```sh
curl -fsSL https://raw.githubusercontent.com/stigoleg/keep-alive/main/install.sh | sh
```

[The script](install.sh) finds the latest release, downloads the `.deb`,
`.rpm` or `.apk` for your distribution and processor, checks it against the
release's checksums and installs it with `sudo`. Run it again to update.
Without one of those package managers, and on a Mac without Homebrew, it puts
the program in `/usr/local/bin`. To put it in a folder of your own, without
`sudo`, end the line with `| KEEPALIVE_BIN_DIR=~/.local/bin sh`.

The packages install a udev rule (`/usr/lib/udev/rules.d/60-keepalive-uinput.rules`)
that gives the user at the seat access to `/dev/uinput` and load the
`uinput` module at boot, making input injection available on Wayland.
Activity also requires complete user-input monitoring, described below
(see [Linux](#linux) for what that rule allows). They also install man
pages and bash, zsh and fish completions.

### Scoop (Windows)

```powershell
scoop bucket add stigoleg https://github.com/stigoleg/scoop-bucket
scoop install keepalive
```

### Direct download

Every release has these files on the
[releases page](https://github.com/stigoleg/keep-alive/releases/latest), plus
`checksums.txt`:

| Platform | File |
|---|---|
| macOS 13+ (Intel and Apple silicon) | `keepalive_<version>_darwin_universal.tar.gz` |
| macOS 14+, the menu bar app | `KeepAlive_<version>_darwin_universal.zip` |
| Linux | `keepalive_<version>_linux_<arch>` as `.deb`, `.rpm`, `.apk` and `.tar.gz` |
| Windows | `keepalive_<version>_windows_<arch>.zip` (`amd64`, `arm64`) |

`<arch>` is your processor. Most PCs need `amd64`, the 64-bit Intel and AMD
processors. `arm64` and `armv7` are for ARM, such as a Raspberry Pi. `386` is
only for a 32-bit system; a 64-bit one refuses that package.

These commands download the latest version, here for Debian and Ubuntu:

```sh
VERSION=$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/stigoleg/keep-alive/releases/latest | sed 's|.*/v||')
curl -fLO "https://github.com/stigoleg/keep-alive/releases/download/v$VERSION/keepalive_${VERSION}_linux_amd64.deb"
sudo apt install "./keepalive_${VERSION}_linux_amd64.deb"
```

For the other packages, use `sudo dnf install ./<file>.rpm` or
`sudo apk add --allow-untrusted <file>.apk`.

Each archive also holds the man pages and shell completions. The macOS
binary is signed with a Developer ID and notarized. The Windows zip has
`keepalive.exe` and `keepalivew.exe`; keep them in the same folder (the
login service uses `keepalivew.exe` so no console window opens at logon).

### Go

```sh
go install github.com/stigoleg/keep-alive/v2/cmd/keepalive@latest
```

Needs Go 1.25 or later. On macOS, build with cgo (the default when the Xcode
command-line tools are installed): without it, `-a` is unavailable and sleep
prevention falls back to `caffeinate`.

## Quick start

```sh
keepalive                                       # open the interactive UI
keepalive -d 2h                                 # keep awake for 2 hours
keepalive -c 17:00 -a                           # until 17:00, and simulate activity
keepalive --schedule "Mon-Fri 08:00-16:00" -a   # during work hours
keepalive run -- make release                   # while a command runs
```

On a terminal keepalive opens the interactive UI: `-d`, `-c` and `-b` start
right away, anything else waits for Enter. With `--plain` (or without a
terminal) it runs headless and prints one line per event. Ctrl+C stops it.

| Flag | Meaning |
|---|---|
| `-d, --duration` | for this long: minutes (`150`) or a duration (`2h30m`); at least 1m |
| `-c, --clock`, `--until` | until a time of day (`17:00`, `5:00PM`); a time already past today means tomorrow |
| `-b, --battery` | stop when the battery is at or below this percentage |
| `--keep-display=false` | keep only the system awake; the display may sleep |
| `-a, --active` | simulate activity (see below) |
| `--replace` | stop a keepalive that is already running and take over |

`-d` or `-c` can be combined with `-b`; keepalive stops at whichever comes
first. `keepalive --help` lists everything, and every command has `--help`
and a man page.

### The interactive UI

Run `keepalive` on a terminal to pick how long to stay awake and which
options to use, then follow a dashboard with the time left, the activity
state, the work hours, the battery and the power hold. Opened while another
keepalive runs, it attaches to that one; quitting then leaves it running.

It follows the width of the terminal, with two columns from 88 columns. `p`
pauses and resumes, `+` and `-` move the end by 15 minutes, `?` lists every
key. The terminal's title shows the time left, so you can see it from another
tab.

## Menu bar app (macOS)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-idle-dark.webp">
    <img src="docs/images/panel-idle-light.webp" width="300" alt="The panel while the Mac may sleep, with quick durations, profiles and switches">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-running-dark.webp">
    <img src="docs/images/panel-running-light.webp" width="300" alt="The panel during a session, with the time left, pause, stop and the simulated activity">
  </picture>
</p>

KeepAlive.app puts keepalive in the menu bar. Click the cup to keep the Mac
awake until you stop it, for a while, until a time, during work hours, while
an app runs, or with a [profile](#profiles). While a session runs, the panel
shows the time left and the simulated activity, and has pause, ±15 minutes, a
new end time and stop. The app is orange while the Mac is kept awake and blue
while it may sleep.

The app carries its own keepalive and does everything through it, so both
behave the same and share the [config file](#configuration):

- It shows and controls a session from a terminal or the login service too.
  Only one session runs at a time; the app asks before it replaces another.
- A session that the app started ends when you quit the app, also if it
  crashes. For a session that goes on without the app, use the
  [login service](#background-service).
- The panel's switches start from the config file. Its duration and work
  hours are for a terminal and the login service: in the panel you choose
  them yourself, or start a profile that has them.
- **Settings** opens the app's window. It shows the running session at the
  top left, whoever started it. It edits the config file, with a page
  for the session defaults and one for each profile, and has the login
  service and a health check (`keepalive doctor`). There you can also open
  the app at login and choose what it starts.
- **Run Command** keeps the Mac awake until a command ends, like
  `keepalive run`.

To simulate activity, allow **KeepAlive** under System Settings → Privacy &
Security → Accessibility and Input Monitoring. This is separate from the
permission of your terminal. A login service that the app installs runs the
keepalive inside the app, so remove the service before you delete the app.

## Activity simulation

Teams and Slack mark you Away after a few minutes without input. With `-a`,
keepalive waits until you have been idle for 3 minutes (`--active-idle`),
then about every 30 seconds (`--active-interval`, ±35 %) moves the pointer
along a short, curved, human-like path and back to where it was. A burst
takes 1 to 2.5 seconds, stays within about 130 px and, when keepalive can
see the pointer position, keeps clear of screen edges and hot corners.
`--active-keys` also taps Shift with each burst.

- **It gets out of your way.** It pauses as soon as you use the mouse or
  keyboard, including in the middle of a burst, and while the screen is
  locked. Typing, clicking, scrolling, or dragging cancels movement without
  pulling the pointer back. It waits for a fresh full idle period before
  resuming. If complete input monitoring is unavailable, simulation pauses
  with an explanation; sleep prevention continues.
- **It checks its own work.** After every burst keepalive reads the system
  idle time that chat apps read (CombinedSessionState on macOS,
  `GetLastInputInfo` on Windows, Mutter, KDE or `xprintidle` on Linux). If
  two bursts in a row did not reset it, keepalive reports activity as not
  working, with the reason and a fix, and shows a desktop notification
  (see `--notify`).
- **It is tested against the real thing.** On macOS with Microsoft Teams and
  default settings, presence stayed Available through 25 minutes away from
  the computer.

`keepalive doctor` shows the input method, user-input monitor, and idle counters.
A working monitor is required even when the OS exposes an idle counter. Where
no verification counter exists, keepalive says that it cannot verify the input.
`keepalive doctor --probe` moves the pointer once and checks that the idle
time was reset.

## Platform setup

| | Sleep prevention | Activity input | Idle check |
|---|---|---|---|
| macOS | IOKit power assertions | CoreGraphics | CombinedSessionState |
| Windows | power requests | `SendInput` | `GetLastInputInfo` |
| Linux | logind inhibitor, plus GNOME/KDE/XFCE over D-Bus | `/dev/uinput`, `ydotool` 1.x or `xdotool` (X11) | Mutter (GNOME), `xprintidle` (X11), KDE (X11) |

### macOS

`-a` needs Accessibility to post input and Input Monitoring to detect real
keyboard and mouse activity (System Settings → Privacy & Security).
`keepalive doctor` checks monitoring without prompting. If it is unavailable,
activity stays paused and explains which permission is needed. Which app gets
the entry depends on how keepalive runs:

- **In a terminal:** the terminal app (Terminal, iTerm2, Ghostty, …).
- **As the login service:** `keepalive` itself.

`keepalive doctor` names the app. keepalive rechecks every 60 seconds, so
there is no need to restart it after granting. The grant is tied to the
release binary's signature and survives updates; a binary you build
yourself needs the grant again after every rebuild.

### Linux

Sleep prevention works out of the box on any desktop with systemd-logind.
Over SSH, logind may refuse the inhibitor (polkit); run keepalive in your
desktop session instead.

For `-a`, keepalive tries `/dev/uinput` first (works on Wayland and X11),
then `ydotool` 1.x (with `ydotoold` running), then `xdotool` (X11 only).
The Linux packages set up `/dev/uinput` for you. Otherwise, give your login
session access to it with the same udev rule (this is what `keepalive
doctor` suggests):

```sh
echo 'KERNEL=="uinput", SUBSYSTEM=="misc", TAG+="uaccess", OPTIONS+="static_node=uinput"' | sudo tee /etc/udev/rules.d/60-keepalive-uinput.rules
sudo udevadm control --reload && sudo udevadm trigger
sudo modprobe uinput
echo uinput | sudo tee /etc/modules-load.d/keepalive-uinput.conf   # load it at boot
```

Do not add yourself to the `input` group instead: that lets every program
you run read your keyboard.

The trade-off of the rule: every process of the user at the active seat can
write to `/dev/uinput`, so any of them could inject input into your
session. If you never use `-a`, remove the packaged rule
(`/usr/lib/udev/rules.d/60-keepalive-uinput.rules`), or mask it with an
empty file of the same name in `/etc/udev/rules.d/`.

| Session | User-input monitoring | Idle verification |
|---|---|---|
| GNOME on Wayland | evdev, only with existing access to every session input device | Mutter |
| KDE Plasma and other Wayland compositors | evdev, only with existing complete input-device access | Usually unavailable |
| X11 | `xinput` (install the `xinput` package) | Mutter, KDE, or `xprintidle` |

On Wayland, access to `/dev/uinput` only permits posting input; it does not
permit monitoring the physical keyboard and pointer. If any relevant device
cannot be monitored, activity stays paused. keepalive never changes input-device
permissions or falls back to movement while you work. Use an X11 session with
`xinput` if your Wayland session does not already grant complete access.

**XWayland.** On Wayland, apps that run under XWayland (some Slack and Teams
builds) only see input while the pointer is over one of their windows, so
they may still go Away. keepalive warns when it detects this. Start the app
with `--ozone-platform=wayland` to fix it.

### Windows

No setup is needed. Windows blocks simulated input to a window that runs as
administrator (User Interface Privilege Isolation): while such a window has
focus, keepalive reports activity as not working. Focus another window, or
run keepalive as administrator too.

## Work hours

`--schedule` keeps the machine awake only inside weekly windows, in local
time. Outside them keepalive releases the sleep hold and pauses activity
simulation, and picks both up again when the next window starts.

```sh
keepalive --schedule "Mon-Fri 08:00-16:00"
keepalive --schedule "weekdays 08:00-11:30,12:00-16:00; Sat 10:00-12:00" -a
keepalive --schedule "daily 22:00-06:00"
```

```
SPEC     = rule { ";" rule }
rule     = days windows
days     = item { "," item }      item = Day | Day-Day | daily | weekdays | weekends
Day      = Mon Tue Wed Thu Fri Sat Sun (or Monday … Sunday), any case
windows  = HH:MM-HH:MM { "," HH:MM-HH:MM }   24-hour; 24:00 allowed as an end
```

- Day ranges may wrap: `Fri-Mon` is Friday to Monday. `weekdays` is
  `Mon-Fri`, `weekends` is `Sat,Sun`.
- A window that ends before it starts runs past midnight and belongs to its
  start day: `Fri 22:00-02:00` is Friday 22:00 to Saturday 02:00.
- Equal start and end is an error; use `00:00-24:00` for a whole day.
- Overlapping or touching windows count as one.
- On macOS and Linux the hours follow the system's time zone when you travel,
  also while keepalive runs.
- `-d`, `-c` and `-b` still end the whole session (in the
  [login service](#background-service) `-b` pauses it instead).

## Keep awake while a process runs

```sh
keepalive --while zoom          # until no process named zoom is left
keepalive --pid 4242 --pid 4243 # until these processes have exited
keepalive run -- ./backup.sh    # run a command and keep awake until it exits
```

`--while` matches the process name without regard to case, with or without
its extension (`zoom` matches `zoom.us` and `Zoom.exe`). The process must be
running when keepalive starts.

`keepalive run` gives the command the terminal and always exits with the
command's exit code. If it cannot keep the machine awake, it prints a
warning and runs the command anyway. Session flags go before `--`
(`keepalive run -a -b 20 -- rsync -a ~/photos nas:/backup`). A duration, work
hours or a battery limit count only as flags; those in the config file are
ignored here. It also works
next to a keepalive that is already running, and sends no desktop
notification when the command ends. `keepalive stop` ends the keep-awake
part only; the command keeps running.

On a terminal, Ctrl+C and Ctrl+\ reach the command once, straight from
the terminal, and SIGTERM or SIGHUP sent to keepalive is passed on. Without
a controlling terminal (cron, CI, a service manager), the command runs in
its own process group and keepalive passes every signal it gets on to that
group, once. A SIGKILL to keepalive's process group, such as `timeout -k`
sends, then does not reach the command, which can outlive keepalive.

## Background service

```sh
keepalive service install --schedule "Mon-Fri 08:00-16:00" -a
keepalive service status
keepalive service restart     # apply config file changes now
keepalive service uninstall
```

`service install` starts keepalive now and at every login: a LaunchAgent on
macOS, a systemd user unit on Linux (an XDG autostart entry without
systemd), and a Task Scheduler task on Windows. It takes the session flags
except the limits that would end it for good (`-d`, `-c`/`--until`,
`--pid`, `--while`): those exit with status 2 and a hint to use
`--schedule`. Anything you do not pass is read from the config file each
time the service starts. A `duration` there (or in `KEEPALIVE_DURATION`)
does not apply to the service: it logs that and shows a warning, and
`service install` warns about it too. Installing again replaces the
service and its flags.

`service start` starts it again after `keepalive stop` without waiting for
the next login, and `service restart` applies config file changes or a new
version at once. Both keep the flags it was installed with.

The service cannot start while a keepalive started elsewhere runs. On a
terminal, `service install` asks whether to stop that one; `--replace`
stops it without asking. Otherwise it installs anyway and warns that the
service will not start while the other one runs: run `keepalive stop`, then
`keepalive service start`, or log out and back in.

With `-b`, the service pauses instead of ending: at the threshold it stops
keeping the machine awake, and it carries on once the battery is 5 points
above the threshold or the machine is on external power. `-b 100` therefore
means "only while plugged in".

The service always keeps a log (see [Logs](#logs)) and shows a desktop
notification when it cannot start or stops on its own, at most once every
10 minutes per kind, also across restarts (the state is kept in
`keepalive/notified.json` in the user cache directory). On macOS and Linux,
`keepalive doctor` flags a service that keeps restarting.

## Controlling a running keepalive

Only one keepalive runs per user. Wherever it was started (a terminal, the
service or `keepalive run`), these commands control it:

```sh
keepalive status            # what it is doing; exit status 3 if none is running
keepalive status --short    # the same in a few words, for a status bar
keepalive status --follow   # and keep printing its events
keepalive pause 1h          # let the machine sleep for an hour
keepalive resume            # or end the pause now
keepalive extend 30m        # move the end; -15m shortens it
keepalive extend --until 17:00
keepalive active on         # turn activity simulation on (or off)
keepalive stop
```

```
keepalive 2.1.1 · pid 4242 · started in a terminal at 10:02
  session     1h12m left (until 12:02); keeps the system and display awake
  activity    simulating input via CoreGraphics
  power       IOPMAssertion(PreventUserIdleSystemSleep, PreventUserIdleDisplaySleep, PreventSystemSleep)
  battery     80% · stops at 20%
```

- `pause` releases the sleep hold and stops simulating activity, for a while
  or, without a duration, until `resume`. A session with an end still ends
  then. A pause is not kept across a restart or a new login.
- `extend` gives a session without an end one. The login service has no end
  and refuses it; pause the service instead.
- A keepalive older than 2.1 does not know `pause`, `resume` and
  `extend --until`; restart it after an update.

Running `keepalive` in a terminal while another one runs opens the UI
attached to it. Starting a second session fails and points at the running
one; `--replace` takes over instead.

## Configuration

Settings you always want go in a TOML file. Precedence: flag > `KEEPALIVE_*`
environment variable > [profile](#profiles) > config file > default.

```sh
keepalive config init     # write a commented template
keepalive config show     # the effective settings and where each comes from
keepalive config path
```

The file is `~/.config/keepalive/config.toml` (`$XDG_CONFIG_HOME` if set) on
macOS and Linux, and `%APPDATA%\keepalive\config.toml` on Windows. Keys are
the long flag names in snake_case: `duration`, `battery`, `active`,
`active_idle`, `active_interval`, `active_keys`, `schedule`,
`keep_display`, `notify`, `log`, `log_file`. The environment variable is
`KEEPALIVE_` plus the key in upper case.

```toml
active = true
active_idle = "90s"
schedule = "Mon-Fri 08:00-16:00"
```

```sh
KEEPALIVE_ACTIVE_IDLE=3m keepalive -a
```

`config init` does not touch an existing file; `config init --force`
replaces it and keeps the old one as `config.toml.bak`.

Single settings can also be changed without an editor. The rest of the file,
with its comments, stays as it is:

```sh
keepalive config set battery=20 active=true
keepalive config unset battery
keepalive config show --json     # for scripts
```

### Profiles

A profile is a named set of the same settings, in a table at the end of the
file:

```toml
battery = 20

[profiles.work]
schedule = "Mon-Fri 08:00-16:00"
active = true

[profiles.presenting]
active_keys = true
battery = 0              # 0 or "" turns off a limit set above
```

```sh
keepalive --profile presenting -d 1h
keepalive service install --profile work
KEEPALIVE_PROFILE=work keepalive config show
```

It changes only the settings it names. `keepalive run`, `config show`,
`config set` and `config unset` take `--profile` too, and
`keepalive config remove-profile presenting` removes one.

### Control socket

The control socket that `status`, `stop` and the other commands use lives
in `keepalive/` under `$XDG_RUNTIME_DIR` (Linux; `/run/user/<uid>` when the
variable is not set, as in cron jobs), the user cache directory (macOS) or
`%LOCALAPPDATA%` (Windows). `KEEPALIVE_RUNTIME_DIR` moves it. If something
deletes the socket, keepalive puts it back within 30 seconds. On
macOS and Linux, if that directory already exists and other users can read
it (such as `/tmp` on Linux), keepalive uses a private `keepalive-<uid>`
directory inside it and leaves the directory's own permissions alone.
Symlinks are resolved first, so `/tmp` on macOS means
`/private/tmp/keepalive-<uid>` for every command. When the directory cannot
be used, keepalive does not start (the service logs it and notifies once);
`keepalive run` runs its command anyway, without control.

## Output and scripting

Headless output is one line per event:

```
10:02:11 keeping system and display awake for 2h0m (until 12:02), stopping at 20% battery, simulating activity
10:04:11 active: waiting for idle (needs 3m0s)
10:07:11 active: simulating input via CoreGraphics mouse events
12:02:11 stopped: duration reached
```

`--json` prints NDJSON instead, one object per event:

```json
{"time":"…","type":"started","snapshot":{…},"message":"keeping system and display awake for 30m (until 14:34)","reason":""}
```

- `type`: `started`, `snapshot`, `activity`, `battery`, `warning`,
  `schedule`, `stopping`, `stopped`.
- `snapshot`: `running`, `started_at`, `ends_at`, `remaining` (seconds),
  `mode` (`indefinite`, `duration`, `until`), `active`, `activity`
  (`state`, `method`, `reason`, `hint`, `last_burst`, `idle`), `battery`
  (`percent`, `available`, `threshold`, `pause`: true when the threshold
  pauses rather than stops), `keep_display`, `power_hold`, `schedule`,
  `in_window`, `next_change`, `watching`, `paused` (`""`, `"schedule"`,
  `"battery"` or `"user"`: why nothing is held right now), `paused_until`
  (when a pause by the user ends on its own).
- `activity.state`: `off`, `waiting_idle`, `simulating`, `paused_user`,
  `paused_locked`, `degraded`.
- `reason` on `stopping`/`stopped`: `user`, `duration`, `until`, `battery`,
  `signal`, `ipc`, `process_exited`, `command_exited`, `error`.

A `snapshot` event with "paused" or "resumed" at the start of its `message` is
the user pausing or resuming.

`keepalive status --json` prints `{pid, version, origin, snapshot}`, and
`keepalive doctor --json` the whole report.

| Exit status | Meaning |
|---|---|
| 0 | ended normally, including Ctrl+C and `keepalive stop` |
| 1 | runtime error, e.g. nothing can keep the machine awake; `doctor`: a check failed |
| 2 | usage error: a bad flag, value, schedule or process, or a mistyped command (with a suggestion) |
| 3 | `status`, `stop`, `pause`, `resume`, `active`, `extend`: no keepalive is running |
| *n* | `keepalive run`: always the command's exit status (127 not found, 126 not executable) |

`--notify` controls desktop notifications when keepalive stops on its own or
activity simulation fails. They are on by default except in the interactive
UI; `keepalive run` sends none when its command ends.

## Troubleshooting

Start with:

```sh
keepalive doctor            # every check, each problem with a fix
keepalive doctor --probe    # also move the pointer once and verify the idle reset
```

| Problem | Fix |
|---|---|
| macOS: "Accessibility permission is missing" | Turn on the app `doctor` names under Privacy & Security → Accessibility. After an update, remove the entry and add it again. |
| macOS: no notifications | They come from Script Editor; allow it under System Settings → Notifications. |
| Linux: "no write access to /dev/uinput" | Install the package, or add the udev rule under [Linux](#linux). |
| "user input monitoring unavailable" | Activity stays paused until complete keyboard and pointer monitoring works. On macOS check Input Monitoring; on X11 install `xinput`; on Wayland use existing complete input-device access or an X11 session. |
| Linux: the XWayland warning | Start Slack or Teams with `--ozone-platform=wayland`. |
| Linux: the inhibitor is refused | logind's polkit rules refuse it outside a desktop session; run keepalive from the desktop. |
| Windows: "Windows dropped the synthetic input" | An administrator window has focus; see [Windows](#windows). |
| "another keepalive is already running" | `keepalive status`, `keepalive stop`, or start with `--replace`. |
| doctor: the service is "restarting repeatedly" | Read its log: `~/Library/Logs/keepalive/service.log` on macOS, `journalctl --user -u keepalive.service` on Linux. Then `keepalive service restart`. |
| "the running keepalive is an older version" | It was started before an update: `keepalive stop` and start it again, or `keepalive service restart`. |

## Logs

`-l` writes a debug log and prints its path at start; `--log-file PATH`
picks another file. The default is `keepalive.log` in the user cache
directory:

| OS | Log file |
|---|---|
| macOS | `~/Library/Caches/keepalive/keepalive.log` |
| Linux | `~/.cache/keepalive/keepalive.log` (`$XDG_CACHE_HOME` if set) |
| Windows | `%LOCALAPPDATA%\keepalive\keepalive.log` |

The login service always writes an info log: there, or where `--log-file`
or `log_file` says (a relative `log_file` in the config file is relative to
that file). If it cannot open that file, it falls back to the default and
notifies you once. On macOS its console output goes to
`~/Library/Logs/keepalive/service.log`; on Linux see
`journalctl --user -u keepalive.service`.

## Migrating from 1.x

2.0.0 changes a few things. The [CHANGELOG](CHANGELOG.md) has the full
list; the ones that break scripts:

- `-l` writes its log to the user cache directory, not the current
  directory (see [Logs](#logs)).
- `-d` must be at least one minute; `-d 0` and `-d 30s` are errors.
- Only one keepalive runs at a time; use `status`/`stop`, or `--replace`.
- Release files are named `keepalive_<version>_<os>_<arch>`, and Homebrew
  installs a cask.
- The Go module is `github.com/stigoleg/keep-alive/v2`.
- The menu bar app of 1.x is gone. 2.1 has a new, native one for macOS 14
  and later: [Menu bar app](#menu-bar-app-macos). keepalive itself needs
  macOS 13 or later.

## Building from source

```sh
make check                    # gofmt, go vet for every OS, go test -race
make build                    # bin/keepalive
make docs                     # man pages and shell completions
KEEPALIVE_SIGN=0 make app     # bin/KeepAlive.app, unsigned; needs Xcode 16
make test-app                 # the menu bar app's tests
KEEPALIVE_SIGN=0 make snapshot  # every release artifact in dist/, unsigned
```

`make app` does not replace an earlier build: move `bin/KeepAlive.app` away
first. The app's source is in [macos](macos). To look at all of its screens
without using it, draw them to PNG files:

```sh
swift run --package-path macos Snapshots OUTPUT_FOLDER "$PWD/bin/keepalive"
```

`make snapshot` needs [GoReleaser](https://goreleaser.com). The Linux
end-to-end tests run in Docker: `test/docker/power/run.sh` (sleep
inhibitors against a mocked D-Bus), `test/docker/activity` (activity
simulation on X11) and `test/docker/install/run.sh` (the install script, on
clean systems). Releases are made with `make release`; see
[RELEASING.md](RELEASING.md). Manual test checklists per platform are in
[docs/testing](docs/testing).

## License

[MIT](LICENSE)
