# CLI Reference

[← Documentation index](README.md) · [Configuration](configuration.md) · [Runtime](runtime.md) · [Troubleshooting](troubleshooting.md)

## Command Reference

This section lists the main terminal commands. You do not need all of them to get started.

### Everyday commands

```bash
macrowhisper --help
macrowhisper --version
macrowhisper --reveal-config
macrowhisper --validate-config
macrowhisper --service-status
macrowhisper --get-config
macrowhisper --editor
macrowhisper --editor url
macrowhisper --editor status
macrowhisper --editor disable
macrowhisper --editor enable
macrowhisper --editor port
```

Short aliases are available for the common commands: `-h` is `--help`, `-v` is
`--version`, and `-s` is `--status`.

### Daemon startup and diagnostics

Starting `macrowhisper` with no command runs the foreground daemon. These
options control that run:

```bash
macrowhisper --config "/path/to/macrowhisper.json"
macrowhisper --verbose
macrowhisper --debug-ax-tree
```

`--config` normalizes and saves the path for future starts. If a daemon is
already running, it switches that instance to the path; otherwise the next
daemon start uses it. When combined with `--reveal-config` or
`--validate-config`, it selects the path for that command without changing the
saved path.

`--verbose` enables debug console output and detailed logging for that daemon
run. It also disables log redaction for that run; it does not change the
`defaults.redactedLogs` setting in the config file. `--debug-ax-tree` is a
read-only quick diagnostic that dumps the front application's Accessibility
tree to the log and does not require a daemon.

### Config commands

These do not require the running background service.

```bash
macrowhisper --reveal-config
macrowhisper --get-config
macrowhisper --set-config "/path/to/folder-or-file"
macrowhisper --validate-config
macrowhisper --reset-config
macrowhisper --update-config
macrowhisper --schema-info
```

Useful notes:

- `--set-config` saves the config path for future runs and switches a running
  daemon immediately when one is available
- `--reset-config` restores and creates the default path, switching a running
  daemon immediately when one is available
- if you pass a directory, Macrowhisper uses `<dir>/macrowhisper.json`
- `--reveal-config` creates the effective config file if it is missing, then
  opens it in Finder
- `--validate-config` checks both JSON validity and config rules; an explicit
  `--config` path is validated for that command without being saved
- `--update-config` migrates older versions one at a time, adds missing clipboard settings, and sorts settings alphabetically inside `defaults` and each action. Each version upgrade keeps an immutable backup for that target version. Routine updates create no backup. See [configuration upgrades](configuration.md#versioning-notes).

### Local configuration editor

Editor hosting is enabled by default. Its preference is stored in macOS user
defaults, outside the JSON configuration, and applies across all configuration
paths. Availability changes apply immediately to a running daemon without
restarting recording automation. If the daemon is stopped, the saved preference
is used on its next start.

```bash
macrowhisper --editor status
macrowhisper --editor disable
macrowhisper --editor enable
```

`--editor disable` lets accepted requests finish, then stops the HTTP listener
and invalidates outstanding bootstrap tokens and bearer sessions. If a request
does not finish in time, the command fails and leaves the listener and saved
preference unchanged. `--editor enable` starts the listener using
the saved preferred port, with an OS-selected loopback port if that port is
occupied. If startup fails, hosting remains disabled and the command reports
the error. While hosting is disabled, `-e` and `-eu` report the disabled state
instead of opening the editor or returning a URL.

The browser-link commands contact the already-running daemon and require editor
hosting to be enabled. They do not start a second daemon, install or modify a
service, switch the configuration path, or fall back to the fixture preview:

```bash
# Start once if the service is not running
macrowhisper --start-service

# Open a fresh authenticated browser link
macrowhisper --editor

# Print only the fresh credential-bearing URL
macrowhisper --editor url
```

`-e` is an alias for `--editor`, and `-eu` is an alias for `--editor url`.
`--editor` opens the URL with the default browser and
prints the clean loopback address that was opened. If opening the browser
fails, use `--editor url` and paste that fresh URL into a browser.
`--editor url` writes only the URL to standard output; failures go to
standard error and return a nonzero status. Both commands require a reachable
daemon; they do not start one automatically.
If the editor page or a referenced built asset is missing, both commands fail
with the missing resource named on standard error instead of returning a link.
Use one editor opening command per invocation. `--editor` may be combined with
`--verbose`; `--editor url` rejects extra arguments to keep its output
URL-only.

When enabled, the daemon binds the editor to `127.0.0.1`. It tries the saved
preferred port, or `49172` by default, and uses an OS-selected available loopback port when that port is occupied. The
URL always contains the actual port. The CLI obtains a short-lived, single-use
bootstrap token through the same-user Unix socket. The browser exchanges the
token from the URL fragment for a bearer session and removes the fragment from
the address bar. Sessions are held in that tab's `sessionStorage` and expire
after eight hours without authenticated activity; an active tab extends the
idle deadline. They are invalidated when the editor is disabled, the listener
changes port, or the daemon restarts. A clean-URL reload in the same tab normally
remains connected while hosting is enabled; a new tab or expired session needs
a fresh editor command. Browser tab restoration may restore a session. Treat
the URL as a secret while it is valid.

An editor port preference lives in macOS user defaults, outside the JSON
configuration:

```bash
macrowhisper --editor port           # saved/default preference and actual address (-ep)
macrowhisper --editor port 5200      # set preference; decimal port 1024...65535
macrowhisper --editor port reset     # prefer built-in port 49172 again
```

`-ep` is an alias for `--editor port` with no port argument.

Set and reset apply immediately to a running editor listener when hosting is
enabled, without restarting the daemon's recording automation. With no daemon,
they save the preference for the next start. Port preferences remain readable
and settable while hosting is disabled; in that state, these commands only read
or change the preferred port and never activate the listener. When enabled, the
commands report the preferred port and actual bound address separately; an
occupied preferred port yields a usable fallback address. If a rebind fails,
the old listener and preference remain. An old tab may disconnect, so keep it
open until any unsaved drafts are copied or reapplied after opening the current
address with `-e` or `--editor url`.

The connected editor writes Defaults, Inserts, URLs, Shortcuts, Shell, and
AppleScript actions. The standalone Vite preview is the fixture-backed mode. See the
[local configuration editor guide](editor.md) for the controls, inheritance,
save timing, conflict handling, invalid-file behavior, and resource layout.

### Service commands

```bash
macrowhisper --install-service
macrowhisper --start-service
macrowhisper --stop-service
macrowhisper --restart-service
macrowhisper --uninstall-service
macrowhisper --service-status
```

`--install-service` copies the signed executable to
`~/Library/Application Support/Macrowhisper/runtime/bin/macrowhisper`, copies
the schema and editor assets to `runtime/share/macrowhisper/`, and updates the
launchd plist. `--start-service` refreshes the service files and starts the job
if needed. An unchanged running service stays running. If the files changed, it
restarts the managed service. If no service is running, the command stops a
reachable foreground daemon before starting the job.
`--stop-service` stops both the launchd job and any daemon reachable through the
local socket. `--restart-service` stops, waits briefly, and starts again using
the refreshed copy. `--uninstall-service` stops the job and removes the plist
and managed runtime directory. The original installation, config, and logs remain.

`--service-status` reports the CLI version, the running service version when
available, and the configured service executable path. It also indicates when
the managed files need refreshing with `--restart-service`.

The foreground command still runs the executable you invoke. Installing or
starting the managed service requires the project’s signed executable. A
SwiftPM build or a differently signed binary cannot install the service copy.
The background copy has a stable path across upgrades. After upgrading, run
`--restart-service` to refresh it. macOS may require Accessibility access
for that path when migrating an existing service. See
[service troubleshooting](troubleshooting.md#service-status-and-lifecycle).

### Action management commands

These commands are sent to the running daemon.

```bash
macrowhisper --list-actions
macrowhisper --list-inserts
macrowhisper --list-urls
macrowhisper --list-shortcuts
macrowhisper --list-shell
macrowhisper --list-as

macrowhisper --add-insert <name>
macrowhisper --add-url <name>
macrowhisper --add-shortcut <name>
macrowhisper --add-shell <name>
macrowhisper --add-as <name>

macrowhisper --remove-action <name>
```

### Runtime commands

These are for use while the background service is running.

```bash
# Check runtime state
macrowhisper --status
macrowhisper --reset-clipboard
macrowhisper --get-action [<name>] [--meta <value>]
macrowhisper --get-icon
macrowhisper --folder-name [<index>]
macrowhisper --folder-path [<index>]

# Request a fresh transcription
macrowhisper --transcribe [<index|folderName|folderPath|audioPath>]

# Set or clear the default action
macrowhisper --action [<name>]

# One-time controls
macrowhisper --auto-return [<true|false>]
macrowhisper --schedule-action [<name>]
macrowhisper --mute-triggers [<true|false|duration>]

# Execute actions
macrowhisper --copy-action <name> [--meta <value>]
macrowhisper --exec-action <name> [--meta <value>]
macrowhisper --run-auto [--meta <value>]

# Other runtime tasks
macrowhisper --check-updates
macrowhisper --version-state
macrowhisper --version-clear
```

Before using runtime commands, make sure the service is running:

```bash
macrowhisper --start-service
```

### Runtime command reference

#### Inspect state

| Command | What it does |
| --- | --- |
| `--status` | Shows whether the daemon is running and includes trigger mute state. |
| `--get-action` | Shows the current active action name. |
| `--get-action <name>` | Shows the processed output for that action. |
| `--get-icon` | Shows the icon for the active action. |
| `--folder-name [<index>]` / `--folder-path [<index>]` | Looks up the active folder, then completed folders newest first (`0` is first). Skips folders with readable metadata whose `kind` matches `meeting` after trimming surrounding whitespace and ignoring case; invalid or incomplete completed folders are skipped too. |

#### Set defaults

| Command | What it does |
| --- | --- |
| `--action <name>` | Sets the default active action. |
| `--action` | Clears the default active action. |

#### One-time runtime controls

| Command | What it does |
| --- | --- |
| `--schedule-action <name>` | Uses that action for the next recording, or immediately for the currently active recording session. |
| `--schedule-action` | Clears the scheduled action. |
| `--auto-return true\|false` | Turns one-time auto-return on or off for the next recording, or for the currently active recording session. |
| `--auto-return` | Clears one-time auto-return. |
| `--mute-triggers true\|false` | Saves trigger muting on or off in config. |
| `--mute-triggers <duration>` | Temporarily mutes triggers for a positive duration such as `30`, `30s`, `5m`, or `1h` (`30` means seconds). |
| `--mute-triggers` | Unmutes and clears any temporary mute timer. |
| `--reset-clipboard` | Discards clipboard context captured so far and starts a fresh capture boundary. |

You can check mute state through `--status`.

#### Execute actions

| Command | What it does |
| --- | --- |
| `--exec-action <name>` | Runs one specific action right now. |
| `--run-auto` | Runs automatic selection logic against the latest valid or chosen recording. |
| `--copy-action <name>` | Renders an action and copies the result using live context placeholders at invocation time, without polluting clipboard capture. |

#### Other runtime commands

- `--check-updates` forces an update check, even when automatic checks are disabled or throttled, and prints whether Macrowhisper is current, an update is available, or the check failed. Failures return a nonzero exit status and include the diagnostic log path. The check runs synchronously; when an update is available, the dialog's **Open Release** button opens the GitHub release page but does not install the update.
- `--version-state` prints the update-check timestamps and reminder state for debugging.
- `--version-clear` clears the update-check UserDefaults so the next check starts without prior timing or reminder state.

### Important runtime details

- `--run-auto` does not take an action name
- `--run-auto` does not consume or clear one-time runtime state such as `--auto-return` or `--schedule-action`
- enabling `--auto-return` cancels a scheduled action; scheduling an action cancels auto-return
- `--exec-action` clears pending auto-return and scheduled-action state when no recording session is active. If a recording is active, it preserves that one-time state for the session.
- if persistent trigger muting is already `true`, then `--mute-triggers <duration>` is ignored

### Transcribe audio

Use `--transcribe` to ask Superwhisper to transcribe audio again, even if the
original recording has missing, malformed or incomplete metadata. The running
Macrowhisper service opens the audio in Superwhisper with a request to keep
your current app in front. No Superwhisper CLI installation is needed.

```bash
macrowhisper --transcribe                         # newest usable recording
macrowhisper --transcribe 1                       # previous recording with audio
macrowhisper --transcribe 1797816515              # exact recording folder name
macrowhisper --transcribe ~/Archive/1797816515    # folder path
macrowhisper --transcribe "./Interview 1.mp3"     # audio file
```

- Without an argument, Macrowhisper looks in the configured `recordings` directory,
  newest folder creation date first. Indexes start at `0`. Known meetings and
  folders without nonempty audio are skipped. A failed transcription still
  counts, so indexes can differ from `--folder-name` and `--folder-path`.
- An exact recording folder name takes precedence over an index, including
  for numeric names. An explicit folder can be a meeting. If the selected
  folder has no usable audio, the request fails without choosing another one.
- Use a slash, a leading dot or `~` to indicate a path. Relative paths use the
  calling directory. Use `./clip.wav` for a file in that directory.
- A folder lookup prefers `output.ogg`, then `output.wav`, then the first other
  nonempty audio file in filename order. You can also specify an OGG, WAV,
  MP3, M4A or other macOS-recognized audio file directly. Superwhisper must
  support the file and your account must have file transcription available.
- If a recording appears to be in progress or the file changes during the
  stability check, wait until recording finishes before trying again.

Success confirms that macOS opened the audio in Superwhisper. Transcription
and action execution happen afterward. The watcher handles the new recording
with its usual [readiness and action rules](runtime.md#recording-readiness-and-arrival-boundaries),
including any pending one-time action. The new session captures its own
context. To run an action using an existing transcript, use `--run-auto` with
an optional `--meta` instead.

### Meta: use a different `meta.json`

By default, action commands use the latest valid, eligible Superwhisper result.
Recordings whose metadata `kind`, after trimming surrounding whitespace,
matches `meeting` without regard to case are skipped during this implicit
lookup. Other kinds and missing `kind` values follow normal validity rules.

Use `--meta` when you want to point Macrowhisper to:

- a specific recording folder name
- a specific recording folder path
- a direct JSON file with compatible `meta.json` content

How Macrowhisper reads the value:

- a value containing `/`, beginning with `~`, or beginning with `.` is treated as a path; relative path values are resolved from the current working directory
- `~` is expanded
- a directory path loads `<directory>/meta.json`; a file path loads that JSON file directly
- otherwise, the value is treated as a recording folder name under the configured Superwhisper `recordings` directory
- without `--meta`, Macrowhisper chooses the newest completed folder according to the [recording readiness rules](runtime.md#recording-readiness-and-arrival-boundaries)
- an explicit `--meta` selects the requested source even when its metadata `kind` is `meeting`
- when `languageModelName` is non-empty, the required field is a non-empty string `llmResult`; otherwise it is a non-empty string `result`

Examples:

```bash
# Recording folder name inside the recordings directory
macrowhisper --get-action summarizeEmail --meta 2026-03-01_10-00-00
```

```bash
# Folder path that contains meta.json
macrowhisper --copy-action summarizeEmail --meta ~/superwhisper/recordings/2026-03-01_10-00-00
```

```bash
# Direct JSON file
macrowhisper --exec-action summarizeEmail --meta ~/tmp/custom-meta.json
```

```bash
# Show the active action name
macrowhisper --get-action
```

```bash
# This is invalid because --meta needs a specific action name here
macrowhisper --get-action --meta 2026-03-01_10-00-00
```

```bash
# Let Macrowhisper choose the action automatically
macrowhisper --run-auto --meta 2026-03-01_10-00-00
```

### `moveTo` when using `--meta`

For `--exec-action` and `--run-auto`:

- when execution uses a recording folder (the default source or a recording-folder `--meta`), the final action's `moveTo` controls post-processing: `null` or omission inherits `defaults.moveTo`, explicit `""` keeps the folder in place even when that default is nonempty, and a nonempty path or `.delete` overrides it
- if `--meta` points to a direct JSON file, `moveTo` is skipped because there is no recording folder to move or delete
- `.none` is an action payload shortcut, not a `moveTo` value

### Behavior matrix

| Behavior | `--exec-action <name> [--meta <value>]` | `--run-auto [--meta <value>]` | `--get-action <name> [--meta <value>]` | `--copy-action <name> [--meta <value>]` |
| --- | --- | --- | --- | --- |
| Processes placeholders | Yes | Yes | Yes | Yes |
| Uses latest valid recording by default | Yes | Yes | Yes | Yes |
| Can use `--meta` | Yes | Yes | Yes | Yes |
| Evaluates `inputCondition` | Yes | Yes | No | No |
| Runs side effects such as open, paste, or scripts | Yes | Yes | No | No |
| Applies `actionDelay` | Yes | Yes | No | No |
| Applies `nextAction` | Yes | Yes | No | No |
| Uses watcher-style auto selection | No | Yes | No | No |
| Applies `moveTo` | Yes, except direct JSON `--meta` | Yes, except direct JSON `--meta` | No | No |
| Simulates ESC with `simEsc` | No practical effect in CLI execution | No practical effect in CLI execution | N/A | N/A |
| Restores clipboard | Chain-level: once at the end if the chain wrote to the clipboard and the final step enables restore | Chain-level: once at the end if the chain wrote to the clipboard and the final step enables restore | No | No |
| Writes to clipboard | Only if the action itself does so | Only if the action itself does so | No | Yes |
| Consumes one-time runtime state | Clears pending auto-return and scheduled action when no recording is active; preserves them for an active session | No | No | No |

---

## Updating and Version Checks

### Homebrew update

```bash
brew update
brew upgrade macrowhisper
macrowhisper --restart-service
```

Restart after upgrading to refresh the managed service copy. Existing service
users may need to grant Accessibility permission to the new runtime path once.
The signed identity helps macOS retain permission on later updates, although
macOS can still request authorization.

### Script update

```bash
curl -L https://raw.githubusercontent.com/ognistik/macrowhisper/main/scripts/install.sh | sudo sh
macrowhisper --restart-service
```

Manual update check while running:

```bash
macrowhisper --check-updates
```

---

## Full Uninstall

Macrowhisper has four main parts:

**The service**

- the background process
- usually installed at `~/Library/LaunchAgents/com.aft.macrowhisper.plist`
- its managed executable and schema are under `~/Library/Application Support/Macrowhisper/runtime/` and are removed by `--uninstall-service`

**The binary**

- the executable itself
- usually installed by Homebrew or at `/usr/local/bin/macrowhisper`

**Editor resources**

- the JSON schema and bundled browser files
- usually installed by Homebrew at `/opt/homebrew/share/macrowhisper` or
  `/usr/local/share/macrowhisper`, alongside the selected `bin` prefix

**Your config files**

- your settings and preferences
- by default in `~/.config/macrowhisper`

**The generated attachment cache**

- temporary PNG files created for native clipboard attachment handoff
- stored in `~/Library/Caches/Macrowhisper/ClipboardAttachments`

### Step 1: Stop the service

```bash
macrowhisper --stop-service
```

### Step 2: Remove the service and binary

If you installed with Homebrew:

```bash
macrowhisper --uninstall-service
brew uninstall macrowhisper
```

If you installed with the script:

```bash
macrowhisper --uninstall-service
sudo rm -f /usr/local/bin/macrowhisper
sudo rm -rf /usr/local/share/macrowhisper
```

For a custom script-install directory, remove only the matching binary and
owned resource root: if `BIN_DIR` was `/path/with spaces/bin`, remove
`/path/with spaces/bin/macrowhisper` and
`/path/with spaces/share/macrowhisper`. The installer never owns or removes
the rest of the prefix.

### Step 3: Complete data cleanup

For a complete uninstall, remove Macrowhisper's configuration, logs, and generated attachment cache:

```shell
# Remove config
rm -rf ~/.config/macrowhisper

# Remove logs
rm -rf ~/Library/Logs/Macrowhisper

# Remove generated clipboard attachment cache
rm -rf ~/Library/Caches/Macrowhisper
```
