# Local configuration editor

[Documentation index](README.md) · [CLI reference](cli-reference.md) · [Configuration](configuration.md)

Macrowhisper includes a local browser editor for the configuration file. It is
served by the running daemon and is reachable only through a loopback address.
The JSON file remains the canonical configuration: the editor reads it,
validates changes through `ConfigurationManager`, and writes the same file.
There is no second editor database.

## Current scope

The connected editor writes Defaults and all five action types:

| Area | Connected behavior |
| --- | --- |
| Defaults | Review shared behavior in concise section summaries, then open one area at a time to change paths, timing, clipboard, recording, and chain controls. Defaults starts fully collapsed whenever you enter it. |
| Inserts | Create, duplicate, rename, edit, and delete Insert actions; add only the overrides, triggers, conditions, and links that differ from normal behavior. Conditions use plain-language inside/outside choices and can target Payload or an eligible setting that the action explicitly configures. |
| URLs | Create, duplicate, rename, edit, and delete URL actions. Edit the URL, opening choices, configured overrides, conditions, triggers, and chain links. Conditions label the URL-content target **Payload**, as they do for Inserts. A real line feed is allowed inside the replacement portion of a complete supported placeholder; line breaks elsewhere remain visible for repair and block saving rather than being silently removed. |
| Shortcuts, Shell, AppleScript | Create, duplicate, rename, edit, and delete actions. Set Shortcut input or run mode, edit multiline shell or AppleScript source, and configure execution settings, conditions, triggers, and chains. |

To paste captured files after dictation, open **Defaults → Clipboard**. Enable
**Clipboard attachments**, then **Paste clipboard attachments** under
**Attachment pasting**. **Attachment paste delay** sets the wait before each
file. To enable pasting only for specific apps, leave automatic pasting off in
Defaults and add the override under the matching Insert’s **Action settings**.
Buffered files are included. See [automatic attachment pasting](clipboard-and-recordings.md#automatic-attachment-pasting)
for chain behavior, Return timing, and manual recovery.

Under **Defaults → Clipboard → Inline markers**, the experimental references
use timed voice dictation. Turn off **Silence removal** in Superwhisper’s
Advanced settings before recording to reduce timing misalignment. Every action
type can override these settings under **Action settings**. The root action’s
values apply to its entire chain. See [clipboard markers](clipboard-and-recordings.md#clipboard-markers)
for the requirements and numbered XML behavior.

The Defaults page begins with this introduction: “Set shared behavior here.
The fallback in the header runs when no trigger matches. Actions can override
some settings. Built-in marks Macrowhisper’s original value.” The General
behavior section has no description; its collapsed summary shows the settings
inside it rather than repeating the fallback from the header.

The compact, sticky header keeps a **Fallback** picker (accessible name
**Current fallback action**) visible on every editor screen. This is the only
editable control for `defaults.activeAction`; the Defaults General section does
not repeat it. The picker shows the selected action name or **No fallback** and
saves a selected action immediately. Choosing one sets the fallback without
running or testing it. Brief save feedback stays beside the picker without
moving the page. The header keeps the controls on one row while they fit and
wraps them when space runs out; the picker menu stays within the viewport.
**No fallback** means no action runs as the runtime fallback:
`null` or `""` in `defaults.activeAction` means no fallback, not inheritance or
a reset to a built-in action. The control is unavailable while the configuration
cannot be safely edited, such as when the file is invalid, the editor is
disconnected, or migration is required.

One icon-only sidebar toggle appears before the breadcrumbs at every width. It
has no persistent square border and shows an indication on hover or keyboard
focus. Its accessible name is **Hide sidebar** or **Show sidebar**, according
to its state. On desktop, it collapses or reveals the navigation rail; at
narrow widths, it opens or closes the navigation drawer. Press **⌘⇧S** to toggle
it at either width without focusing the drawer's close button or the header
toggle. At desktop widths, if focus is in the sidebar when you press it, focus
moves to the editor heading; if focus is outside the sidebar, it stays where
it is. At narrow widths, the shortcut keeps editor focus when opening the
drawer; if focus enters the drawer, closing it with the shortcut restores the
prior editor focus when available. Resizing into the narrow layout hides the
sidebar without moving keyboard focus to the toggle; if focus was inside the
sidebar, it moves to the editor heading. Press **⌘K** to reveal the sidebar if
needed and focus its search without changing scope: at the root
it searches across all five action groups, and inside a group it searches that
group's actions. Focusing an empty search leaves the current sidebar contents
in place. Names from every action group can appear in fallback and chain pickers.
Within each group's unfiltered sidebar list, actions appear alphabetically by
their stored names, including actions just created or renamed.
Inside a group, search filters the existing action list once, keeping its
heading and Back control visible. Each group offers a **New** action control
before searching; once a query is entered, a divider
takes the creation control's place above the results. Choosing a creation
control opens a name-only form: a new Insert starts with `{{swResult}}` as its
payload, and a new URL starts with an empty URL payload. The action is created
only after the name is submitted. New Shortcuts start with `{{swResult}}` input;
Shell and AppleScript source starts empty. The query and results remain visible after
selecting an action. Selecting a pinned action
or root search result keeps the root sidebar open; selecting a group result
keeps that group list open. Leaving a group clears its search query. An
unmatched group search can offer creation with the query as the name when it is
unused across all groups. The form opens with the name prefilled, and the action
is created only after the name is submitted. Defaults and action pickers keep the
no-action/inheritance choices explicit and support arrow-key selection. In
action rows, the stored action name is always primary. An action's overflow
trigger displays only an ellipsis, stays at the top right on narrow screens, and
retains an accessible label. For Insert
actions,
**Auto-paste** or **Do nothing** appears as secondary template detail when the
stored payload uses `.autoPaste` or `.none`; the detail never replaces the
stored name. URL actions also show **Do nothing** as secondary template detail
when the stored payload uses `.none`. Long secondary descriptions stay on one
truncated line when the row is hovered or reached by keyboard focus; the full
text is available as a tooltip. Cross-group pickers can link to any action.

Use the Up and Down arrows to move the keyboard highlight through visible
sidebar entries and Return to open the highlighted destination. At the root,
this includes Defaults and all five action groups; inside a group, it starts
with **All sections**, then the group's **New** control when shown, followed
by the visible actions. Moving the pointer over a sidebar row clears the
keyboard highlight. The current page marker stays quieter than the keyboard
target. Choosing a group focuses its action list; choosing **All sections**
returns focus to that group's entry at the root, so the arrows can continue
from there. Choosing an action keeps its row focused on
desktop; on mobile, the navigation drawer closes and focus moves to the editor
heading. Escape clears a nonempty query first. Press Escape again with an empty
query to leave search on desktop or close the drawer and return focus to the
sidebar toggle at narrow widths. When an action row has keyboard focus, Delete or Backspace opens its deletion
confirmation; these keys do not delete
while typing in search or another field. Use the plain number keys to browse
the rail: **0** returns to the root **All sections** view without opening
Defaults; **1–5** open the Inserts, URLs, Shortcuts, Shell, and AppleScript
lists, in that order. If the desktop rail is collapsed or the narrow drawer is
closed, the shortcut reveals it and focuses the destination. These shortcuts
leave the main editor unchanged and are ignored while typing in a field or
using a dialog or menu outside the navigation drawer. These shortcuts and the ones for
[Undo and Redo](#undo-and-redo) are listed in the **Editor details** popover at the
bottom left of the sidebar. The sidebar no longer displays number hint
badges. The existing Up/Down and Return navigation continues to work.

Voice triggers use one ordered list that can mix **Phrase** and **Regular
expression** rows. Phrase rows can match at the **Beginning** or **End** of a
dictation. Regular-expression rows show a **Regex** badge and have no placement
choice. Use **Add phrase** or **Add regular expression** to create the desired
row type. Phrase and non-voice rows have a compact actions menu for making the
value an exception, returning it to a normal match, or removing it. A regular-
expression row keeps the same menu for removal but does not offer exception
actions. Excluded saved values retain a visible **Except** badge after the menu
closes. The editor writes the configuration
syntax for these choices without showing marker characters in the normal
interface. It does not offer phrase/regex conversion because conversion would
change placement and matched-text removal semantics. Front-app and
Superwhisper-mode rows continue to accept their
documented direct regular expressions. In a connected editor, Macrowhisper
checks regex syntax with the same Apple engine it uses when running actions;
only a pattern that engine rejects is marked invalid. If the check is
unavailable, the editor may show a neutral note that the browser could not
verify a pattern. When multiple trigger types are configured, Trigger logic
offers **Any type can match
(default)** or **All types must match**; an omitted value uses the first behavior.
The Add trigger and Trigger logic rows share a compact, vertically balanced
footer rhythm; save and recovery feedback expands the logic control only while
that feedback is present.
When no trigger groups are configured, the expanded section shows **No triggers
configured** beside **Add trigger**. Once a trigger group exists, the remaining
trigger choices stay available in a compact footer.
Short info notes below a group explain contextual consequences without adding
another setting: regex matches stay in the dictation, while an exception-only
group matches when none of its values match.

### URL payloads

The URLs group describes the action as **Open links with the default or chosen
app.** Its **Payload** section explains that placeholder values are URL-encoded
by default. Choose **Open a URL** or **Do nothing** under the mode question. The
editor field is labeled **URL**; its character count and save status appear
below the field.

With **Open a URL** selected, enter the complete address to open. A web address
commonly starts with `https://`, but the editor does not require `://`, warn
while typing, or block an address based on its scheme. Schemes such as `mailto:`,
`tel:`, and app-specific schemes are accepted. The scheme identifies the kind
of destination; it is separate from the handler app. The URL action has
`openWith` and `openBackground` choices; Insert-only controls are not shown.
An empty or `null` `openWith` lets macOS use the default handler, while a
configured `openWith` chooses the app. These choices remain available when
**Open a URL** is selected but the URL field is empty, so they can be prepared
in advance. They have no effect until the action has a
URL payload.

The URL field keeps the address as configuration text. During Macrowhisper
placeholder expansion, static characters such as schemes, query separators,
and percent signs are preserved; only resolved placeholder values receive the
action's default URL encoding. The later URL opening path may parse or normalize
the completed address.

Long addresses wrap across visual lines in the URL field without adding line
breaks to the URL. You can drag the field's lower corner to change its height.
Pressing Return inside the replacement portion of a complete, supported
placeholder inserts a line break; the field displays it inline as `\n`.
Return in static text or an unsupported placeholder position
is blocked, and pasted or loaded line breaks in those positions remain visible
with an error. The editor saves a replacement line break using the v3 `\n`
token, written as `\\n` in JSON.

The replacement inspector is multiline. Return inserts a real line feed there.
In both Insert and URL replacement inspectors, typing the two characters `\n`
immediately inserts a real line feed and leaves the caret after it. In a URL
inspector, the same v3 replacement syntax as Inserts applies: a stored `\n`
token means a line break, while `\\n` means a literal backslash+n. The latter
appears as `\\n` in the URL field and replacement inspector. Typing `\n` in
static URL text leaves those characters unchanged. See [Placeholders and context](placeholders-and-context.md#escapes-and-replacement-line-breaks).

A line break in static URL text, an incomplete placeholder, or a placeholder
position the editor cannot represent safely shows an inline error and blocks
the save. Existing text remains available for deliberate repair; the editor
does not silently strip or rewrite line breaks. Only placeholder replacement
text uses the v3 newline tokens in URL actions; static URL text remains literal.

At runtime, Macrowhisper applies the URL action's escaping to resolved
placeholder values after their transforms and regex replacements. For example,
in `https://example.com/search?q={{result}}`, spaces or other reserved
characters in the resolved `result` value are encoded while static URL text is
preserved during placeholder expansion. `raw:` bypasses that placeholder
encoding and can produce an invalid URL if the value is not safe for its
position. `json:` keeps its documented JSON-escaping meaning. Regex replacement
newline behavior is described separately in [Placeholders and context](placeholders-and-context.md#escapes-and-replacement-line-breaks).

Choosing `.none` disables the payload, `inputCondition`, `simEsc`, and
`restoreClipboard` controls for that URL action. Their saved values are retained
and become available again if you restore a custom payload. The URL opening
choices have no effect without a payload. Triggers, action delay, `nextAction`,
and `moveTo` can still apply. An empty custom payload (`""`) remains distinct
from `.none`. When a URL action has no configured overrides, its Action
settings section says **No settings added** and keeps the Add setting control
available. Its subtitle is **Add opening choices or override Defaults for this
action.**

### Shortcut, Shell, and AppleScript payloads

For a Shortcut, choose **Run with input**, **Run without input**, or **Do nothing**.
The input is a template sent to the Shortcut named by the action. Empty or
whitespace-only input skips the Shortcut. **Run without
input** stores `.run` and keeps conditions available. Renaming or duplicating a
Shortcut action changes the exact macOS Shortcut name it invokes; it does not
rename or copy the Shortcut in the Shortcuts app.

Switching away from custom input or code keeps a temporary copy in this tab.
Switch back to restore it. Reloading the page clears the temporary copy.

For Shell, choose **Run a command** or **Do nothing**. For AppleScript, choose
**Run AppleScript** or **Do nothing**. The monospaced multiline fields preserve
source lines, quotes, backslashes, and language escapes as entered. The shell
runs through `/bin/bash -c` and AppleScript through `osascript -e`. Static source
stays literal, including `\n`; the editor handles JSON serialization on save.

The placeholder toolbar and occurrence inspector are available in custom input
and source. **Default** escaping follows the action type, **JSON string** uses
JSON string escaping, and **Raw** leaves the value unchanged. Shell escaping
handles backslashes, double quotes, backticks, and dollar signs. Place shell
placeholders inside double quotes when passing a value as one argument, and
review the surrounding command for the intended quoting. Single quotes and
other shell syntax are not automatically escaped. AppleScript escaping handles
backslashes and double quotes, so place ordinary placeholders inside AppleScript
string quotes. Use `raw:` deliberately when a placeholder supplies source code.
See [escaping rules](placeholders-and-context.md#escaping-rules) for details.

**Run asynchronously** and **Script wait timeout** inherit from Defaults unless
explicitly overridden. The built-in values are asynchronous execution and three
seconds. With asynchronous execution off, Macrowhisper waits up to the timeout
and can pass nonempty standard output to a later action through
`{{actionResult}}`. Runtime waits at least 0.1 seconds. **Do nothing** stores
`.none` and retains the other saved settings for when custom content is restored.

## Open the editor

Editor hosting is enabled by default. Its preference is stored in macOS user
defaults, outside the configuration file, and is shared across all
configuration paths. A running daemon applies availability changes immediately
without restarting recording automation. If the daemon is stopped, the saved
preference is used at its next start.

Check or change the preference with:

```bash
macrowhisper --editor status
macrowhisper --editor disable
macrowhisper --editor enable
```

`--editor status` reports whether hosting is enabled. `--editor disable` lets
accepted requests finish, then stops the HTTP
listener and invalidates outstanding bootstrap tokens and browser bearer
sessions. If a request does not finish in time, the command reports failure and
leaves hosting enabled so drafts remain recoverable. Review the editor's save
state before disabling it. `--editor enable` starts the listener using the
saved preferred port. While disabled, `-e` and `-eu` report that editor hosting
is disabled and do not provide a link.
The editor files remain installed, but the daemon does not serve them while
hosting is disabled.

The daemon must be running and editor hosting enabled to open the browser
editor. The URL commands do not start another daemon, switch configuration
files, install a service, or change launchd:

```bash
macrowhisper --start-service
macrowhisper --editor
```

`-e` is an alias for `--editor`. It requests a fresh authenticated link,
opens that link in the default browser, and prints the credential-free address
that was opened, for example `http://127.0.0.1:49172/`. If the browser cannot
be opened, copy a fresh link instead:

```bash
macrowhisper --editor url
```

`--editor url` (or its short alias `-eu`) prints only the credential-bearing
URL to standard output; it does not open a browser. Errors go to standard error
and return a nonzero status. A URL from either command is short-lived and
single-use for the initial browser exchange, so do not paste it into tickets,
shell history, or messages.
If no daemon can provide a URL, start the service and try again. If editor
hosting is disabled, enable it before requesting a link. A failed editor
listener does not stop the transcription daemon. Enabling starts the listener
using the saved preferred port, with an OS-selected loopback port if that port
is occupied. If enabling a disabled editor fails, hosting remains disabled and
the command reports the error.

If the bundled editor page or a script or stylesheet it references is missing,
the listener cannot start or issue a fresh URL. The URL commands report the
missing file instead of opening an unusable page. Restore the installed editor
resources (or rebuild `.build/editor` for a developer build), then run
`macrowhisper --editor enable`
or restart the service. Recording automation continues while the editor is
unavailable.

## Local authentication and sessions

The daemon prefers loopback port `49172` by default. If the preferred port is
occupied, the OS assigns another available loopback port and the fresh URL
includes the actual port. The server binds to `127.0.0.1`, not to the network
interfaces. The port preference is stored in macOS user defaults, outside
`macrowhisper.json`:

```bash
macrowhisper --editor port           # preference and actual bound port (-ep)
macrowhisper --editor port 5200      # choose a port from 1024 through 65535
macrowhisper --editor port reset     # return to built-in preference 49172
```

Set and reset move a running daemon's editor listener immediately without
restarting transcription automation when hosting is enabled. If the daemon is
stopped, the preference applies on its next start. Port preferences remain
readable and settable while hosting is disabled; changing or resetting one in
that state only updates the preference and never starts the listener. When
enabled, the commands report the actual address separately from the preference;
use `-e` or `--editor url` to reach the actual fallback address if the
preferred port is occupied. `-ep` is an alias for `--editor port` without a
port argument. A failed rebind leaves the old listener and saved preference in
place. An old tab may disconnect after a port change. Keep it open until you
copy or reapply any unsaved drafts at the new address; closing it can discard
tab-only drafts.

The CLI obtains the bootstrap credential through Macrowhisper's same-user Unix
socket. The socket is checked for ownership and type, and the daemon checks the
peer UID before issuing a credential. The browser receives the bootstrap token
in a URL fragment, exchanges it with the local server, and removes the fragment
from the address bar with `history.replaceState`; the token is not sent as a
request path or query parameter.

The exchange creates an origin-scoped bearer session. The editor keeps that
session in the browser tab's `sessionStorage`, sends it explicitly on protected
requests, and does not use cookies or local storage for the credential. A
session expires after eight hours without authenticated activity; an active tab
polls and extends that idle deadline. Sessions are invalidated when the editor
is disabled, the listener changes port, or the daemon restarts. Reloading the
clean URL in the same tab normally keeps the session while hosting remains
enabled. A new tab or expired session needs a fresh `macrowhisper --editor` or
`macrowhisper --editor url` link.
If an opening link has expired or was already used, the editor shows one
connection error with those commands; the old link cannot be reused.
Browser tab restoration may restore the session, so browser restart is not a
guaranteed sign-out. Changing ports changes the browser origin; a previous
tab's session cannot authenticate at the new address.

Use `-e` to open a new editor tab, or use `-eu` to print a fresh link for a
browser you open yourself. The clean address printed by `-e` is informational;
visiting it directly does not authenticate you.
If an unexpected page appeared at that address while Macrowhisper was stopped,
copy any unsaved drafts, then clear that address's browser site data before
opening the editor again. A different local process could have temporarily
served the same loopback port.

Reads and writes require the authenticated session. Writes additionally
require the exact loopback `Host`, the editor `Origin`, and JSON content. The
editor has no remote-access, action-execution, shell-evaluation, or arbitrary
file-read API. The folder-picker bridge can only present one native directory
panel and return the path the user explicitly selects; it cannot list or read a
supplied path. **Reveal** is similarly bounded: it accepts no browser
path and can reveal only the configuration currently selected by the manager.
This protects against unrelated websites and users; it is not a sandbox against
software already running as the same macOS user.

## Editing and saving

There is no global Save button. Discrete choices are submitted immediately.
Text fields and textareas—including numeric text fields—save when focus leaves
the control; ordinary numeric Defaults also save on Enter. The interface shows
`Unsaved`, `Saving…`, and a brief `Saved`
acknowledgement that clears after roughly two seconds; a failed request keeps
the draft and offers Revert or Retry until it is resolved. **Revert** discards
the local draft and restores the last successfully saved value without writing
to the configuration. Invalid numeric drafts stay local and show a concise
field-level error beneath their editor; they are not sent as malformed JSON.
Textarea placeholder
tools are part of the same editing boundary, so choosing a placeholder does not
save halfway through an insertion.

Creating an action has its own **Creating…** state and does not leave a
persistent `Saved` header after success. A failed create stays in the creation
form with its error shown there, so the name can be corrected or the request
retried.

The standalone Vite development preview uses deliberately different language:
it shows **Preview mode**, **Updating preview…**, and **Updated in preview**.
Its persistent notice and Editor details both explain that the sample values
stay in memory, reset on reload, and do not write `macrowhisper.json`. The live
editor alone uses **Connected** and **Saved** for an acknowledged canonical
configuration write.

Long Defaults sections are divided by quiet internal headings so related
decisions scan together without adding nested panels. Root timing values remain
visible beside their related behaviors because they can still be inherited by
action-level overrides. The Default next-action setting describes its effective
destination without repeating a second inline **Built-in** detail. **Return
delay** also controls the Return press forced by one-shot CLI auto-return, even
when the default **Press Return after insert** setting is off.

The compact status control at the bottom of the navigation stays quiet while
the editor is connected, changes to Saving or Not saved when a write needs
attention, and gives disconnected or runtime-fallback states semantic warning
color in addition to text. Open it for the current configuration filename,
**Copy path**, **Reveal**, and Appearance. The full path remains available from
the filename tooltip and Copy path without occupying the normal panel. Healthy
connection copy is omitted because the trigger already communicates that state.
The **Editor details** popover also includes its keyboard shortcut reference.
It stays in front of the editor when it extends beyond the sidebar in a narrow
desktop window, and its contents scroll when the window is short.
When the editor is disconnected, using runtime fallback, or cannot save, the
panel adds an explanation and **Copy diagnostics**. Those diagnostics include
the full path, schema version, revision, generation, fingerprint, and disk state
for troubleshooting; the revision is concurrency metadata, not editable history.

Folder path controls also offer **Choose…**. In a connected editor this opens a
native macOS directory picker through the local daemon. Choosing a directory
saves its path immediately; cancelling leaves the current value and any typed
draft unchanged. You can still type or paste a path. The Superwhisper folder is
the parent that contains its recordings, while **Move recording** accepts the
destination directory. Paths under the current user's home folder are stored
in the shorter `~/…` form.

Every mutation includes the revision that was read and is applied as one typed,
validated transaction. The revision identifies the daemon/configuration
generation, accepted version, and on-disk fingerprint. This prevents an older
browser response from silently replacing a newer change.

The editor distinguishes three related concepts in its labels: **Defaults** are
the user's shared configuration. Removing an entry under **Action settings**
resumes inheritance from those Defaults. **Built-in** identifies the value
Macrowhisper ships with for the specific root setting being edited. Built-in
action templates remain named action modes; they do not become the Built-in
value of an unrelated setting.
Ordinary dropdowns place the Built-in value first, then separate it visually
and semantically from explicit values. Searchable action pickers use the same
grouping for built-in, inheritance, no-action, and configured-action choices.
Eligible text and numeric root fields with an unambiguous shipped fallback offer
**Use built-in** only while they differ from that behavior. This control removes
the custom value and saves the change; it is distinct from Revert. Configuration
values retain their JSON meaning:

- `null` or an omitted action override means inherit from Defaults;
- `defaults.activeAction: null` or `""` means **No fallback**;
- `null` or an omitted ordinary numeric Default means use its shipped value;
- a blank ordinary numeric Default saves that built-in state, while `0` remains
  an explicit numeric zero;
- History retention displays its value in days; leaving it blank means keep
  forever;
- `""` means an intentional empty string, not inheritance;
- `false`, `0`, and empty payloads are not converted by truthiness rules; and
- built-in action values such as `.autoPaste` and `.none` remain distinct from
  custom text and preserve stored sibling settings. Template-owned controls and
  Conditions are unavailable while a template is active, but their stored
  values are retained and resume when the action returns to **Insert custom
  text**. Switching away from non-empty Custom text keeps it in memory without
  showing a notice. Switching back to **Insert custom text** restores it, even
  after visiting another action. Reloading the editor clears this temporary
  recovery value.

Action names are unique across all five action groups. Renaming any action updates
inbound `activeAction` and `nextAction` references in the same transaction.
**Save name**
and navigation away from a renamed action wait for its pending field saves and
resolve dirty drafts before sending the rename. A failed or conflicted field
save leaves the draft available for Retry, Revert, or conflict review and holds
the rename until that draft is resolved. Rename
stays visible on the action surface, while its overflow menu contains **Pin**
or **Unpin**, **Duplicate**, and **Delete**. Pins are editor preferences stored
outside `macrowhisper.json` and scoped to the selected configuration, so they
do not change runtime behavior or carry over to another config. Returning to a
configuration restores its pins. The editor retains pins for up to the 10 most
recently used configurations that still have pins; removing the last pin
removes that configuration from this history. A temporarily unavailable file
does not erase its pins. If an action was removed from a configuration while
the editor was elsewhere, its pin is removed after that configuration and its
valid action list load again. Renaming an action in the editor keeps its pin.
Any Insert,
including an `.autoPaste` action, can be deleted. When a deleted Insert is
still referenced, the confirmation lists the affected settings and clears
those fallback and chain links in the same transaction as the deletion.
Affected chains stop at the referring action, the Default next action becomes
**No next action**, and the Default fallback becomes **No fallback**.

URL, Shortcut, Shell, and AppleScript actions use the same name and reference
rules. Deleting any action confirms affected settings, then clears inbound links
and removes the action in one transaction.

The Insert overview presents the configured behavior in an **Effective
behavior** summary with five labeled segments: **Triggers**, **Payload**,
**Insertion settings**, **Conditions**, and **Chain**. When insertion settings
are inherited from Defaults, the title's source pill reads **Insertion settings:
Defaults**. The mode question offers **Auto-paste dictation**, **Do nothing**,
and **Insert custom text** without a separate helper sentence. Placeholder
review, Action settings, Conditions, Triggers, and Chaining form one
coordinated disclosure set: opening one closes the previously open section,
and choosing another action resets the set. Opening a settings section shows
configured entries first and offers an explicit Add
control for another exception. Conditions offer **Payload** plus eligible
settings that this action explicitly configures; inherited-only settings do not
appear in that menu. **Payload** is the content target for every action type; setting targets are
ordered alphabetically by their displayed labels. A
newly added override or condition asks for an explicit
value before it changes the configuration. Its choices identify the value that
currently comes from **Defaults**, but choosing that value still saves an
explicit override. When an inherited icon or recording destination is custom,
choosing **Custom** starts from that inherited value so it can be pinned
unchanged or edited. Numeric overrides similarly open an editable **Custom**
field prefilled from Defaults, whether the user chooses the displayed current
value or **Custom** directly. Chaining uses the same compact state-and-control
row. An inherited link shows **Uses Defaults** and the action used when this
Insert starts the chain; later steps do not inherit it. An explicitly selected
action that currently matches Defaults is marked **(current Default)** but
remains explicit if Defaults changes. **Stop chain** stores an intentional
empty value. Choices that would create a loop stay visible but unavailable.
The Add override menu and configured Action settings rows use the same
alphabetical order by displayed label. This ordering is independent of the
configuration's internal field names. Untouched rows that have no value remain
local editing state and disappear when the section closes, the action changes,
or the editor reloads.
Removing an override resumes inheritance from **Defaults**; removing a condition
removes that inside/outside rule. When a setting's condition does not match, the
setting uses **Defaults**; when a Payload condition does not match, the payload
is skipped. If a saved condition targets a setting the action no longer
configures, the editor keeps and displays it, explains that it currently has no
effect, and links to the place where the target can be configured.
When every eligible target already has a condition, the footer keeps save or
recovery status available and shows **All available conditions added** where the
Add condition control normally appears.

The normal Conditions interface never exposes pipe-separated tokens. Repeated,
contradictory, malformed, or unsupported condition expressions remain
byte-for-byte intact and enter an exceptional recovery state instead of being
silently simplified. The saved expression is shown there for diagnosis, and a
deliberate recovery action can replace it with the equivalent supported visual
rules.

Triggers follow the same preservation rule while keeping common mistakes out of
the user's way. Empty separators in a saved alternative list are ignored when
the editor builds its rows, but opening or viewing the action never rewrites the
file. The next deliberate row edit saves a clean expression without those empty
entries. Text changes save on Return or when their field loses focus; **Except**,
placement, removal, and trigger-logic choices save immediately. A newly added
blank row remains local and is not written until it has a value. Moving focus to
another control does not discard or reorder it, including when a later row is
saved. If a blank row or trigger group is still
unfinished when Triggers closes or the user navigates away, that local
scaffolding is discarded. If a saved trigger
genuinely cannot be represented safely, the editor keeps it unchanged
and shows a compact recovery panel with removal and documentation actions rather
than exposing a raw-syntax editor.

The custom text toolbar includes a quiet **Syntax guide** link to the
[placeholder reference](placeholders-and-context.md). The placeholder menu
presents categorized result, captured-context, workflow, recording-folder, and
Date sources as compact full-width rows. Each row keeps
the value name and its purpose together in a clear hierarchy without repeating
raw placeholder syntax; common Date formats remain direct choices. The menu
opens without preselecting a value. Pointer movement stays visually neutral;
keyboard navigation adds a quiet selection state only after an arrow, Home, or
End key. Either click or keyboard activation inserts the chosen value. Beneath
the payload, a stable review row reports every
complete placeholder occurrence without reacting to caret movement. Inserting
a placeholder updates the count but leaves review collapsed. Expand the row and
choose one occurrence to inspect it; repeated placeholders are edited
independently. Choose the selected occurrence again to close its inspector while
leaving the occurrence list visible.

The occurrence inspector exposes the runtime's supported transforms and
ordered regex replacements. Replacement patterns and values accept multiple
lines, stages can be reordered with compact symbolic controls, and capture
groups may be reused or transformed with the syntax documented in
[Placeholders and context](placeholders-and-context.md).
The connected editor checks find patterns with Macrowhisper's Apple regex
engine. A browser-only syntax check is never treated as proof that an Apple
pattern is invalid; if the connected check is unavailable, an unverified
pattern gets a neutral note instead of an error.
For Insert payloads, the replacement helper edits semantic values rather than
JSON serialization. An actual Return or typing `\n` means a line break, while
`\\n` means the literal characters `\n`. The surrounding Insert Custom text
uses a hybrid presentation: ordinary action text shows semantic line breaks as
real lines, while every complete `{{...}}` placeholder stays inline and shows
its canonical `\n` spelling. If you press Return while hand-writing a complete
Insert placeholder, the editor leaves it under the caret until editing ends,
then saves it as `\n` and collapses that placeholder back to one line. An
unfinished placeholder remains ordinary multiline text until its closing
braces are present. When the configuration is saved, JSON adds its own
escaping automatically; users never need to type JSON's extra backslashes into
the editor. URL and script replacement inspectors use the same newline syntax; see
[replacement line breaks](placeholders-and-context.md#escapes-and-replacement-line-breaks).
The inspector source selector uses the same built-in and direct Date choices as
the insertion menu. Custom metadata keys, dot paths, and XML tags appear as
fixed source identities: changing the source remains a deliberate raw-text
edit, while the inspector still offers the same transform and replacement
controls. `raw:` and `json:` prefixes are preserved through inspector edits. Shortcut,
Shell, and AppleScript inspectors also offer an **Escaping** choice for these
prefixes; other payloads can be edited directly. Optional indexes for action results
and recording folders accept only digits; an invalid hand-written value stays
intact and is flagged until corrected. Structurally unsupported syntax stays
visible as an exact raw occurrence and is never rewritten by the visual
inspector. The raw payload remains canonical, and the editor never expands
placeholders against private live app or clipboard context.

## Undo and Redo

Use the curved arrows beside **Fallback** to undo or redo a saved change.
Hover over an arrow to see which setting or action it affects. Outside a text
field, press **⌘Z** to undo and **⌘⇧Z** to redo. While typing, these shortcuts
stay with the browser's text editor. Finish editing or use **Revert** to
discard a draft before undoing an earlier save.

Each successful configuration change counts as one step, including a text
edit saved when you leave a field. Undoing a rename or deletion also restores
the affected Fallback and next-action links in the same step. Undo and Redo
save immediately in the live editor. If the write fails, the editor shows
the error. You can retry the same step while the configuration is unchanged.

Each tab remembers up to 100 changes in memory across sections and actions.
A new change clears Redo. Reloading, closing the tab, changing configuration
files, or detecting a change from another tab or app clears both histories.
Navigation, appearance, pinning, and configuration upgrades are outside this
history. In preview mode, Undo and Redo affect only the temporary sample data.

## Changes made elsewhere and invalid files

The editor checks the current snapshot periodically. Clean fields can follow an
external JSON edit, while a dirty field keeps its draft and original baseline.
If the revision changes before a write, the server returns a conflict instead
of overwriting the other edit. Review the current value, then explicitly reload
or reapply the draft. A revision detects ordinary concurrent changes, but it is
not a filesystem compare-and-swap against a process that writes during the
final read/replace window.

An invalid, empty, future-version, or otherwise unsupported file is
reported separately from the runtime configuration. The daemon may continue
using its in-memory fallback, but opening the editor never turns that fallback
into an automatic replacement of the broken file. The editor shows the disk
diagnostic and blocks unsafe writes; use the existing workflow first:

```bash
macrowhisper --get-config
macrowhisper --validate-config
macrowhisper --update-config
```

Version 1 and 2 configurations also remain read-only in the editor. The sidebar
status changes to **Update required**, and a persistent explanation offers
**Update to version 3**, **Copy update command**, and the existing configuration
path controls. The update is explicit even when `autoUpdateConfig` is `false`:
it migrates that file once without enabling future automatic updates, refreshes
the snapshot, and unlocks editing. The same operation is available as
`macrowhisper --update-config`. Older files upgrade one version at a time,
with immutable backups for each target version. Ordinary editor saves and
updates to current-version settings create no backup. See [configuration upgrades](configuration.md#versioning-notes).

A failed disk write likewise keeps the draft and reports a retryable error.
Changing the selected configuration path with `--set-config` or
`--reset-config` starts a new configuration generation; refresh the editor
before applying a draft from the previous path.

## Installation and resources

Node.js is needed to build the editor during development or a release, not to
run an installed editor. Release archives and installations use this layout:

```text
bin/macrowhisper
share/macrowhisper/macrowhisper-schema.json
share/macrowhisper/editor/index.html
share/macrowhisper/editor/assets/...
```

Homebrew installs the executable under its `bin` directory and the schema and
editor under the matching `share/macrowhisper` directory. The script installer
uses the same layout: if `BIN_DIR` is `/usr/local/bin` (the default), resources
go to `/usr/local/share/macrowhisper`; if it is a custom absolute path such as
`/Users/me/Tools/bin`, resources go to
`/Users/me/Tools/share/macrowhisper`. Paths containing spaces are supported.
The installer verifies the archive checksum and required paths, stages the
complete resource tree, and replaces only the owned binary and resource root.
When upgrading an older script installation, it also removes the obsolete
owned schema beside the binary so that the shared schema cannot be shadowed by
a stale copy; a failed replacement restores all prior owned files.

For a signed local build, follow the [development guide](development/README.md#signed-xcode-build-for-manual-testing).
It builds the frontend first and leaves the editor beside the signed binary;
it does not install files, start or modify a service, or overwrite a Homebrew
installation.

## Limitations

The editor does not execute actions or preview private runtime context. Keep
using the [action reference](actions.md) for runtime behavior and maintain your
usual validation and backup practices.
