# Local editor preview and connected slice

[Documentation index](../README.md) · [Development guide](README.md) · [Approved implementation plan](web-editor-plan.md)

This branch has two editor modes. The connected mode is served by the running
Macrowhisper daemon after `macrowhisper --editor` (or `-e`) opens a one-use
authenticated loopback URL. It reads and writes the canonical JSON file through
the manager's revision-checked transaction API. Defaults and all five action
types are editable. In the Vite preview, all configuration data is fixture-backed.

Vite development mode remains fixture-backed on any available port, even if an
old live-editor credential exists in browser storage. Packaged builds use the
authenticated live API. A persistent **Preview mode** notice,
the neutral status control, and preview-qualified **Updating preview…** /
**Updated in preview** field acknowledgements identify these as in-memory
transactions; they never borrow **Connected** or **Saved** from the live editor.
They do not mean that `macrowhisper.json` changed, and reloading resets fixture
configuration. Appearance is a browser-local presentation preference. Defaults
and ordinary action disclosures instead start from a tidy, fully collapsed
overview whenever the user enters that editor; a section that needs repair may
open itself to expose the problem. See the [user editor guide](../editor.md) for
the supported connected behavior and the
[implementation plan](web-editor-plan.md) for architecture and release gates.

Pins are keyed to the manager-selected configuration path and stored outside
the JSON file. The preference history contains at most 10 recently used paths
with nonempty pin lists; an empty path switch creates no entry, and removing
the final pin removes its entry. Existing path-keyed preferences migrate with
the active configuration first. The frontend reloads pins on a path change and
keeps the previous list out of the sidebar during loading. Both pin GET and
PUT carry the expected path, and the daemon rejects requests after a selection
change. Cleanup of missing action pins waits for pins and a valid, connected
action snapshot for that same path; invalid or unavailable files preserve pins.

The preview also shows the **Choose…** control beside folder paths. Opening it
explains the integration boundary without inventing a filesystem selection or
writing a fixture value. In the connected editor, the same control uses the
authenticated daemon bridge to open a native macOS directory panel and saves a
selected path immediately. Cancelling leaves the field unchanged. Manual path
entry keeps the existing blur-save behavior in both modes.

The daemon serves only bundled static resources from the executable's resolved
Homebrew-style share root (or the documented `.build/editor` development
output). It binds `127.0.0.1`, uses port `49172` when available and otherwise an
OS-selected loopback port, and never serves editor JavaScript from the current
working directory. `--editor url` (or `-eu`) prints the credential-bearing
URL without opening a browser. The bootstrap fragment is exchanged once, removed from the
address bar, and replaced by a bearer session held in that tab's
`sessionStorage`; a new tab or a daemon restart needs a fresh link.
The authenticated `POST /api/regex/validate` route compiles a supplied pattern
with `NSRegularExpression` and returns only whether its syntax is valid. It does
not run the pattern against configuration or captured context. The fixture
preview has no daemon check and treats browser parse failures as unverified
notes, not configuration errors.

## Run the interface locally

You can review this prototype while your normal Homebrew or script-installed
Macrowhisper continues running. You do not need a different binary or any files
beside that binary for this milestone.

Use Node 22.12 or later (the pinned Vite version also supports Node 20.19).
Open Terminal and run this once to install the development dependencies:

```bash
cd /path/to/macrowhisper-editor
npm --prefix editor ci
```

Then, whenever you want to review it:

```bash
cd /path/to/macrowhisper-editor
npm --prefix editor run dev -- --open
```

Keep that Terminal window open while reviewing. Vite opens your browser and
prints its loopback address; it chooses another available port if its default
is occupied. You do not need to choose a port or ask an assistant to start it.
Press Control-C in Terminal to stop the preview. Run the same command to start
it again. If a preview is already running, use its printed address or stop it
before starting another copy.

This is a development preview of synthetic configuration, with no access to the
running Macrowhisper service. To test the connected mode, use the signed manual
build workflow in the [development guide](README.md#signed-xcode-build-for-manual-testing)
and open the resulting binary's editor URL. Node is a development/build
dependency only; an installed editor uses bundled static assets.

### Binary and installation status

The connected editor is implemented for the signed local build, release archive,
and script installer. Node is not required to run it. All distribution paths use
the same layout:

```text
<prefix>/bin/macrowhisper
<prefix>/share/macrowhisper/macrowhisper-schema.json
<prefix>/share/macrowhisper/editor/index.html
<prefix>/share/macrowhisper/editor/assets/...
```

The installer infers `<prefix>` as the parent of the selected `BIN_DIR`, so a
custom absolute directory such as `/Applications/My Tools/bin` keeps its spaces
and receives the matching `share/macrowhisper` tree. It stages the binary and
owned resources together, refuses malformed/symlinked resource targets, and
restores the prior pair if replacement fails. It does not install a service or
change the active configuration selection.

Your current service and installation can stay in place throughout this
design review. A later switch to the test daemon needs its own tested startup
and rollback instructions: the existing `--config` option changes the saved
selection and may communicate with your running daemon, so it does not create
an isolated test instance by itself.

## Developer verification

Run the frontend checks from the worktree root:

```bash
npm --prefix editor test
npm --prefix editor run build
swift build --package-path src --scratch-path .build/swiftpm
```

The SwiftPM command is a compile check, not a signed manual-test installation.

Generated frontend build output belongs in `.build/`, outside the maintained source.
The checked-in `editor/src/generated/schema.ts` projection is generated from
`src/macrowhisper-schema.json`, preserving its descriptions, constraints, and
field types. Regenerate it with `node editor/scripts/generate-schema.mjs`;
verify it with `node editor/scripts/generate-schema.mjs --check`. UI labels
and grouping remain separate from this schema projection.
The [configuration](../configuration.md), [actions](../actions.md),
[conditions](../triggers-and-conditions.md), and
[placeholders](../placeholders-and-context.md) references define the underlying
behavior. The interface explains those settings; it does not execute an action
or expand placeholders against private runtime context.

## Review the interactions

- Defaults is a single centered accordion capped at `940px`, with `12px` between flat, subtly bordered section surfaces. It starts fully collapsed whenever the user enters Defaults. Choosing another section closes the current one and opens the new section in the same interaction. Closed sections show only their title and effective-state summary, while the explanatory copy and fields appear after opening with a restrained `180ms` reveal and matching chevron rotation.
- Open Defaults sections give controls a `280px` to `320px` column on desktop and stack labels above controls below `780px`. Insertion, Clipboard, and Scripts and triggers add lightweight internal groups without nested cards. Their root timing values remain visible because action-level overrides can enable the related behavior while inheriting that root value; Return delay also applies to one-shot CLI auto-return. Ordinary native choices keep their `Built-in value` group separate from explicit values. Cross-action references use a searchable keyboard-operable picker that ranks exact and prefix matches before substring matches, keeps built-in/inheritance/no-action choices explicit, and identifies each result's action type. When the built-in value is active, the closed control shows the plain value with an integrated `Built-in` source label; eligible text and numeric fields with an unambiguous shipped fallback expose `Use built-in` only until restoration succeeds.
- Field save acknowledgement is intentionally brief: the live editor keeps `Saving…` while a write is pending and clears `Saved` after roughly two seconds; the fixture preview uses `Updating preview…` and `Updated in preview` instead. Errors persist until resolved. Action creation has a separate `Creating…` state, leaves no persistent `Saved` header after success, and keeps failures in the creation form so the name can be corrected or retried. Descriptions use a protected reading measure so long copy wraps before entering the utility rail's visual territory. Status and `Use built-in` occupy a stable, right-aligned trailing rail beside the field label; it is optically aligned with the corresponding desktop control, moves to the lower input baseline when a custom two-control editor is open, and remains visually empty when idle so routine state changes do not resize the row. Revert suppresses the field's blur commit and restores the last accepted value without issuing a write. Save activity is not folded into a section's effective-behavior summary.
- Clearing an ordinary numeric Default and leaving the field—or pressing Enter—saves `null` to use the shipped value. An explicit `0` remains distinct, History keeps its blank `Keep forever` meaning while displaying `days` beside numeric values, and nonempty invalid or negative values continue to surface validation errors.
- The sidebar ends with one compact status control. Healthy state stays quiet; saving, failure, fallback, and disconnection remain explicit. Its popover shows the selected configuration filename, bounded Copy/Reveal actions, Appearance, and the **⌘⇧S**, **⌘K**, and **0–5** keyboard shortcuts. The full path stays available through the filename tooltip and Copy path. Failure, fallback, and disconnection add explanatory copy plus a Copy diagnostics action containing the path, schema, revision, generation, fingerprint, and disk state; raw technical metadata is absent from the healthy panel and primary page chrome.
- Start with Defaults, then select actions in each of the five groups. Open Editor details to compare System, Light, and Dark.
- Change a discrete choice and observe its pending acknowledgement. Type into
  a text control and leave it to commit; there is no global Save button.
- Add and remove an action override, verify the Add menu and configured rows
  follow alphabetical display-label order, and compare an intentionally empty
  payload with a built-in template. Removing an override must restore Use Defaults, and
  stored sibling settings and conditions must survive payload-mode changes while
  the protected template behavior remains explicit.
- Open Conditions on an empty and configured custom action. Verify its
  plain-language rows, that Add condition offers Payload plus eligible explicitly
  configured settings in display-label order,
  and that an unmet setting uses Defaults while
  an unmet Payload rule skips the payload. Confirm inert saved rules remain
  visible with a route to configure their target, and unusual expressions keep
  their exact saved value until deliberate exceptional recovery.
- Change a setting, edit a multiline script, then rename or delete an action
  with inbound links. Check that Undo and Redo reverse each save in one step,
  including the links. Confirm that ⌘Z and ⌘⇧Z operate on text while typing
  and on saved changes outside text fields. Check that navigation preserves
  the history, a new edit clears Redo, and a second tab's save clears both
  stacks after the next refresh. In WebKit, click Delete in the action menu
  and confirm the dialog opens even when the first menu item had keyboard
  focus. Use an isolated configuration for live writes.
- Create an Insert and a URL from their sidebar controls, then confirm the
  forms ask only for a name, the Insert starts with `{{swResult}}`, the URL
  starts empty, and both are created only after submission. A failed creation
  must keep its form error with the name draft, while a successful creation
  must not leave a persistent `Saved` header. Create and edit a URL action,
  including its name, URL template, `openWith`, `openBackground`, triggers,
  eligible conditions, overrides, and chain. Confirm
  the payload choices read **Open a URL** and **Do nothing**, and the field
  accepts a complete address. A website can use `https://`; `://` is not
  required, and `mailto:`, `tel:`, or app-specific schemes are accepted. Confirm
  static URL text and percent escapes survive placeholder expansion, while
  resolved values are encoded after transforms and replacements. A real line
  feed in a supported complete placeholder replacement appears inline as `\n`
  in the URL field but saves as the v3 `\n` token (JSON source `\\n`); a stored
  literal backslash-n appears as `\\n` in the URL field and replacement
  inspector and stays literal until deliberately edited. Return in the URL field inserts a
  line feed only inside that supported replacement; Return in static text is
  blocked. In both Insert and URL replacement inspectors, typing `\n` inserts
  a real line feed immediately and leaves the caret after it. Static,
  incomplete-placeholder, and unsafe line breaks must stay visible as errors
  and block saving until deliberately repaired; they must never be silently
  stripped.
  Switch to `.none` and confirm the payload, `inputCondition`, `simEsc`, and
  `restoreClipboard` controls become unavailable while stored values remain;
  triggers, delay, `nextAction`, and `moveTo` can still apply.
- Insert a placeholder source at the caret, then put the caret inside it to edit
  its transform and regex replacements in the inline inspector. The toolbar,
  textarea, and inspector form one editing boundary.
- Exercise validation, conflict, empty-list, and disconnected fixtures. The
  empty-list fixture is a healthy configuration with no Inserts and presents a
  creation prompt rather than a disk error. An empty URL Action settings section
  says **No settings added** while retaining Add setting. URL opening choices
  remain available when **Open a URL** is selected but the address is empty,
  but have no effect until a URL is configured. A rejected write must retain the
  draft and must not display a successful save.
- Open Triggers on empty, configured, regular-expression, malformed-separator,
  unreadable-expression, and invalid-logic fixtures. Confirm that opening or
  viewing mixed phrase/regex rows never writes, an intentional edit normalizes
  harmless empty separators, explicit Add phrase and Add regular expression
  actions create ordered rows, phrase menus expose exception and removal while
  regex menus expose removal only, excluded saved values retain a visible Except
  badge, and blank pending rows keep their positions through focus changes and
  saves to later rows but disappear on collapse/navigation. Compact muted info notes explain regex behavior and
  exception-only matching beneath the affected group; row and group removal
  remain distinct, and the full-width list stacks cleanly below the desktop
  layout.
- Review narrow windows and keyboard navigation as well as the desktop layout.
- Confirm plain **0–5** navigate the sidebar without visible number badges, and that the bottom-left **Editor details** popover lists the shortcuts. At desktop widths, **⌘⇧S** should move focus to the main editor heading when focus is in the sidebar and leave focus in place when it is outside. At narrow widths, opening the drawer should keep editor focus; if focus enters the drawer, closing it with the shortcut should restore prior editor focus when available. Resizing into the narrow layout should move focus from the disappearing sidebar to the editor heading.

### Shortcut and script checks

- Create each action from its group using the name-only form. Confirm a
  Shortcut starts with `{{swResult}}` input and Shell and AppleScript start
  empty. Check duplicate names across groups, cancel, retry after a failed
  create, and rename or delete with inbound fallback and chain references.
- Verify Shortcut **Run with input**, **Run without input**, and **Do nothing**.
  The no-input mode stores `.run` and retains conditions. Renaming or
  duplicating changes the exact macOS Shortcut name being called.
- Enter multiline Shell and AppleScript source with quotes, backslashes,
  regexes, literal `\n`, and real newlines. Save and reopen to confirm the
  source round-trips unchanged. Check placeholder insertion, inspection, and
  **Default**, **JSON string**, and **Raw** escaping without expanding live
  context. Verify **Do nothing** preserves the previous custom source when
  switching back and keeps inactive settings available for recovery.
- Exercise inherited and explicit asynchronous settings and timeout values.
  Check Payload and eligible configured setting conditions, trigger editing,
  and chain links for all three groups. Fixture saves stay in memory; use an
  isolated signed runtime setup to verify canonical JSON writes and conflicts.

The current prototype was inspected at 1440, 1024, 960, 781, 780, and 390 CSS pixels in
light and dark modes. Browser checks covered immediate choice acknowledgement,
blur-only text commits, caret insertion, native Undo after placeholder
insertion, built-in template controls, invalid drafts, and explicit conflict
review/reapply. Conditions were also checked for empty, configured, inert,
unusual-expression, and built-in-retention states without exposing raw syntax in
the normal path. Triggers were checked as a full-width configured list, including
visible voice Beginning/End placement, contextual row actions, persistent Except
badges, heterogeneous phrase/regex editing, pending-row cleanup, separator
cleanup on deliberate edit, unreadable-value recovery, and invalid logic repair.
Automated UI coverage exercises the same save and conflict state transitions,
condition and trigger recovery, and field coverage against the schema projection.
The projection includes Defaults and all five action types. A production placeholder regression
keeps a static `already%20encoded` segment intact while encoding a dynamic
`a b/c` value as `a%20b%2Fc`.

The Shortcut, Shell, and AppleScript forms were checked in Chrome at 1280 CSS
pixels and WebKit at 990 and 390 CSS pixels. The packaged frontend connected
to an isolated editor server with a temporary configuration. The checks
compared saved source on disk and after a browser reload, including real line
breaks and literal backslashes. They did not execute the actions.

The 2.4.0 candidate was also checked against an isolated editor server using
the signed build’s frontend assets and temporary JSON files. Chrome at 1280
CSS pixels and WebKit at 990 and 390 CSS pixels covered keyboard Undo/Redo,
multiline Shell edits, restoring links after rename and deletion, second-tab
changes, and reload. At 200% browser zoom in Chromium, the 1440-pixel
viewport became 720 CSS pixels. Defaults and Shell fit without horizontal
page scrolling, and a saved Defaults edit could be undone with the keyboard.

These checks did not exercise Safari itself, VoiceOver, or the signed daemon’s
CLI-to-browser handoff. See the [remaining release checks](releasing.md#editor-release-verification).

Passing fixture tests does not establish browser authentication, disk
persistence, or watcher integration. Those require the connected editor and an
isolated signed runtime test setup described in the development guide.

## Configuration transaction boundary

`ConfigurationManager` owns persistence. The live browser API submits structured
path segments and an expected revision to that manager; it must not
load a configuration, mutate a shared property, and call `saveConfig()` as
separate operations. Existing socket commands and watch-folder recovery use
the manager's closure transaction entry point.

The revision binds a draft to a manager/configuration generation, an accepted
version, and a disk fingerprint. Disk inspection is separate from the runtime
loader: an invalid, legacy, future-version, or unknown-field file must not be
replaced merely because an editor opens it. Explicit JSON null, an omitted edit
value, and removal are distinct operations. Dots in action names are literal
path components.

A successful write validates the complete typed candidate and publishes the
accepted runtime configuration only after persistence. A rejected candidate
is never published. Reconciling an independently changed file can still update
the runtime view, including its established in-memory fallback for invalid
JSON; the snapshot reports that disk error separately. The callback is installed before the socket begins
accepting commands. CLI removal retains its existing active-action cleanup.
Browser deletion lists inbound references, then clears them and removes the
action in one revision-checked transaction so no dangling link is published.

A disk fingerprint catches ordinary external edits, including changes that
arrive before a watcher notification. Atomic replacement is not a filesystem
compare-and-swap against an unrelated editor. A noncooperating process can
still write during the final read/replace window. Ordinary saves and updates to
missing clipboard marker and attachment paste fields use the validated atomic writer without a
persistent backup. Only a format upgrade creates a versioned snapshot such as
`.backup.pre-v3`. Saving preserves payload strings and numeric
precision rather than applying numeric formatting expressions to JSON text.

Run the transaction regression independently of your service:

```bash
mkdir -p .build/regressions
swiftc -D CONFIGURATION_TRANSACTION_TESTING -parse-as-library \
  src/macrowhisper/Config/AppConfiguration.swift \
  src/macrowhisper/Config/ConfigurationManager.swift \
  src/macrowhisper/Config/ConfigurationTransaction.swift \
  src/Tests/ConfigurationTransactionTestStubs.swift \
  src/Tests/ConfigurationTransactionRegression.swift \
  -o .build/regressions/configuration-transactions
.build/regressions/configuration-transactions
```

This runner uses disposable files and preference/watcher stubs. Its compile
flag enables deterministic write-failure and external-edit hooks that are
absent from the application build. It does not run the daemon or change your
saved configuration selection.

The configuration file watcher serializes its own lifecycle and cancels
delayed restarts when stopped. Its focused `config-watcher-lifecycle` runner
uses disposable files to verify ordinary writes, atomic replacements,
continued observation, stop/restart, and creation of a missing file. See the
[regression commands](README.md#focused-regression-runners).
